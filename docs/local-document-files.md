# Local document files

Use `CairnHost.LocalDocumentFiles.shared` for **all** participating sessions in one
Mac process. Its lock covers lookup, physical I/O and reservation changes. Calls
are synchronous. Run them off the main thread. The service knows nothing about
windows, pickers, formats, edits, revision numbers or closing. The app decides
which session to focus and Lean decides what to accept, bind, acknowledge or retry.
Existing `Files` handlers bypass the registry.

## From a window to a reservation

1. Call `begin(maxBytes:)` once per session. The returned opaque `Owner` is the key
   for a host-side session lookup. Set a practical per-file `UInt32` budget. The
   default is `UInt32.max`. It limits observed and written payloads, including
   staged destinations and rereads. The registry checks file size before allocating
   content and bounds growth while reading. Allow memory for multiple snapshots,
   copies in the app and the enclosing frame.
2. Keep `Owner`, URLs and opaque `Lease` values in the adapter. For each returned
   lease issue a fresh session-local numeric reference. Map it to the exact lease,
   retire superseded references and refuse unknown or exhausted numbers. Never
   resolve a delayed request to whatever is current. Pair the session generation,
   reference and request id on every reply. Only send those numbers, outcomes and
   relevant bytes to Lean. A pending picker needs its own matching request id.
3. Serialize requests and replies per session. The process lock orders physical
   calls, not their scheduling or the delivery of replies. Stop admission, finish
   pending operations and route their results before retiring a session. Call
   `end(owner)` and discard its table. It waits behind active I/O and invalidates
   both reservations. A queued call arriving later fails as stale. Dropping a
   callback cannot undo a write. Start a fresh owner on restart.

### Operations

Every successful lease-returning call consumes its input lease, except `stage`,
which freezes the old reservation. An observation contains a lease and optional
`[UInt8]`. Only confirmed absence gives `nil`. An empty file gives `[]`.

| Call | Effect |
| --- | --- |
| `observe(url, for: owner)` | Reserve the initial file or absent name in an empty session. No write authority. |
| `accept(observation.lease, for: owner)` | After explicit approval of those bytes or that absence, authorize writing and return a fresh lease. |
| `write(bytes, to: lease, for: owner)` | Check an authorized destination and install the bytes. A normal success gives a fresh writable lease and advances the physical baseline. Only Lean can acknowledge the corresponding revision. |
| `reread(lease, for: owner)` | Suspend writes on the current reservation, even on read error. On success hold the new observation separately until accepted. |
| `recheck(lease, for: owner)` | Compare against the last accepted or successfully written bytes or absence. A match restores authority with a fresh lease, even after a rejected read or restoration to a new inode. A mismatch blocks writes. Without a baseline, reread and decide explicitly. |
| `stage(url, for: owner, replacing: current)` | Reserve one separate Save As candidate. Pass the current lease, or nil for untitled. The old reservation stays held and cannot be used while staged. |
| `promote(receipt, for: owner)` | Only a successful candidate write produces this receipt. After Lean matches that success, replace the old reservation and return a fresh writable lease. |
| `release(lease, for: owner)` | Discard the exact candidate and unfreeze the old lease, or release the current reservation when no candidate exists. Never deletes bytes, even after a successful write. |

`Failure.owned(existing)` identifies a session to focus, including for a staged
destination. End an unused speculative owner. Save As to the same owner's file,
including an alias, also returns `.owned` without changing either reservation.
Only an explicit ordinary save can then write the current file.

### Public Swift examples

These short-lived examples run on a worker. The closures stand for decisions
from Lean. A live adapter keeps the owner and newest leases across messages.

```swift
import Foundation
import CairnHost

func saveDocument(_ url: URL, limit: UInt32,
                  approvedEdit: ([UInt8]?) -> [UInt8]?) throws {
    let files = LocalDocumentFiles.shared
    let owner = files.begin(maxBytes: limit)
    defer { files.end(owner) }
    let seen = try files.observe(url, for: owner)
    guard let edit = approvedEdit(seen.bytes) else { return }
    let lease = try files.accept(seen.lease, for: owner)
    _ = try files.write(edit, to: lease, for: owner)
}

func saveAs(_ url: URL, bytes: [UInt8], owner: LocalDocumentFiles.Owner,
            current: LocalDocumentFiles.Lease?, approve: ([UInt8]?) -> Bool,
            matchedSuccess: () -> Bool) throws -> LocalDocumentFiles.Lease? {
    let files = LocalDocumentFiles.shared
    let choice = try files.stage(url, for: owner, replacing: current)
    var candidate = choice.lease
    do {
        guard approve(choice.bytes) else {
            try files.release(candidate, for: owner)
            return current
        }
        candidate = try files.accept(candidate, for: owner)
        candidate = try files.write(bytes, to: candidate, for: owner)
        guard matchedSuccess() else {
            try files.release(candidate, for: owner)
            return current
        }
        return try files.promote(candidate, for: owner)
    } catch {
        try files.release(candidate, for: owner)
        throw error
    }
}
```

