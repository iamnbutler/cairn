---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
sig: 120970d812836f19
body_hash: 2cfa3f4dec40cdd4
raw_hash: e78f301295f76c71
vouched: 2026-12-26T05:12:18Z
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
