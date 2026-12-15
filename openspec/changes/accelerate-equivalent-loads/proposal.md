# Proposal

## Why

Changing a single comment in vatest took 718 seconds in CheckModules and restoring it took 719 seconds. The [native experiments](../align-platform-checks/evidence.md) also show that a successful database update can accept broken code and that rollback after apply cannot restore the preceding version.

## What Changes

- First deliver a conservative equivalence check for previously qualified main configuration modules. Keep real load, source validation, rollback, apply, normalization, testing and export. Optimize only the module check on a proven match.
- Investigate an optional intermediate mode for executable edits separately. Qualify fast diagnostics and the existing repair loop before making any change to the safety of database loads.
- Keep ordinary final verification and explicit production preparation authoritative. No permanent Designer, new snapshot policy or server.

## Capabilities

### New Capabilities

- `equivalent-module-checks` defines which changes can use a prior module verdict and how to prove exact delivery.

### Modified Capabilities

None.

## Impact

The existing checked-load and compilation proof owner in the source workflow, its reference and Pester tests. The default route handles old or incomplete evidence. No installed migration, external service, development cluster or managed project patch.
