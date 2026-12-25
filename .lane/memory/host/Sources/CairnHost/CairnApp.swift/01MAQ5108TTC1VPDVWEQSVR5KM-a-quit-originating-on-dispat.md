---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
sig: 27abcba5e975f16e
body_hash: 18356452b590d81b
raw_hash: 11448e4b6b79cae9
lines: 1-266
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
