---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
sig: 120970d812836f19
body_hash: c62bdfc2fd1ee093
raw_hash: b131c9d6f17b8c2e
vouched: 2026-12-26T06:35:04Z
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
