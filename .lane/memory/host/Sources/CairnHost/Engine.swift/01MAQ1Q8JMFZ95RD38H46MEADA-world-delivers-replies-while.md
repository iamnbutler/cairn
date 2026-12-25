---
id: 01MAQ1Q8JMFZ95RD38H46MEADA
anchor: '@file'
created: 2026-12-25T16:49:36Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 0e4d3e494f9271db
raw_hash: 56581fcb0636af41
vouched: 2026-12-25T21:54:30Z
lines: 1-420
---

World delivers replies while holding its lock and send takes Engine.cond. Release cond before World.reset, including on failed reads, or a concurrent reply can deadlock teardown.
