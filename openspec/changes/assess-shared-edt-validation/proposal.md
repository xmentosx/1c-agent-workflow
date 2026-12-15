# Proposal

## Why

The [intermediate check experiment](../broaden-intermediate-bsl-checks/evidence.md) allowed an unknown type to reach a branch database. Project-aware EDT analysis offers earlier diagnostics. Installing EDT per workstation or allocating an instance per developer would multiply operational cost.

## What Changes

- Evaluate the same client requests against a single EDT process with one reusable project and with multiple separate projects. Measure freshness, interference, waiting time and memory.
- Compare text parsing, module context, exported declarations and selected metadata on copies of 70 vatest modules. Measure the effect of valid and missing dependencies separately.
- Decide whether to proceed with a shared service. Keep the experiment local. No deployment, product writes, dependency installation or changes to workflow verification.

## Capabilities

### New Capabilities
- `shared-edt-assessment` defines the experimental acceptance criteria for selecting a shared validation architecture.

### Modified Capabilities

None.

## Impact

Research artifacts and isolated workspaces only. No change to platform verification, rollback, client configuration or installed state. Production licensing and security remain separate deployment decisions.
