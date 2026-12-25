---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
sig: 27abcba5e975f16e
body_hash: d533c7c9eee14d8b
raw_hash: 464e8ca1d39d7d81
vouched: 2026-12-25T19:42:02Z
lines: 1-266
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
