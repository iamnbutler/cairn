---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
sig: 27abcba5e975f16e
body_hash: c9bc43e21753c6f9
raw_hash: a6c0a68c72a2ec08
vouched: 2026-12-25T21:54:30Z
lines: 1-266
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
