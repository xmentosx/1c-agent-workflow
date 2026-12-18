# Tasks

## 1. Architecture and compatibility foundation

- [ ] 1.1 Approve the package-architecture checkpoint for per-component state, locks, source ownership and aggregate result without introducing a second global coordinator. Verify the decision is recorded in `docs/package-architecture.md` or an accepted ADR.
- [ ] 1.2 Inventory current single-component assumptions in init, branch state, source sync, check, result, review scope, storage transfer, MCP selection and client templates. Verify the inventory names owner, input, output and legacy behavior for every affected route.
- [ ] 1.3 Define the explicit component manifest schema and the legacy normalization to `onec-main`. Verify old `project.json` fixtures remain byte-compatible when no components are declared.

## 2. Agent context and component routing

- [ ] 2.1 Implement read-only component inventory and context reporting. Verify an unambiguous request resolves one component and its dependencies.
- [ ] 2.2 Add path, repository, infobase and MCP ownership guards. Verify a wrong component target fails before an external side effect.
- [ ] 2.3 Add ambiguity handling and component selection to client-facing context. Verify a legacy one-component project does not show a new mandatory question.

## 3. Source providers and Git delivery

- [ ] 3.1 Add provider-specific source bindings for `git`, `onec-storage` and `local`. Verify legacy `sourceUsesRepository` projects normalize to `onec-storage` without mutation.
- [ ] 3.2 Implement Git component delivery preparation with per-repository scope, component checks, commit receipt and exact source identity. Verify no storage command is called for a Git component.
- [ ] 3.3 Implement project manifest updates for external component commits. Verify a project branch records exact candidate commits and rejects a moving ref at result or release time.
- [ ] 3.4 Preserve and route existing storage lock, review and auto commit commands by provider. Verify a mixed project produces separate Git and storage delivery reports.
- [ ] 3.5 Add explicit push and MR continuation with user authorization. Verify local preparation works without network and an interrupted push does not duplicate the component commit.

## 4. Component-aware lifecycle

- [ ] 4.1 Add per-component source paths, tests, artifacts and runtime state while retaining the primary legacy fields. Verify one project branch can contain two independent 1C components with separate infobases.
- [ ] 4.2 Make refresh and load select only the affected 1C components. Verify a service-only change does not start 1C and a cross-component change runs the declared integration route.
- [ ] 4.3 Extend `itl-check` selection and evidence to component scope. Verify unchanged components are not silently claimed as checked and aggregate status preserves partial results.
- [ ] 4.4 Extend `itl-result` to per-component manifests plus a project manifest. Verify legacy projects still receive the existing CF/CFE report and paths.

## 5. Standalone and mixed projects

- [ ] 5.1 Add explicit standalone initialization without source infobase or platform questions. Verify a web-only and Python-only project can initialize offline with local tooling.
- [ ] 5.2 Add standalone build, test, package and result adapters. Verify no 1C process is launched for a service-only route.
- [ ] 5.3 Connect existing HTML/JS, native toolchain and external-service guidance to component adapters. Verify one mixed pilot covers 1C HTML, Rust native and one external service.

## 6. PM5 GitLab migration integration

- [ ] 6.1 Bind the Git source provider to the PM5 XML source and extension layout described by ADR 0011 and ADR 0012. Verify GitLab master and exact component commits reproduce a branch source.
- [ ] 6.2 Support a project with PM5 Git components and a legacy storage component in parallel. Verify source provider transitions are explicit and Git and storage never write the same component concurrently.
- [ ] 6.3 Add release manifest and CI input identity for project commit plus all component commits. Verify the same manifest rebuilds the same component set.

## 7. Acceptance and rollout

- [ ] 7.1 Run the compatibility matrix from `test-plan.md` on an unchanged simple 1C project. Verify init, branch creation, check, result, refresh and storage behavior remain unchanged.
- [ ] 7.2 Run multi-1C, hybrid Git/storage and standalone pilots with remote GitLab/Jenkins/MCP unavailable where the route is local. Verify unrelated components continue and unavailable evidence is labeled.
- [ ] 7.3 Update installed workflow guidance and client templates only after source tests and Targeted pass. Verify legacy update has no unrequested project migration.

