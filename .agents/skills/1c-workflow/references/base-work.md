# Work with an infobase without branches

Use this when `.agent-1c/project.json` has `"sourceMode": "base-only"`, or the user wants to query a base, reproduce an error, or write an extension, external processor or report without developing the configuration itself.

Here the main project folder on `master` is the working place. There is no `itldev/*` branch, no `src/cf` and no branch seed. `itl-status` names the working base.

## Create the project

Ask one extra question: work in the base itself or in one copy of it. Add the answer to the normal JSON answers of `init-project`:

| Field | Value |
| --- | --- |
| `workBase` | `direct`: the base itself, no copy. `copy`: one separate copy of a file base. For a server base prepare a copy with server tools, give its address as the base and use `direct` |
| `workBasePath` | An empty folder for the copy; empty places it inside the project |
| `firstWork` | Optional first extension, processor or report, started as soon as the project is ready: `{"kind":"extension\|processor\|report","mode":"new\|file\|existing","name":"...","filePath":"...","componentId":"..."}`. `existing` takes an extension that is already in the base; `componentId` is needed for a processor or report, and with `"ownRepository":true` for an extension that has its own storage in `componentRepositories` |

If the first work fails, the project stays ready and the report names the action that finishes it.

Recommend `copy` when other people use the base or its data matters: changes made in `direct` cannot be undone. A copy is disconnected from the 1C repository without its password. Repeat the same command after an interruption.

## What works here

- ROCTUP queries, Vanessa UI and `/itl-check` use the working base exactly as they use a branch base.
- `init-dev-branch-extension` creates an extension in the working base. For an extension that is already there run `set-dev-branch-extension -ExtensionName <name>` and then `dump-dev-branch-extension`.
- `/itl-check` compares the work with the commit that connected the base. `/itl-result` hands over the changed extension, processors and reports. Queries and tests alone have no result.
- In `direct` the configuration and data are never replaced. The Vanessa check installs its service extension `VAExtension` in the base and leaves it there. Say so before the first check in `direct`. A later update of the configuration by the base users does not make a passed check stale: repeat it before handing the result over.
- `sync-master` takes the copy again and discards changes made in the old one. Ask before it.
- Commit extension, processor and test sources to `master`; they reach later branches from there.

## Develop the configuration later

Run the ordinary `new-dev-branch` or `new-extension-dev-branch`. The first one dumps the configuration sources, which can take long, and changes the mode by itself. Existing work goes into the branch.

`"sourceMode": "reference"` keeps the sources for reading and refuses to load, export or transfer the configuration. `ITL_CONFIGURATION_READ_ONLY` names the exact step that allows it; take that step only after the user agrees.

## External processors and reports

They are components of kind `onec-processor` (`src/epf/<id>`) and `onec-report` (`src/erf/<id>`). They work the same way in branches.

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action init-external-file -ComponentId debts -ExternalFileKind report -ExternalFileName ОтчетПоДолгам
```

- For a ready file pass `-ExternalFilePath <file.epf|erf>` without kind and name. The file is unpacked into sources and is not changed.
- `-ComponentAppliesTo` lists the configurations the file is made for. It may be omitted when the project has one. The base of another configuration is connected as an [auxiliary contour](auxiliary-contours.md); `attached-readonly` is enough to open the file there.
- `/itl-check` builds the file and opens it with its main form in the base of every listed configuration. Designer reports success even for a broken module, so a build alone proves nothing. `notOpenedForms` lists other forms that nobody opened.
- `/itl-result` puts the finished `.epf` or `.erf` next to its manifest. It builds the file first when it was never built or its sources changed.
- Opening does not prove correct results. Cover behavior with a Vanessa feature when the task needs it.
