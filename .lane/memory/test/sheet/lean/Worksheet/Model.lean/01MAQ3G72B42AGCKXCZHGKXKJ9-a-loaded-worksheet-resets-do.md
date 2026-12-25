---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
sig: 120970d812836f19
body_hash: ea9c1ab0d313743a
raw_hash: 397b9492f9325da3
vouched: 2026-12-25T22:46:33Z
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
