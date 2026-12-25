---
id: 01MAQ1Q8JMFZ95RD38H46MEADA
anchor: '@file'
created: 2026-12-25T16:49:36Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 197b0334714add3f
raw_hash: 708575b0b74d2d7b
vouched: 2026-12-25T19:18:13Z
lines: 1-420
---

World delivers replies while holding its lock and send takes Engine.cond. Release cond before World.reset, including on failed reads, or a concurrent reply can deadlock teardown.
