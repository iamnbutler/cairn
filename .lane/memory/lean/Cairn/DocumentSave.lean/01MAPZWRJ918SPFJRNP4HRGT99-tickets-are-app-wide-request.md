---
id: 01MAPZWRJ918SPFJRNP4HRGT99
anchor: '@file'
created: 2026-12-25T16:17:39Z
norm: '1'
---

Tickets are app-wide request ids. Reusing one after a failed save can let an old reply acknowledge the retry, and the wire encodes ids modulo 2^32.
