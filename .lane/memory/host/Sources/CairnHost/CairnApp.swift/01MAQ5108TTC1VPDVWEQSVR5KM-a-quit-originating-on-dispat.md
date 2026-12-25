---
id: 01MAQ5108TTC1VPDVWEQSVR5KM
anchor: '@file'
created: 2026-12-25T17:47:21Z
norm: '1'
---

A quit originating on DispatchQueue.main can block that queue inside AppKit's terminateLater loop. Cancel first and reissue only after Engine commits.
