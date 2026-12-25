---
id: 01MAQ1Q8JMFZ95RD38H46MEADA
anchor: '@file'
created: 2026-12-25T16:49:36Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 198050f457ec1b63
raw_hash: aa4f0d83ad47413a
vouched: 2026-12-25T22:40:49Z
lines: 1-420
---

World delivers replies while holding its lock and send takes Engine.cond. Release cond before World.reset, including on failed reads, or a concurrent reply can deadlock teardown.
