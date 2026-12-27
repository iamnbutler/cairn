---
id: 01M5V8XDQ4H4FSNCQHESTCWQBY
anchor: '@file'
created: 2026-10-26T04:53:46Z
norm: '1'
sig: c4acdce8272c4814
body_hash: c74b6529a9fb14c7
raw_hash: 16b09d716352f697
vouched: 2026-12-27T03:13:29Z
lines: 1-532
---

the concurrency check runs in a child process and the parent deletes its items: a deadlocked process can't clean up, and only the same executable may delete the items it made
