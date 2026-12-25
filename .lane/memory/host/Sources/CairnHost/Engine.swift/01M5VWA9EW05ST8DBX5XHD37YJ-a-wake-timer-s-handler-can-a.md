---
id: 01M5VWA9EW05ST8DBX5XHD37YJ
anchor: '@file'
created: 2026-10-26T10:32:51Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 5c4dcbbee6033eda
raw_hash: 08f6a2d8d736f221
vouched: 2026-12-25T19:42:45Z
lines: 1-341
---

a wake timer's handler can already be on its way when scheduleWake cancels it; wakeGen makes a replaced timer's handler a no-op, and the held flag is read with the batch so a held empty batch is skipped
