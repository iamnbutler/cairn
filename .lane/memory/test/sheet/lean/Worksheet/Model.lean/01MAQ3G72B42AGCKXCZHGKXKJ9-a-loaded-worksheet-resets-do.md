---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
sig: 120970d812836f19
body_hash: 34f3adf77f9f9803
raw_hash: d4066a0614a6f458
vouched: 2026-12-26T00:32:51Z
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
