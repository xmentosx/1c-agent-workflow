# Faster installed branch checks

## Why

On 2026-12-12 the vatest pilot changed only one publication feature after a full pass. The unfiltered run compact-20261212-091812-995-45c10c19 at workflow 200aa4c7 took 871.603 s. The last 252.740 s covered assessment and reporting. The configuration and YAxUnit source trees were identical but 94 unit cases ran again. Three ToolingProbe launches preceded the two runners. The measured case times alone cannot explain this latency.

## What Changes

- Profile opt-in costs of Git, classification, proof assessment, reporting and 1C processes on the existing branch.
- Reuse the same verified observation inside a stable phase. Separate independent test inputs only when the exact target and all material conditions remain established.
- Compare four repeated changes, document exceptions, and keep normal command output bounded.

## Capabilities

### New Capabilities
- `installed-check-performance` covers optional measurement, safe component reuse and comparable pilot evidence.

### Modified Capabilities

None.

## Impact

The installed verification, Git, tooling and reporting helpers, their focused tests and on-demand reference change together. Keep the existing selection, component evidence, process guard, rollback and repair owners. No new service, permanent telemetry, forced migration, extra runner or weaker acceptance. Old or ambiguous evidence takes the normal verification path.
