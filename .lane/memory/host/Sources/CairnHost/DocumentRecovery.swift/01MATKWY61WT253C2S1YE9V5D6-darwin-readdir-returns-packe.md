---
id: 01MATKWY61WT253C2S1YE9V5D6
anchor: '@file'
created: 2026-12-27T02:04:59Z
norm: '1'
---

Darwin readdir returns packed records. Read the d_namlen bytes inside d_reclen directly from the record. Passing d_name by value to withUnsafeBytes copies the entire tuple before any prefix limit applies.
