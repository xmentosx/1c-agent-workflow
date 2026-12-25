# Projects with several components

Use this when `.agent-1c/project.json` contains `components`, or the user asks to add a second 1C configuration, a service, a web or native part. A project without `components` is one 1C configuration and needs nothing from this page. Never add the section unasked.

## Pick the component first

Run `list-components -ComponentPath <file>` before editing when ownership is unclear. An ambiguous answer is a question for the user, not a guess. Change only the chosen component; a dependency listed in `affectedBy` is a prompt to judge the impact, not a reason to rebuild everything.

`component-status` shows what changed since master, how each part is checked and which evidence is current. It starts nothing.

## Declare

```json
{
  "components": [
    { "componentId": "main", "kind": "onec-configuration", "path": "src/cf" },
    { "componentId": "exchange", "kind": "onec-configuration", "path": "src/configs/exchange", "contour": "exchange" },
    { "componentId": "engine", "kind": "native", "path": "native/engine", "build": [{ "command": "cargo", "args": ["build", "--release"] }] },
    { "componentId": "api", "kind": "service", "sourceProvider": "git", "repositoryPath": "../api", "path": "app", "commit": "<exact commit>" },
    { "componentId": "contract", "kind": "integration", "path": "tests/contract", "dependencies": ["exchange", "api"], "contour": "exchange" }
  ]
}
```

- `src/cf` belongs to the branch infobase. Every other 1C configuration needs its own infobase: configure it as an [auxiliary contour](auxiliary-contours.md). `contour` is needed only when several contours load the same path; `@branch` names the branch infobase. An extension can share the base of its configuration, two configurations cannot.
- Commands, artifacts and projects without 1C: [standalone projects](standalone-projects.md). Boundaries between HTML, Native API, services and 1C: [mixed components](mixed-components.md).
- `integration` marks a check that runs whenever one of its dependencies changes.
- `embed` puts built pages and add-ins into 1C templates: [embedding](component-embedding.md).
- `edtProject` names the 1C:EDT project that the Designer XML is generated from: [EDT sources](edt-sources.md).

- Processors, reports and configurations without sources: [work without branches](base-work.md).

When the user wants to see or edit the composition themselves, run `component-page` in the background: it opens a page in their browser and ends when they save or close it, or after 30 minutes without use. Do not open it unasked. The same holds for `project-panel`, the page of the whole project: branches, results, `.dev.env` and the workflow version. It starts the ordinary commands, so continue an operation that stopped there with that same command. `status -Mode json` gives the same state as data.

Add or change components with `component-set`, not by editing the file: it checks paths, dependencies, contours and registry projects before it writes.

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action component-set -ProjectComponentsPath <file.json> -ComponentPreview
```

The file has the form shown above and lists only what changes. A listed field replaces the declared one, `null` removes it, other components stay as they are. Show the preview to the user, then repeat without `-ComponentPreview`. The first request in an ordinary project also declares its existing configuration as `onec-main`. To take components out, list their ids: `{ "remove": [ "api" ] }`. Only the description is removed; files, infobases and settings stay. A component that others need, and the main configuration, are not removed.

`preparation` in the answer names what is still missing, such as an infobase.

## Registry product, MCP, Mantis and SPPR

- The project `productProject` belongs to the main configuration (`src/cf`), its extensions and the parts without 1C. Another configuration starts without a product, so sources of two products never mix.
- Bind that configuration with `"productProject": { "projectId": "<id>" }`. Use `"catalogMode": "registry"` when it belongs to the project's product, `"local"` to detach any component. Published ids: `vibecoding1c-mcp-status -CatalogAction list`.
- An extension, external processor or report belongs to at least one configuration and may name several in `appliesTo`. An extension is matched by path when the field is absent.
- Before using Mantis or SPPR run `vibecoding1c-mcp-status -CatalogAction context -ComponentId <id>`. At `local` or `registry-unavailable` do not borrow the project of another component.
- MCP targets are named `component/<id>`, with `.` instead of `/`. Run `sync-client-mcp` after a change.

## Load, check, hand over

`/itl-check` and `/itl-result` keep their names and serve every changed component. Use the actions directly to choose:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action check-components -ComponentId exchange,api
```

`component-update` only loads changed or outdated 1C bases, and `export-component-result` writes component manifests and one project manifest.

- `unchanged` means not checked. Never report it as passed. `partial`, `stale` and `unverified` name what is missing in `reason`.
- One failure does not stop the others. Fix the named component and repeat the same command; current evidence is reused.
- After a branch refresh the report names bases that lag behind their sources.

## Sources and commits

- Each component has one source owner: `git`, `onec-storage` or `local`. Storage commands never touch a Git component.
- An extension with its own storage is transferred from its extension branch by the same `lock-config-repository-objects` and `repository-transfer` steps: [Extension transfer](verification-result.md#extension-transfer). A second configuration or a Designer-only object still goes through Designer.
- In a separate repository commit there first, then run `component-pin` and commit `project.json`. It records the commit for every component of the same working copy. `component-publish` shows what would be pushed and pushes only with `-ConfirmComponentPush`, after the user agrees.
- `component-inputs` prints one identity for the project and all pinned commits. A build passes it back as `-ExpectedInputIdentity` to prove that it uses the same sources.
- When Git owns `src/cf`, external parts must be restored in a fresh clone, or the owner changes between Git and storage: [Git components](component-git-source.md).
- GitLab, Jenkins, a remote MCP or the internet may be unavailable. Continue every local step and report only the missing external proof.
