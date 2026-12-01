# Proposal

## Why

Adjacent Release runs restored the same capsule and used the same configured clients, yet each candidate used a different absolute fixture directory. The native stage fingerprint includes those directories through the client identity and the completed capability cache lives under the previous disposable worktree. Between `26e2ff38` and `f385a10b`, `extension-smoke` and its configuration and seed dependencies had no changes in their declared source paths, but the stage ran again. The earlier `48c58145` to `26e2ff38` transition did change lifecycle inputs and is a negative comparison. In Release #136, `extension-smoke` took 8 min 13 s and `ondemand-mcp` took 13 min 23 s.

## What Changes

- Admit completed `extension-smoke` proof in another disposable copy of the same qualified baseline when the Release owner can establish equivalent inputs and verify all retained evidence.
- Evaluate `ondemand-mcp` independently. Preserve its exact executable and both backend contracts. The later candidate changed a source file matched by its declared inputs, so that comparison alone cannot establish eligibility.
- Expose why each candidate proof was accepted or rejected through the existing plan and stage report. Keep live execution for changed, failed, missing or unproven inputs.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `reproducible-source-qualification` adds per-scenario admission of retained Release evidence across disposable copies of a qualified baseline.

## Impact

The Release runner and existing qualification evidence owners gain a read-only admission boundary for retained evidence. Before implementation, agree on the architecture checkpoint for the handoff from a disposed fixture to a new owner. Acceptance requires a positive cross-copy run, a negative changed-input run and preservation of the unchanged proof bytes.
