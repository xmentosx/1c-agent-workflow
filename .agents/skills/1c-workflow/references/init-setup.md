# Initialization And Setup Reference

Use this reference for first-time bootstrap, tool readiness, workflow refresh, and configured rules refresh. Routine installed-project actions should use `1c-workflow-fast` or the helper directly. For a suspected workflow defect or temporary patch, use `workflow-incidents.md`; workflow replacement retires the recorded patch and preserves its report. A same-version update preserves an active patch and skips package copying.

## State Files

Create and maintain:

- `.agent-1c/project.json`: non-secret project settings.
- `.agent-1c/tools.json`: configurable software checks and install suggestions.
- `.agent-1c/dependency-lock.json`: committed dependency lock manifest for workflow/rules, Vanessa Automation, compatible ROCTUP/Vanessa backends, and the `itl-ondemand-mcp` Windows x64 executable with URLs/SHA256. The installed workflow defines the versions; legacy `fresh`/`locked` are aliases of `workflow`. See [dependency versions](../../../../docs/itl-workflow/dependency-versions.md).
- `.agent-1c/dev-branches/<safe-dev-branch-name>.json`: local branch runtime state; ignored by Git.
- `.agent-1c/source-infobase-unsafe-action-protection.json`: local confirmation bound to the source infobase kind/identity and `IB_USER`; ignored by Git and never contains the password.
- `.agent-1c/mcp/state.json` and `.agent-1c/mcp/vibecoding1c-selection.json`: local MCP runtime and developer selection; ignored by Git.
- `.dev.env`: local secrets and machine-specific values; never commit it.
- `.agents/skills/1c-workflow/`, `.agents/skills/1c-workflow-fast/`, `.agents/skills/product-docs/`, `.agents/skills/itl-user-guides/`, `.agents/skills/itl-roctup-1c-data/`, `.agents/skills/itl-vanessa-ui-mcp/`, `.agents/skills/itl-remote-runner/`, `.agents/skills/itl-remote-agent/`, and `.agents/skills/itl-performance/`, `.agents/skills/itl-document-change/`, and `.agents/skills/itl-publish-change-to-mantis/`: shared skills installed with the workflow package.
- `.agents/skills/1c-workflow/kilo-command-templates/`: tracked canonical Kilo templates.
- Ignored native `itl*` commands, skills, or prompts for every attached client. Codex receives context-specific `.agents/skills/itl*/SKILL.md` wrappers with explicit-only invocation. OpenSpec commands remain owned by `ai_rules_1c`.
- `aiRules.tools` owns the installed client set; the current invocation selects one session client. The wizard preselects the executing client: Enter installs only it, while comma/whitespace-separated numbers or names add clients. Init/update/refresh write the selected set's rules, skills, commands, and MCP configs (Codex `.codex/config.toml`, Kilo `.kilo/kilo.json`, Claude `.mcp.json`, Cursor `.cursor/mcp.json`, or OpenCode root `opencode.json`). `sync-client-mcp -Client` can write the same managed MCP families to another client's config without changing membership or the session client.

Never store passwords in committed files. Write workflow state and `.dev.env` as UTF-8 and preserve Cyrillic paths exactly.

## Project Config Shape

Use this as `.agent-1c/project.json`:

```json
{
  "schemaVersion": 1,
  "masterBranch": "master",
  "baseConfigurationVersion": "PM5",
  "exportPath": "src/cf",
  "extensionsPath": "src/cfe",
  "artifactsPath": "build/result",
  "testsPath": "tests/features",
  "testResultsPath": "build/test-results/vanessa",
  "logsPath": "logs/1c",
  "platformPath": "",
  "infoBaseKind": "file",
  "sourceUsesRepository": true,
  "sourceRepositoryUpdateMode": "workflow",
  "sourceInfoBasePath": "",
  "sourceServerName": "",
  "sourceInfoBaseName": "",
  "sourceInfoBaseUnsafeActionProtectionMode": "manual-confirm",
  "repositoryPath": "",
  "dependencyMode": "workflow",
  "verificationPolicy": "warn",
  "devBranchInfoBaseRoot": ".agent-1c/infobases/dev-branches",
  "branchSeedRoot": ".agent-1c/branch-seed",
  "devBranchWorktreeRoot": "",
  "serverBaseCopyScript": "",
  "aiRules": {
    "tools": []
  }
}
```

