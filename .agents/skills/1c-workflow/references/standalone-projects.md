# Standalone projects and component builds

Use this for a web, service, Python, .NET or native part that is built and checked with its own tools. No action here starts 1C, reads infobase settings or uses the network by itself; a declared command does whatever its tool does.

## Declare a component

Add the commands to a component in `.agent-1c/project.json`:

```json
{
  "componentId": "web",
  "kind": "web",
  "sourceProvider": "git",
  "path": "web",
  "build": [{ "command": "npm", "args": ["run", "build"], "timeoutSeconds": 600 }],
  "test": [{ "command": "npm", "args": ["test"] }],
  "package": [],
  "artifacts": ["web/dist"]
}
```

- `build`, `test` and `package` are optional. Each holds one `{ command, args, workingDirectory, timeoutSeconds }` object or an array. `workingDirectory` is project-relative and defaults to the component path. The timeout defaults to 1800 seconds.
- A command is an executable plus an argument array, never a shell line. `npm` and other `.cmd` tools work as is. Declare an interpreter for a script: `powershell.exe` with `-NoProfile`, `-File` and the path.
- The log is read as UTF-8. A tool that writes another code page still works, but its non-ASCII output may be unreadable in the log.
- `artifacts` lists files or directories to hand over; `*` and `?` work only in the last segment. Keep generated files ignored by Git, or list them here, so that a build does not count as a source change.
- For a component in another repository, paths outside this project are relative to that repository.

## Build, check and hand over

```powershell
.\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -ProjectRoot . -Action component-build -ComponentId web
.\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -ProjectRoot . -Action component-package -ComponentId web
```

`component-build` runs build, test and package commands in that order and stops at the first failure. It stores evidence in `.agent-1c/runtime/component-checks/` and a log in `logs/components/`. The evidence covers the exact source bytes, the commands and the artifact hashes; an edit makes it stale.

| Status | Meaning |
| --- | --- |
| `passed` | every declared step and the tests passed, all artifacts exist |
| `partial` | no tests are declared, or some steps were not run; never report it as verified |
| `unverified` | a declared tool is not installed here; install it or check elsewhere |
| `failed` | a command, artifact or source problem; `error` names it and the exit code is non-zero |
| `not-run` | the component declares no commands |

`component-package` copies the recorded artifacts with `component.manifest.json` to a new directory under `artifactsPath`, or `build/result/components/<id>` by default. With `verificationPolicy=warn` an unverified result is handed over with its real status and `limitations`; with `block` it stops. Missing or changed artifacts always stop it: run `component-build` again.

## Start a project without 1C

Only at the user's explicit request. Put `{ "components": [ ... ] }` in a JSON file and run the bootstrap script with it:

```powershell
.\install-agent-1c-workflow.ps1 -ProjectRoot <project> -InitMode standalone -ProjectComponentsPath <file>
```

In a project that already has the package use `agent-1c.ps1 -Action init-project -InitMode standalone` with the same parameter. Components already declared in `project.json` need no file.

It writes `projectKind: "standalone"`, prepares Git and `.gitignore`, and makes no commit. It installs no 1C platform, MCP servers, Vanessa, UI tools or client commands. A repeat is safe: existing components, settings and sources stay unchanged.

Use ordinary Git branches. Actions that need an infobase stop with the action to use instead. To add 1C later, remove `projectKind` from `project.json` and run the ordinary `-InitMode wizard`. An existing 1C project does not need this mode: declare the extra components next to its configuration.
