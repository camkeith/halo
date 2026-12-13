## 1. Focused Trash Delete

- [x] 1.1 Route plain Delete from the Trash list to the single selected note's existing confirmation. Verify with a mounted AppKit table and check that modified Delete and editing outside the list stay with their responders.
- [ ] 1.2 Run lint, docs, strict OpenSpec validation and the hosted App suite on the current develop base.

The native hidden AppKit fixture reproduced the baseline failure on develop and passed on the fix. Backward and forward Delete, zero and multiple selections, a stale and mixed selection, modified keys, and text editing in the adjacent field were exercised.
