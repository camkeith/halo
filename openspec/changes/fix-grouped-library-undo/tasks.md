## 1. Grouped Undo and Redo

- [x] Retain committed inverses on a thrown write, stop at the failure, and report the outcome in the existing Library alert.
- [x] Add a SQLite failure regression for partial and zero writes in both directions, including the mounted Library state and the reciprocal action.
- [x] Cover an inverse recorded for a kept field so the stopped alert describes command availability.
- [ ] Run `LibraryWindowModelTests` in the hosted App suite on the composed revision.
