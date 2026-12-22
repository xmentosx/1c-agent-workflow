# Tasks

## 1. Architecture and compatibility foundation

- [x] 1.1 Approve the package-architecture checkpoint for per-component state, locks, source ownership and aggregate result without introducing a second global coordinator. Verify the decision is recorded in `docs/package-architecture.md` or an accepted ADR. The active change design records the checkpoint and retains the existing lifecycle owner.
- [x] 1.2 Inventory current single-component assumptions in init, branch state, source sync, check, result, review scope, storage transfer, MCP selection and client templates. Verify the inventory names owner, input, output and legacy behavior for every affected route.
- [x] 1.3 Define the explicit component manifest schema and the legacy normalization to `onec-main`. Verify old `project.json` fixtures remain byte-compatible when no components are declared.

## 2. Agent context and component routing

- [x] 2.1 Implement read-only component inventory and context reporting. Verify an unambiguous request resolves one component and its dependencies.
- [x] 2.2 Add path, repository, infobase and MCP ownership guards. Verify a wrong component target fails before an external side effect.
- [x] 2.3 Add ambiguity handling and component selection to client-facing context. Verify a legacy one-component project does not show a new mandatory question.

## 3. Source providers and Git delivery

- [x] 3.1 Add provider-specific source bindings for `git`, `onec-storage` and `local`. Verify legacy `sourceUsesRepository` projects normalize to `onec-storage` without mutation.
- [x] 3.2 Implement Git component delivery preparation with per-repository scope, component checks, commit receipt and exact source identity. Verify no storage command is called for a Git component.
- [x] 3.3 Implement project manifest updates for external component commits. Verify a project branch records exact candidate commits and rejects a moving ref at result or release time. `component-pin` records the commit; result export checks pins before and after the 1C export. Task 6.3 must call the same manifest check from the release route.
- [x] 3.4 Preserve and route existing storage lock, review and auto commit commands by provider. Verify a mixed project produces separate Git and storage delivery reports. `component-delivery-report` derives each report from its owner; storage commands serve only the component that owns `src/cf` until task 4.1 adds separate contours.
- [x] 3.5 Add explicit push and MR continuation with user authorization. Verify local preparation works without network and an interrupted push does not duplicate the component commit. `component-publish` previews without a network, pushes the prepared commit only with `-ConfirmComponentPush` and proves delivery by the remote ref.

## 4. Component-aware lifecycle

- [x] 4.1 Add per-component source paths, tests, artifacts and runtime state while retaining the primary legacy fields. Verify one project branch can contain two independent 1C components with separate infobases.
- [x] 4.2 Make refresh and load select only the affected 1C components. Verify a service-only change does not start 1C and a cross-component change runs the declared integration route.
- [x] 4.3 Extend `itl-check` selection and evidence to component scope. Verify unchanged components are not silently claimed as checked and aggregate status preserves partial results.
- [x] 4.4 Extend `itl-result` to per-component manifests plus a project manifest. Verify legacy projects still receive the existing CF/CFE report and paths.

## 5. Standalone and mixed projects

- [x] 5.1 Add explicit standalone initialization without source infobase or platform questions. Verify a web-only and Python-only project can initialize offline with local tooling.
- [x] 5.2 Add standalone build, test, package and result adapters. Verify no 1C process is launched for a service-only route.
- [x] 5.3 Connect existing HTML/JS, native toolchain and external-service guidance to component adapters. Verify one mixed pilot covers 1C HTML, Rust native and one external service.

## 6. PM5 GitLab migration integration

- [x] 6.1 Bind the Git source provider to the PM5 XML source and extension layout described by ADR 0011 and ADR 0012. Verify GitLab master and exact component commits reproduce a branch source.
- [x] 6.2 Support a project with PM5 Git components and a legacy storage component in parallel. Verify source provider transitions are explicit and Git and storage never write the same component concurrently.
- [x] 6.3 Add release manifest and CI input identity for project commit plus all component commits. Verify the same manifest rebuilds the same component set.

## 7. Acceptance and rollout

- [x] 7.1 Run the compatibility matrix from `test-plan.md` on an unchanged simple 1C project. Verify init, branch creation, check, result, refresh and storage behavior remain unchanged.
- [x] 7.2 Run multi-1C, hybrid Git/storage and standalone pilots with remote GitLab/Jenkins/MCP unavailable where the route is local. Verify unrelated components continue and unavailable evidence is labeled.
- [x] 7.3 Update installed workflow guidance and client templates only after source tests and Targeted pass. Verify legacy update has no unrequested project migration.

## 8. Один формат и привязка к реестру

- [x] 8.1 Read both declaration forms through one owner and build the MCP composition from it. Verify a project with the new form prepares its clients and a project without `components` keeps its export.
- [x] 8.2 Resolve the registry product per component. Verify that a second configuration never receives the sources of the project product by omission.
- [x] 8.3 Report Mantis, SPPR and sources for the selected component without network access. Verify an unavailable registry copy never falls back to another component.
- [x] 8.4 Add `component-set` with preview and complete validation before the write. Verify rejected requests leave `project.json` unchanged.

## Execution order

The change is implemented in vertical slices. Each slice keeps the legacy
single-1C route usable and is registered before the next slice starts.

1. Foundation and read-only model. Complete 1.1-1.3 and 2.1-2.3 with a
   component inventory, legacy normalization to `onec-main`, deterministic
   component context and ownership failures. No lifecycle mutation is allowed
   in this slice.
2. Source delivery. Complete 3.1-3.5 by adding provider capabilities and Git
   receipts while routing existing storage commands unchanged.
3. Component lifecycle. Complete 4.1-4.4 with scoped refresh, checks, results
   and independent 1C infobase state.
4. Standalone and mixed projects. Complete 5.1-5.3 with local web/service
   adapters and the mixed 1C, HTML/JS, Rust and service pilot.
5. PM5 migration integration. Complete 6.1-6.3 only after the generic
   lifecycle is stable.
6. Acceptance and rollout. Complete 7.1-7.3, then publish the accumulated
   develop queue. Master promotion remains a separate request.

The first implementation slice is intentionally limited to the component
manifest reader, legacy compatibility and read-only context reporting. It
does not add mandatory initialization questions, change source delivery,
start 1C, or require GitLab, Jenkins or remote MCP access.

