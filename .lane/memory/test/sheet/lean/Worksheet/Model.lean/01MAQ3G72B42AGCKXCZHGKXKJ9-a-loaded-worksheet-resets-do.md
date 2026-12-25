---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
sig: 120970d812836f19
body_hash: 16a73accc71983be
raw_hash: 38c77beb4ee7b18d
vouched: 2026-12-25T18:16:44Z
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
