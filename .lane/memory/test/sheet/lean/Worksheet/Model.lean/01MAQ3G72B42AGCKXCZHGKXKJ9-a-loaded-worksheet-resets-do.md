---
id: 01MAQ3G72B42AGCKXCZHGKXKJ9
anchor: '@file'
created: 2026-12-25T17:20:42Z
norm: '1'
---

A loaded worksheet resets DocumentSave.nextTicket. Only the outer Model.nextReq survives reads, retries, Esc and undo, so every request must go through issue.
