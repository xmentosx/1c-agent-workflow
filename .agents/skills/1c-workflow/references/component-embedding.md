# Built files inside 1C templates

Use this when a page, script or add-in built by one component is stored in a template of a 1C configuration or extension.

## Declare

```json
{ "componentId": "page", "kind": "html", "sourceProvider": "git", "repositoryPath": "editor", "path": "editor/page", "commit": "<exact commit>",
  "build": [{ "command": "npm", "args": ["run", "build:page"], "workingDirectory": "editor" }],
  "artifacts": ["editor/page/dist/page.html"],
  "embed": [{ "artifact": "editor/page/dist/page.html", "template": "src/cf/DataProcessors/Editor/Templates/Page" }] }
```

- `template` is the template folder in the 1C sources, without `Ext` or an extension. Text, binary data and add-in templates are supported. Create the template itself once through the usual metadata tools.
- An add-in whose common template carries the version: `"template": "src/cf/CommonTemplates/Engine_{version}"` with `"versionFile": "editor/engine/VERSION"`. The file holds only a version such as `1.4.0`; the name gets four numbers, `Engine_1_4_0_0`.
- Name the component in `dependencies` of the configuration, so that its change also selects the 1C check.
- Parts that must match, such as an engine and the page that contains it, belong in one repository. Keep that folder in `.gitignore`: every branch has its own copy, see [component-restore](component-git-source.md).

## Embed

Work in a development branch. Run `component-build`, then:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action component-embed -ComponentId page
```

`-ComponentPreview` shows the changes and writes nothing. The command writes the files of the last successful build and records their commit, version and SHA-256 in `embedded` of `project.json`; never edit that field. Then check the 1C part with `/itl-check` and commit the templates together with `project.json`. Before the result, commit in the component repository, build, embed and run `component-pin`.

- `ITL_COMPONENT_TEMPLATE_CHANGED`: the template holds something that this command did not write: a manual edit, a merge or a version from the 1C storage. Nothing was changed. Compare it with the build and move needed edits into the component sources. Use `-ReplaceEmbeddedTemplate` only after the user agrees to drop the content; `replacedCopies` names the kept copy.
- After a merge conflict in a built template do not merge its text. Build the merged sources and embed again.
- A new version renames the template and keeps its uuid. `mentions` lists sources with the old name; correct them. The next load into the infobase is usually a full one.
- The component stays `partial` while its checked build is not embedded.

A developer of 1C code needs neither the repository nor its tools. `component-status` shows the embedded commit and `recorded`, `changed`, `not-embedded` or `unavailable` for every template.
