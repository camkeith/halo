## 1. Focused Trash Delete

- [x] 1.1 Route plain Delete from the Trash list to the single selected note's existing confirmation. Verify with a mounted AppKit table and check that modified Delete and editing outside the list stay with their responders.
- [x] 1.2 Require current Trash membership in the same transaction as the confirmed purge. Verify that a second library owner can restore the note before confirmation and keep its content and search result.
- [x] 1.3 Run lint, docs, strict OpenSpec validation and the hosted App suite on the current develop base.

The native hidden AppKit fixture reproduced the baseline failure on develop and passed on the fix. Backward and forward Delete, zero and multiple selections, a stale and mixed selection, modified keys, and text editing in the adjacent field were exercised.

The merged code had 415 App tests in the hosted run, including both Delete keys and the stale confirmation. The tree at `cdb9006e` matches the tested tree. [Hosted App evidence](https://github.com/camkeith/halo/actions/runs/49139683389)
