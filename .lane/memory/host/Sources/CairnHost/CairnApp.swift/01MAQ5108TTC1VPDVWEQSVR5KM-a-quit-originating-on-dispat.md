---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
sig: 27abcba5e975f16e
body_hash: 5e162ba964fe20bb
raw_hash: ecd2666e84409790
vouched: 2026-12-25T20:11:45Z
lines: 1-266
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
