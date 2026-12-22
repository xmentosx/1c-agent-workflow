# Projects with several components

Use this when `.agent-1c/project.json` contains `components`, or the user asks to add a second 1C configuration, a service, a web or native part. A project without `components` is one 1C configuration and needs nothing from this page. Never add the section unasked.

## Pick the component first

Run `component-context -ComponentPath <file>` before editing when ownership is unclear. An ambiguous answer is a question for the user, not a guess. Change only the chosen component; a dependency listed in `affectedBy` is a prompt to judge the impact, not a reason to rebuild everything.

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
- In a separate repository commit there first, then run `component-pin` and commit `project.json`. `component-publish` shows what would be pushed and pushes only with `-ConfirmComponentPush`, after the user agrees.
- `component-inputs` prints one identity for the project and all pinned commits. A build passes it back as `-ExpectedInputIdentity` to prove that it uses the same sources.
- When Git owns `src/cf`, external parts must be restored in a fresh clone, or the owner changes between Git and storage: [Git components](component-git-source.md).
- GitLab, Jenkins, a remote MCP or the internet may be unavailable. Continue every local step and report only the missing external proof.
