---
id: 01MARP7KYFSZFVK2VM4Q22XJQ9
anchor: '@file'
created: 2026-12-26T08:07:18Z
norm: '1'
supersedes: 01MAQ3G72B42AGCKXCZHGKXKJ9
---

A loaded book resets DocumentSave counters. Document sessions must preserve Files.next across adoption, undo and cancellation, and correlate against the live outbox even while World still holds a withdrawn picker key. Only ordinary pure replay uses Model.nextReq.
