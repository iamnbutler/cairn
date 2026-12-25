---
id: 01MAPZWRJ918SPFJRNP4HRGT99
anchor: '@file'
created: 2026-12-25T16:17:39Z
norm: '1'
sig: 120970d812836f19
body_hash: 2cb1bb7af10a6eab
raw_hash: 9c39343c5f84c9a1
lines: 1-263
---

Tickets are app-wide request ids. Reusing one after a failed save can let an old reply acknowledge the retry, and the wire encodes ids modulo 2^32.
