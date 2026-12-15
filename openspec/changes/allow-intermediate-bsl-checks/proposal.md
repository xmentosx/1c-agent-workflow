# Proposal

## Why

A changed BSL module on vatest spent 776 seconds in CheckModules. [Equivalent load trials](../accelerate-equivalent-loads/evidence.md) proved that a corrected module can be reloaded, but also demonstrated two compiler errors missed by OneScript. The user accepted this risk for an isolated intermediate iteration provided ordinary verification remains mandatory.

## What Changes

- Add an explicit `-Fast` argument for intermediate development checks on the owned file copy. Limit deferral to existing common module bodies after a local compile-only preflight. Unknown or unsupported input retains native checking.
- Track an applied but unverified configuration separately. It may run the requested development tests. It cannot satisfy completion, transfer or final verification. The ordinary route must run the omitted native check even if sources no longer differ.
- Keep the ordinary command, pre-apply rollback and exact export checks unchanged for other operations. No new snapshots, daemon or automatic recovery loop.

## Capabilities

### New Capabilities

- `intermediate-bsl-verification` defines explicit provisional admission and final qualification.

### Modified Capabilities

None in the published spec tree. This narrowly revises the intermediate-load decision in the preceding change after the user's risk decision.

## Impact

The installed helper, existing checked-load and verification owners, command guidance and tests. Optional local OneScript support does not add a required installation. No extension, shared infobase, production or release scope is authorized by the switch.
