---
id: 01MAQ1Q8JMFZ95RD38H46MEADA
anchor: '@file'
created: 2026-12-25T16:49:36Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 91b62703d42ed7d1
raw_hash: 9be704f5fd769db7
vouched: 2026-12-25T17:47:21Z
lines: 1-420
---

World delivers replies while holding its lock and send takes Engine.cond. Release cond before World.reset, including on failed reads, or a concurrent reply can deadlock teardown.
