# Design

## Context

The Release runner binds a live checkpoint to the exact project and worktree. Its local capability cache is under that worktree. Qualification copies are keyed by the capsule and candidate, then disposed with archived evidence. The client-selection identity embeds absolute roots. It is therefore suitable for in-copy continuation, while a new root requires a verified evidence transfer before any reuse.

The retained 26e2ff38 and f385a10b checkpoints have the same capsule identifier, project settings hash and client roles after mapping paths inside each owned copy. Their freshly generated baseline and post-configuration snapshot SHA-256 values differ. Matching client roles and capsule identifiers alone do not establish equivalent workload. Preserve byte validation of each snapshot and require an authoritative equivalence witness for the state consumed by the scenario. When that witness is unavailable, execute the scenario.

## Goals / Non-Goals

Keep each candidate in its own disposable copy. Let the Release owner admit applicable immutable evidence through the existing producer, retention and admission paths. The implementation scope covers completed stages and a read-only plan view. In-flight checkpoint migration and changes to the server-reset or result-cleanup contract are outside this change.

## Decisions

The architecture checkpoint was accepted on 2026-12-01. The current Release owner reads completed evidence from the existing delivery store. It uses the latest Release observation from the existing verified run index and treats an ambiguous newer outcome as a reason to run the scenario. It copies only the verified report and JUnit into its own checkpoint. The original fixture is disposed through its existing owner. The new route has no additional wait or recovery authority.

For `extension-smoke`, the implemented comparison requires the exact post-configuration snapshot SHA and verified state and environment from the current `config-cadence` checkpoint. Only paths rooted in the proven disposable copy are mapped to roles. `config-cadence` creates a timestamped metadata comment, and adjacent historical candidates produced different snapshot bytes. Those cases still use live E2E. A future alternative proof of workload equivalence needs evidence about which metadata and data the scenario consumes.

1. Keep the existing root-bound checkpoint for same-copy continuation. Define cross-copy equivalence at the Release scenario boundary. Bind the original capsule and actual seed/state witnesses, candidate source delta and current qualification, stage inputs and dependencies, project settings, resolved client roles, platform, artifacts and evidence SHA. Validate containment and role correspondence of disposable roots before accepting equivalent role identities. Preserve external roots and identities.
2. Use the existing Release evidence owner and the retained artifacts it already seals. Bind admission to the original certificate and its proof bytes. A transfer must carry enough support to preserve every downstream contract. If the support is absent or depends on unrecoverable mutable state, run the scenario. Select the durable handoff and retention boundary at the architecture checkpoint.
3. Qualify extension-smoke first. Review the actual reads of ondemand-mcp before narrowing its source dependencies. Admit its evidence only with matching executable and proofs for both backend families.
4. Use the same decision in plan and runner. Report certificate provenance or rejection. The runner rechecks current inputs and newer applicable failures before using any proof. Keeping a shared mutable fixture would avoid root changes, and would also add state and recovery coupling between candidates. Retain the current disposable lifecycle.

## On-demand MCP admission review

The immutable stage reports for `26e2ff38` and `f385a10b` match their recorded SHA-256 values. Both are native reports with matching facade, relay and client CFE SHA-256 values, passing cleanup for both backend families, and passing Vanessa missing-state recovery. The audited Release runs spent 803,424 ms and 893,033 ms in the stage. The later candidate also changed `agent-1c.repository-transfer.ps1`, which is covered by the current source path set.

The stage prepares the active primary infobase before probing. Preparation applies YAxUnit and proves its runtime properties. ROCTUP reads the primary infobase. Vanessa also opens a separately planned service infobase with `client_mcp`, while its TestClient uses the primary infobase with `VAExtension`. The two reports record different live `client_mcp` content hashes despite identical CFE SHA-256 values. The observed pair therefore fails the exact runtime check. The reports contain outcomes and executable hashes, while the actual primary and service workload inputs needed for a new comparison are unavailable. The baseline and post-configuration snapshots describe different boundaries from the prepared live probes.

A transfer must establish the two current database roles and their actual relevant state where the native probes consume them. It must preserve the preparation and runtime-property proof and bind the actual probe executable chain, feature bytes and both backend reports. Evaluate the potential saving after that preparation cost. Exact component qualification still runs the live capability. Until the Release owner can establish these inputs and validate a positive cross-copy case and changed-input fallback, the disposable-copy route executes the native stage.

## Risks / Trade-offs

Path equivalence can hide a change of stand or configuration. Bind the immutable capsule, compare actual workload state, verify the role mapping and fail closed. Proof recovery may cost more than the stage saves. Measure the existing and proposed wall times as well as executed work, including retention and admission overhead. Proofs from legacy copies with missing witnesses fall back to live execution.
