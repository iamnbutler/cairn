---
id: 01MAQ1Q8JMFZ95RD38H46MEADA
anchor: '@file'
created: 2026-12-25T16:49:36Z
norm: '1'
sig: c4acdce8272c4814
body_hash: d010e254172f21a3
raw_hash: 89d16d989cbdd82f
vouched: 2026-12-25T22:58:24Z
lines: 1-420
---

World delivers replies while holding its lock and send takes Engine.cond. Release cond before World.reset, including on failed reads, or a concurrent reply can deadlock teardown.
