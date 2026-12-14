# Proposal

## Why

The [vatest pilot](../allow-intermediate-bsl-checks/evidence.md) spent 661 seconds in the deferred module check. Requiring the developer to specify Fast and limiting it to a single small common module made the intermediate path unavailable for routine edits involving UI and server code.

## What Changes

- Teach the installed agent to choose Fast when a runtime observation determines the next implementation step. Keep the unqualified direct command and final check ordinary.
- Evaluate the complete batch of existing modules and supported presentation edits on the isolated branch. Support managed forms, additional BSL module types and larger source files without silently accepting a partial list.
- Use one structural BSL check across supported contexts. Remove the optional OneScript compiler and support balanced region edits. Do not construct a second configuration.
- Preserve the existing pending marker, ordinary validation, proof, rollback and export boundaries.

## Capabilities

### New Capabilities

- `intermediate-check-selection` covers the routing decision and whole-batch eligibility.

### Modified Capabilities

None in the published spec tree. This revises the initial pilot restrictions of allow-intermediate-bsl-checks.

## Impact

Managed agent instructions, branch load eligibility, test fixtures and references. No new service, permanent policy switch, database topology, background worker, automatic rollback or production authority.
