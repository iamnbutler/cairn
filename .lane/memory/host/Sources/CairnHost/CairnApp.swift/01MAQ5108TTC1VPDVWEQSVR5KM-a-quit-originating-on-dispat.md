---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
sig: 27abcba5e975f16e
body_hash: 1d88cc4728bd8794
raw_hash: 7938ea185aa8e0b1
vouched: 2026-12-25T19:17:30Z
lines: 1-266
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
