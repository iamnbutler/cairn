---
id: 01M5P7P6G4N866RTZ10VYF4Q4V
anchor: '@file'
created: 2026-10-24T05:56:09Z
norm: '1'
sig: c4acdce8272c4814
body_hash: 972e751a945bd165
raw_hash: 3b7ed8e5ede9a2e6
vouched: 2026-12-26T05:12:18Z
lines: 1-185
supersedes: 01M5NECAZXM9XH1EJJ0QT4RB0J
---

CTLineEnumerateCaretOffsets's leading edge only on untracked lines with no RTL run; other untracked lines still ask CTLineGetOffsetForStringIndex, and tracked lines use the pen ends (no Core Text carets)
