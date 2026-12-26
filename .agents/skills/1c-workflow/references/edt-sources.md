# 1C sources edited in 1C:EDT

Use this when a configuration or an extension is developed in EDT. The EDT project is its source; the Designer XML in `path` is generated from it. Both are committed. The infobase, checks and results keep using the XML.

## Declare

```json
{ "componentId": "main", "kind": "onec-configuration", "sourceProvider": "git", "path": "src/cf", "edtProject": "edt/Main" }
```

- `edtProject` is the folder with `.project`, `DT-INF` and `src`, inside this repository and outside `path`. Create it once by importing `path` in EDT.
- An extension that changes forms of its configuration also needs the EDT project of that configuration: declare `edtProject` there as well. Its name must be the `Base-Project` of the extension and its version the one the extension was made for. Without it EDT exports wrong forms and reports no error, so the command stops with `ITL_EDT_BASE_REQUIRED`.
- A component owned by a 1C storage cannot have an EDT project. Move its ownership to Git first: [Git components](component-git-source.md).

## Export

Save the files in EDT, then in a development branch:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action component-edt-export -ComponentId main
```

Then run `/itl-check` and commit the EDT project, the XML and `project.json` together. `-ComponentPreview` lists the changes and writes nothing. The command needs an installed EDT; set `EDT_CLI_PATH` in `.dev.env` to `1cedtcli.exe` if it is not found. EDT may stay open. A large configuration takes minutes.

`/itl-check` stops with `ITL_EDT_NOT_EXPORTED` when the EDT project has edits that are not in the XML: run the export and repeat the same check. Other components are still checked. If there is no EDT on this computer, the author of the edits exports and commits them. Only with the user's consent repeat the check with `-AllowOutdatedEdt`: it checks the XML as it is, and the component stays unchecked.

**`/itl-result` transfers the XML and does not stop.** Run the export before it when `component-status` reports `edt.state` other than `current`.

- `ITL_EDT_XML_CHANGED`: the XML holds an edit made past EDT: through an infobase, by hand or by a merge. Nothing was changed. Move the needed edits into the EDT project. Use `-ReplaceDesignerChanges` only after the user agrees to drop them; `replacedCopies` names the kept copies.
- `ITL_EDT_EXPORT_FAILED`: the message and the log come from EDT. The XML is intact. Correct the project in EDT and repeat. `IllegalStateException` from EDT 2026.1.0 on an adopted form with a Gantt chart points to a defect of EDT: do not rework the form, tell the user.
- After a merge resolve the EDT project first, then export again instead of merging the XML by hand.
- The export does not check code. `/itl-check` does.
- `Ext/ParentConfigurations.bin` and `ConfigDumpInfo.xml` are never replaced. Change vendor support rules through Designer.