Save As can copy a clean snapshot. This example abandons the candidate on
error and reports the error. A live app may hold the candidate for resolution.
Canceling the picker before staging requires no registry operation.

## Failure and retry

- **Definite write failure** leaves the destination untouched by this call.
  The input lease remains current. A requested retry after a transient
  `.io(errno)` or a smaller output after `.tooLarge` checks everything again.
  A save that finds the file has grown beyond its accepted size returns
  `.changed`, even if a fresh read would exceed the budget. Investigate
  `.unsafe` or `.changed` before proceeding. A failed reread or
  recheck retains its input reference but suspends writes. For a rejected
  observation keep its new reference and use recheck or reread.
- **Uncertain installation** (`.uncertain`) means rename succeeded and verification
  failed. The file may already contain the edit. Never acknowledge, promote or
  blindly retry. The lease is blocked. For an ordinary save, inspect with
  `reread` and decide afresh, or recheck against the previous baseline. For a
  candidate, keep the old binding, release the candidate when ready and inspect
  the destination afresh before any further save.
- `.stale`, `.busy` and `.unaccepted` indicate a wrong generation, conflicting
  operation or missing authority. Do not substitute a different token.

## Filesystem assumptions

Use absolute, hostless local file URLs on APFS with an existing trusted parent.
No dot components, empty components, encoded separators, NULs, queries or
fragments. Parents may traverse symlinks. The service pins the resolved directory
and checks the original parent path again. It reserves the directory and leaf
name across absence and replacement, plus the device and inode of each held
file. Absent names use canonical decomposition and, on case-insensitive
volumes, Foundation case folding with the APFS equivalents for Cyrillic
U+1C80–U+1C88. This assumes matching Unicode tables. Untested spellings can
collide conservatively or escape early detection if the tables differ.
Inode checks and exclusive creation still apply. Use ordinary single-link regular
files owned by the effective user, without special mode bits. Saves require
read and write access. Final symlinks, hard links and special files are refused.

Writes compare the exact accepted bytes and inode before and after preparing
the replacement. The parent must allow creating a temporary directory. The
service removes and checks inherited permissions on that empty directory
(mode 0700) before creating the payload inside it. **New files** start private,
mode 0600 with no extended access control list (ACL), even when the parent
normally grants access to new files. If an inherited ACL allows creation
but denies the first directory open, the service attempts to remove only
the empty directory name it just created, relative to the pinned parent.
First installation uses `RENAME_EXCL`.

**Replacement** uses `fcopyfile` for ordinary stat metadata and supported
extended attributes. It copies the original ACL separately, preserving entry
order and inherited flags, including the case of no ACL. It compares owner,
group, mode, binary ACL, Finder info and Finder tags on the source and staged
file before rename. A mismatch or inability to check stops the save. After
rename it checks these fields, parent, installed inode and contents again.
Expect a new inode and refreshed modification time. System-managed attributes,
unusual flags and preservation of all timestamps are outside the guarantee.

Cleanup is best effort. Before removing a failed write, the service attempts
to truncate the staged data, restrict its mode and remove its ACL. If cleanup
is denied a hidden `.cairn-…` directory can remain. Treat any residue as
private document data. Errors or a crash can leave bytes in that directory.

**Exclude competing external writers** including other processes, sync engines
and bypasses within this process. An external change between operations can be
detected on the next check. Existing-file rename lacks a conditional comparison
against the old inode or bytes. A racing edit or link substitution after the
last check can be overwritten. This is neither continuous monitoring nor a
crash or power-loss guarantee. Use local files that fit memory, without cloud
placeholders, remote mounts or an adversarial directory.

For review, run `make lean` then `cd host && swift test --filter LocalDocumentFilesTests`.
The two-World control asserts two successful writes and the loss of the first
edit. Compare it with the owner redirect, concurrent admission, staged transfer,
metadata and before/after rename cases in the same suite.