Use `.dev.env` for project-local secrets, passwords, web publication values, local tool paths, `DEPENDENCY_MODE`, `VERIFICATION_POLICY`, and optional overrides. A file source infobase may additionally hold the explicitly user-approved, unencrypted `.itl-source-credentials.json` described below so several projects can reuse the same connection. `DESIGNER_MAX_WORKING_SET_MB` overrides the project-level `designerMaxWorkingSetMb` limit for automated Designer processes in the current worktree; the default is 10240 MB and `0` disables the guard. `DESIGNER_OPERATION_TIMEOUT_SECONDS` bounds every automated Designer operation while it waits for command-specific completion evidence (default 3600 seconds). `DESIGNER_COMPLETION_PROBE_TIMEOUT_SECONDS` bounds one internal completion sub-probe or the interval without progress from the dump scanner (default 30 seconds). `DESIGNER_DUMP_ARTIFACT_SCAN_TIMEOUT_SECONDS` bounds one complete recursive dump scan even while the worker is visiting files (default 600 seconds). On a slow filesystem, use the setting named in the timeout and repeat the original command. `DESIGNER_STALL_WARNING_SECONDS` marks an operation `stalled-suspected` after no CPU/log/process progress evidence (default 300 seconds). `DESIGNER_STALL_TIMEOUT_SECONDS` then fails after sustained lack of evidence (default 600 seconds) and stops exact owned Designer PIDs. Neither replaces the independent memory guard or overall hard timeout. `DESIGNER_DUMP_STABILITY_SECONDS` controls how long file or `/Out` evidence must remain unchanged before acceptance (default 5 seconds). `GITHUB_TOKEN` (then `GH_TOKEN`) optionally authenticates GitHub API requests; artifact acquisition still uses the selected exact versions and hashes, without selecting a latest release. Empty password values mean the password is not set.

`branchSeedRoot` stores one ignored latest-only seed per hashed source identity and may point to a shared absolute directory through local `BRANCH_SEED_ROOT`. `SOURCE_EVENT_LOG_BASELINE_ENABLED` controls the auxiliary source error-signature baseline for both source kinds and defaults to `true`. For a file source, the baseline follows only the latest `.lgp` by a persistent byte cursor; cold start and recovery read at most `SOURCE_EVENT_LOG_BOOTSTRAP_TAIL_BYTES` (default `1048576`, `0` starts at EOF), and older segments are never opened. A damaged or incomplete latest tail is a warning: the seed retains a usable cached baseline when available and creation continues without a full-scan fallback. `SOURCE_SERVER_EVENT_LOG_LOOKBACK_DAYS` sets the positive server-source provider lookback and defaults to `7`; `SOURCE_EVENT_LOG_LOOKBACK_DAYS` is retained only as a deprecated compatibility fallback. For a server source, `serverBaseCopyScript` must implement schema v2: `-Operation capabilities` returns JSON with `schemaVersion: 2`, `restore-seed`, and `event-log-baseline`; a bounded provider additionally advertises `event-log-baseline-lookback`, accepts `EventLogLookbackDays`, and echoes matching `lookbackDays` in the schema v2 signature JSON. Server operations covered by the shared database queue also require `recovery-observe`. That read-only operation accepts `ProjectRoot`, the exact `InfoBasePath`, a caller-generated `ObservationId`, and `Sample`; it returns only schema-1 `observationId`, `infoBase`, `databasePresent`, integer `sessionCount`, and `exclusive`, where `exclusive` is true exactly for zero authoritative server sessions. It must not stop sessions. A legacy provider without `event-log-baseline-lookback` skips only the auxiliary baseline with a warning; a provider without `recovery-observe` stops recoverable server work before 1C starts. `-Operation restore-seed` accepts `ProjectRoot`, `DevBranchName`, `SeedArtifactPath`, and `DevBranchInfoBasePath`. Older providers fail closed with `SERVER_SEED_PROVIDER_UPGRADE_REQUIRED` only when required seed restore capabilities are absent.

