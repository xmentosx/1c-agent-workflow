# Proposal

## Why

The shared EDT study (queued change assess-shared-edt-validation, commit 942e63c3) found all ten broken real calls with interface context and none without it. Four clients shared one CLI successfully. Native platform checks are too expensive for repeated edit feedback.

## What Changes

- Add an optional isolated diagnostics service using one server-side EDT CLI. Combine selected project diagnostics with a configured syntaxcheck tool. No developer-side EDT.
- Build a bounded context from saved branch sources and the previous Designer tree. Automatically request feedback before an intermediate load. Treat incomplete checks and transport failures as advisory.
- Require explicit operator selection of network destinations. Leave rollout, licensing and system provisioning outside this source change.

## Capabilities

### New Capabilities
- `shared-edt-validation` defines early, revision-bound diagnostics for development iterations.

### Modified Capabilities

None.

## Impact

Standalone host component and managed development helper. The service owns its private workspace, bounded queue and child process only. No new native evidence, infobase access, client installation, automatic service deployment, final gate change or rule-fork modification.
