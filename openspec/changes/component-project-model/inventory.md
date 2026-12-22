# Inventory of single-component assumptions

This inventory records the current owners and compatibility boundary before
component lifecycle changes are introduced. It is a routing document for the
remaining tasks in this change. It does not change runtime behavior.

| Route | Current owner | Input | Output | Legacy behavior to preserve |
| --- | --- | --- | --- | --- |
| Project initialization | `Initialize-Project` in the bootstrap/lifecycle helpers | Wizard or JSON answers, platform, project registry and the existing `project.json` fields | `.agent-1c/project.json`, `.dev.env` and managed client surfaces | A project without `components` keeps the current 1C questions and fields. The internal model exposes `onec-main` only after reading the config. |
| Branch state and infobase | lifecycle and branch-state helpers | `DevBranchName`, branch state and the primary infobase fields | branch state, runtime state and one primary branch infobase | Existing primary branch fields remain authoritative. New component state must be additive and scoped. |
| Source refresh and load | `Refresh-DevBranch`, `LoadFrom1cBase` and the existing source mode helpers | primary source paths, `sourceUsesRepository`, source infobase and storage mode | refreshed source tree and loaded branch infobase | Legacy `sourceUsesRepository=true` maps to `onec-storage`. Existing storage commands remain unchanged until provider routing is added. |
| Check and verification | `Check-DevBranch`, `Verify-DevBranch` and verification selection | branch source, tests, selected suites and current runtime | verification evidence and aggregate status | A legacy project keeps the current CF/CFE checks and does not require a component choice. |
| Result export | `Export-DevBranchResult` and auxiliary result helpers | branch source, result purpose and selected contour | existing CF/CFE result paths and receipts | Legacy result paths and report shape remain unchanged. A project with several components additionally gets component manifests and one project manifest. |
| Review scope | review-scope helpers and `get-review-scope` | changed paths, review range and purpose | review scope and source identity | Current review rules remain primary-centric until component path ownership is connected. |
| Storage transfer | `Invoke-RepositoryTransfer`, `Lock-ConfigRepositoryObjects` and repository-transfer helpers | storage mode, repository lock and transfer step | lock, review, auto-commit and transfer receipts | Storage is available only to the `onec-storage` component that owns `src/cf`. A Git, local or second storage component never enters this route. |
| MCP selection | existing product/MCP context and client adapters | project registry, MCP profile and client selection | MCP context and client configuration | Existing global or project MCP selection remains. Component MCP ownership is an additional guard and does not add a legacy init question. |
| Client command templates | managed skill references and command templates | installed project metadata and selected client | agent-facing commands and context | Existing commands continue to work for `onec-main`. Component selection becomes explicit only when a project declares multiple components. |

## Compatibility boundary

The first implementation slices are read-only. They normalize legacy data in
memory, report ownership failures before a mutation, and build provider
bindings without writing project files. No 1C process, storage transfer, Git
push, Jenkins job or remote MCP call is introduced by this inventory.

The next lifecycle changes must call the component context before invoking an
existing owner. They must keep the old owner for the legacy `onec-main` route
and add a provider-specific continuation for explicit components.
