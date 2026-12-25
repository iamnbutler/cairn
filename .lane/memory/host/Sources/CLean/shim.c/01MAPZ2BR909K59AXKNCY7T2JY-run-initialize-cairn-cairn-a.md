---
id: 01MAPZ2BR909K59AXKNCY7T2JY
anchor: fn enter
created: 2026-12-25T16:03:14Z
norm: '1'
sig: 3efe6ed79c004ffd
body_hash: ccce9b74baac1ff4
raw_hash: c2dac93c39f53c5d
lines: 51-65
---

Run initialize_cairn_Cairn_Abi before the app initializer. TextMetrics.host depends on that order. Lean 4.35 marks a module initialized before its imports finish, so a failed startup cannot safely be retried.