## Windows Path Budgets

- The absolute initial project root must be at most 35 characters. The bootstrap and `init-project` reject longer paths before mutation and explain that the reserve is required for Windows `MAX_PATH=260` and long 1C configuration/extension source names.
- Only when the requested root is under the current user profile does the error recommend the exact `<user-profile>\W` parent and calculate the project-folder name available there.
- A newly created development worktree path `<parent>\<project-folder>-<safe-branch>` must be at most 50 characters. The error calculates the safe-branch limit only from those fixed path parts; it does not inspect current source files.
- Configuration, extension, and Vanessa install transactions use the ignored project-local `.tx` directory with one-letter operation slots. Successful operations remove their slot and the empty `.tx` root.

## Required Questions

Ask only for values the helper cannot collect or infer:

- One mandatory active client: `codex`, `kilocode`, `claude-code`, `cursor`, or `opencode`.
- Project/source infobase kind and path/server/name.
- The project consists of several parts of a catalog project: add `components` with the ids of its published `composition`, for example `["pm5","plan-editor"]`. Parts they depend on are added automatically; a part with `unavailableReason` is refused.
- An extension or an additional configuration has its own 1C storage: add `componentRepositories`, a list of `{"componentId":"...","repositoryPath":"...","repositoryUser":"...","repositoryPassword":"..."}`. The values are kept in `.dev.env` as `COMPONENT_<ID>_REPOSITORY_*`; an extension is transferred there from its extension branch, an additional configuration through Designer. The storage of the main configuration stays in `repositoryPath`.
- Only a base is needed, without developing its configuration: add `workBase` and use [work without branches](base-work.md).
- For a file source, read `.itl-source-credentials.json` beside `1Cv8.1CD` when the developer accepts reuse (`yes` by default); otherwise collect values and offer to save them there (`yes` by default). The unencrypted JSON contains only `ibUser`, `ibPassword`, `repositoryPath`, `repositoryUser`, and `repositoryPassword`; an empty repository path means storage is disabled. Never use this shared-file behavior for a server infobase.
- Local project: answer yes to local work before registry access, or add `"catalogMode":"local"` to the normal JSON answers. Omit project/profile IDs and omit `baseConfigurationVersion` for an unknown family. This keeps only Vanessa Core and skips automatic remote MCP setup. An explicit PM4/PM5 family in local JSON selects its library. The source IB, access, platform, local Git, safety and runtime prerequisites still apply. Without network, prepare the required package inputs locally.
- Catalog project: choose a published `projectId` to derive product, family and MCP roles. Missing ID alone does not request local mode. Preserve existing bindings. See [association and recovery](advanced-actions.md) and [optional references](mcp.md#product-and-mcp-source-context).
- Whether the source uses 1C configuration repository storage, unless that answer was inferred from an accepted file-infobase parameter file.
- Repository path/user/password only when source storage is enabled.
- 1C platform executable. First inspect standard `C:\Program Files\1cv8` and `C:\Program Files (x86)\1cv8` version folders and offer installed versions.
- Whether branch infobases should be web-published by default. If no, store `WEB_PUBLISH_BY_DEFAULT=false` and `WEB_PUBLISH_AUTO=false`.
- If branch infobases should be web-published, whether to attempt automatic publication during branch creation. Store `WEB_PUBLISH_AUTO=true|false`; if automatic publication is requested, collect existing `webinst`/publication settings but never install a web server.
- Source unsafe-action protection mode: `manual-confirm` asks against the source infobase and stores a local context-bound confirmation, `defer` leaves branch creation to confirm its copy, and `confirmed` trusts an explicit external confirmation. JSON/configured init must provide this value; the wizard page has the user turn the protection off and records `confirmed`, the console wizard uses `manual-confirm`.
- Missing Vanessa Automation, ROCTUP MCP Toolkit, and Vanessa UI MCP CFE artifacts are cached automatically during init/update/refresh; do not ask whether they are needed. Workflow-managed binaries live in the immutable user-local cache keyed by family, version, and SHA256, while `.dev.env` binds the active branch to its exact lock-compatible paths. CFE installation into a branch infobase and the UI MCP server itself remain on demand.

The normal wizard does not ask for dependency mode and always records `fresh`. Keep `locked` available only through an explicit JSON/configured answer or a deliberate post-init configuration change; it requires a complete `.agent-1c/dependency-lock.json`.

Ask one raw value at a time unless the agent surface supports structured fields. Do not ask for `KEY=value` blocks. For optional passwords, first ask whether the password is set.

## INIT_PROJECT

Goal: create baseline project state.

0. If the target project does not have workflow files yet, start with the one-step bootstrap script from the workflow package:

   ```powershell
   powershell -ExecutionPolicy Bypass -File <source>\install-agent-1c-workflow.ps1 -ProjectRoot <project>
   ```

   The bootstrap script copies only managed workflow files (`.agents/skills/1c-workflow*`, `.agents/skills/product-docs`, `.agents/skills/itl-user-guides`, `.agents/skills/itl-roctup-1c-data`, `.agents/skills/itl-vanessa-ui-mcp`, `.agents/skills/itl-remote-runner`, `.agents/skills/itl-remote-agent`, `.agents/skills/itl-performance`, `.agents/skills/itl-document-change`, `.agents/skills/itl-publish-change-to-mantis`, `docs/itl-workflow/`, `templates/`, `AGENT-INSTALL.md`, and `install-agent-1c-workflow.ps1`) and then starts the monitored launcher. It never overwrites the target project's `README.md`. It passes the source checkout origin/ref/full commit into init so `workflowPackage` records the files actually copied; a non-Git source is recorded as `source=path` with an empty commit. Do not expand normal initialization into manual copy steps.

1. In an already installed project, start with the monitored foreground launcher:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1 -- -Action init-project -InitMode wizard
   ```

2. The launcher opens the wizard in an external PowerShell window, which opens the questions as a temporary page in the browser (K in the window continues there instead), writes `.agent-1c/runs/<run>/status.json` and `console.log`, validates the helper path itself, and lets the agent detect completion. Cancelling on the page, or a no answer at the console project-root confirmation, writes terminal `cancelled` before helper-side project mutation. The launcher removes its cancelled run artifacts; the bootstrap installer restores managed paths to their exact pre-copy state and preserves unrelated project files. Cancellation is a final developer decision and must not be retried unless initialization is explicitly requested again. Do not call `agent-1c.ps1 -Action init-project -InitMode wizard` directly by default, do not run a separate `Test-Path` preflight, do not wrap it in background PowerShell, and do not set `timeout: 0`. The launcher shares the action timeout policy with the compact runner; `init-project` defaults to 14400 seconds, and explicit `-MaxWaitSeconds` or bootstrap `-InitMaxWaitSeconds` overrides it within 1–86400 seconds. Use a positive long outer timeout greater than the launcher limit. Use `-KeepWindowOnFailure` only for explicit manual debugging.
3. Use `timeout_ms >= 14700000` by default, or the configured action limit plus 300 seconds. If the outer shell interrupts init, repeat the same bootstrap command: the launcher rejects a live duplicate, marks a dead/invalid run `launcher.orphaned`, and resumes saved settings. Never delete `index.lock`, commit or continue lifecycle steps, or edit `status.json` manually. `init.commit-dump` proves the dump returned successfully, so resume validates and commits it without rerunning 1C when the seed is ready; earlier stages repeat seed creation and its dump.
4. If terminal input is unavailable, do not collect the initialization questionnaire in chat and do not continue the lifecycle manually. Use the monitored wizard command, or JSON mode only when explicitly requested or an answers file already exists.
5. Create `.agent-1c/project.json`, `.agent-1c/tools.json`, `.agent-1c/dependency-lock.json`, and `.dev.env` if missing.
6. Run tool checks, resolve source infobase unsafe-action protection before the first source-base operation, initialize Git, checkout/create `master`, update the source infobase from storage when configured, copy the file infobase into the seed, disconnect that copy from the repository, and dump the seed configuration once to `src/cf`. The baseline commit also installs `-text` for `src/cf/**` and `src/cfe/**`, so Git preserves platform-emitted bytes instead of applying `core.autocrlf`. Source confirmation stays in the current init window without beep/taskbar flashing; interrupted runs repeat only an unproven protection stage.
7. The seed dump must produce `src/cf/Configuration.xml` and `src/cf/ConfigDumpInfo.xml`. A later full branch refresh skips the dump when the source configuration generation ID and ready seed match; after a change it copies the current export into transaction staging and asks 1C to update it from the new seed with `-update`. If the incremental dump fails safely or its base files are missing, the helper performs a full dump from that seed. A legacy ready seed is reused when the source dump fingerprint matches, without redumping the seed.
8. Install/cache dependencies, install `ai_rules_1c` for the entire selected client set, record pins, reconcile MCP and render ITL surfaces for every selected client, generate the Kilo/OpenCode routine agent when applicable, and apply the ITL overlay.
9. Commit rules and workflow files when there are changes.
10. Make the active client reread the initialized `master` project before the next lifecycle action. For Codex, fully restart the application so it loads the generated project `.codex/config.toml` and connects its MCP servers, then open a new `Local` task. For Kilo Code, run one `/reload` in the already-open `master` window. Apply the matching adapter instruction for other clients.

## Tool Actions

- `check-tools`: validate configured platform, Git, existing web publication tooling when automatic publication is enabled/requested, Vanessa Automation, and writable workflow folders.
- `list-platforms`: show discovered 1C platform versions.
- `detect-web-publication`: detect existing web publication tooling and show usable `.dev.env` values.
- `configure-web-publication`: run the interactive web publication policy/settings wizard after init.
- `publish-dev-branch`: publish or record publication for an existing development branch.
- `install-vanessa-automation`: download `vanessa-automation-single.*.zip`, verify its archive and EPF SHA256 values, stream only the EPF and root license/provenance files through `.tx\v`, atomically install them under `.agent-1c/tools/va`, and save `VANESSA_*` paths. Do not expand the archive's deep `features` tree.
- init/update/refresh: download the facade to `%LOCALAPPDATA%\ITL\MCP\ondemand\<version>\<sha256>`, place backend artifacts under `%LOCALAPPDATA%\ITL\artifacts\<family>\<version>\<sha256>`, verify SHA256, cache only versions admitted by the branch-local `assets/ondemand-mcp/compatibility.json`, and save exact ROCTUP/Vanessa artifact paths. It does not start 1C or a backend.

## UPDATE_WORKFLOW

Goal: refresh the installed ITL workflow package without rerunning initialization.

1. Run only from the `master` worktree.
2. Require a clean tracked Git worktree while ignoring local runtime state such as `.dev.env`, `.agent-1c/mcp/`, `.codex/config.toml`, and `.kilo/kilo.json*`.
3. Resolve the package source from `ITL_WORKFLOW_SOURCE_PATH` or an exact-commit checkout of `ITL_WORKFLOW_REPO` (default `https://github.com/xmentosx/1c-agent-workflow.git`) in the ITL artifact cache, never TEMP. For ordinary updates, an explicit nonblank `ITL_WORKFLOW_REF` takes priority; otherwise use `dependencies.workflowPackage.ref` from `.agent-1c/dependency-lock.json`, retaining the bootstrap branch across sessions. Fall back to `master` only when no nonblank ref is saved. Dependency-only hotfixes keep using the exact installed workflow commit.
4. Copy only managed workflow files: `.agents/skills/1c-workflow*`, `.agents/skills/product-docs`, `.agents/skills/itl-user-guides`, `.agents/skills/itl-roctup-1c-data`, `.agents/skills/itl-vanessa-ui-mcp`, `.agents/skills/itl-remote-runner`, `.agents/skills/itl-remote-agent`, `.agents/skills/itl-performance`, `.agents/skills/itl-document-change`, `.agents/skills/itl-publish-change-to-mantis`, Kilo templates, `docs/itl-workflow/`, `templates/`, `install-agent-1c-workflow.ps1`, and `AGENT-INSTALL.md`. Stage each managed path, then replace the live target; accept the copy only when it matches the source byte for byte; on copy failure restore the exact pre-copy tree so retry is not blocked by updater-owned dirt. Never copy or overwrite the target project's root `README.md`. Remove obsolete root workflow docs only when their hashes match a known managed version; preserve divergent files with a warning.
5. Preserve local runtime/project state. Do not overwrite `.dev.env`, `.agent-1c/dev-branches/`, `.agent-1c/mcp/`, `.codex/config.toml`, `.kilo/kilo.json*`, or existing project/tools config.
6. Record provenance and reapply `USER-RULES.md`. Reconcile the selected workflow bundle and explicit worktree hotfixes before consuming dependencies, preserving actual installer provenance and foreign entries. Legacy `fresh`/`locked` values are aliases; a legacy/custom pin requires an explicit decision before replacement through the same helper and its snapshot. Then refresh compatible immutable facade/backend caches and run `update-ai-rules` unless skipped. Do not delete legacy master `.agent-1c/tools` artifacts during this transition: unrefreshed branches may still bind them. After all stages succeed, create one allowlisted local `master` commit named `chore: update ITL workflow to <ref>@<short-sha>`; a no-op creates no commit. Verify tracked state is clean and never push. Reload the active client once after a facade install/upgrade.
7. The same `update-workflow` owner rolls out managed files/settings to eligible registered `itldev/*` worktrees and defers roots with a live lifecycle lock or recorded runtime process. Within that process, artifact-cache proofs, the registry snapshot, the isolated rules preflight and UI tool preparation run once per identical pin; each worktree still gets its settings, one rules install, one client surface and its commit. Use [workflow update recovery](workflow-update-recovery.md) for continuation from master; resume a stopped business command separately. Backend starts thereafter need no reload.

## UPDATE_AI_RULES

Goal: refresh the configured `ai_rules_1c` source while preserving the ITL overlay.

1. Clone or update the selected immutable controlled fork `ai_rules_1c` build under the first writable workflow temp root (`TEMP`/`TMP`, user-profile temp, or project-local `.agent-1c/tmp` fallback).
2. Use the installed workflow baseline or its explicit qualified hotfix. The controlled fork accepts only immutable `itl-*` tags; verify the selected exact commit and never consume fork `main`.
3. Do not select a moving remote HEAD or advance rules independently. A legacy/custom pin requires an explicit decision via [dependency versions](../../../../docs/itl-workflow/dependency-versions.md); then repeat the original helper operation.
4. Require exact agreement between configured and installed client. Run `update` when they agree; an approved migration/switch transactionally removes the old managed client and initializes the new one. Never use multi-client `add`.
5. Preserve configured-source files marked `userModified`; use `-Force` only after explicit developer intent.
6. Reconcile default configured-source MCP entries only in the active client's writable config and only after writing ready vibecoding1c-managed replacements; if selection/state is missing or incomplete, preserve those entries and print `vibecoding1c-mcp-setup` as the recovery action.
7. Reapply the managed ITL block in `USER-RULES.md` from `templates/USER-RULES.append.md`; normally do not append to `AGENTS.md` when it already references `USER-RULES.md`.
8. Record the resolved commit, regenerate the active command/routine-agent surface, and preserve `LLM-RULES.md` byte-for-byte.
