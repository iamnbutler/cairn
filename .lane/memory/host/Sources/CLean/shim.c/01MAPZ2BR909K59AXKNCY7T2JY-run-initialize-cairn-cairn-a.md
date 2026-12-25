---
id: 01MAPZ2BR909K59AXKNCY7T2JY
anchor: fn enter
created: 2026-12-25T16:03:14Z
norm: '1'
---

Run initialize_cairn_Cairn_Abi before the app initializer. TextMetrics.host depends on that order. Lean 4.35 marks a module initialized before its imports finish, so a failed startup cannot safely be retried.
