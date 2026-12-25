# 1C Agent Workflow Bootstrap

This public file is the bootstrap contract for agents. A developer can say:

```text
Initialize a 1C agent project using this file: https://raw.githubusercontent.com/xmentosx/1c-agent-workflow/<workflow-ref>/AGENT-INSTALL.md
```

The agent must read this file, run the one-step bootstrap script for the target project, and wait for it to finish. The bootstrap script installs the shared workflow files and starts the monitored PowerShell helper wizard. The wizard collects missing inputs, writes local settings, writes run status/log files, and runs the project initialization lifecycle.

The wizard asks its questions on a temporary page that it opens in the developer's browser; it is reachable only from that computer and only once by its link. The developer answers there. Pressing K in the wizard window, or a page that does not open, moves the same questions to that window.

If the developer cancels on the page or answers no to the console project-root confirmation, the helper and launcher write terminal `cancelled` status and exit. Both happen before helper-side project mutation; the launcher removes its cancelled run artifacts, and the bootstrap installer restores every managed target path to its exact pre-copy state while preserving unrelated project files. This is a final user decision, not a recoverable initialization failure: do not restart bootstrap or the wizard unless the developer explicitly asks to initialize again.

Only when the developer explicitly asks for a project without 1C, pass `-InitMode standalone -ProjectComponentsPath <json>` to the same bootstrap script instead of the wizard. It needs no platform, infobase or questionnaire; the component format is in `.agents/skills/1c-workflow/references/standalone-projects.md`.

Canonical bootstrap source selected by the developer's URL:

- Repository: `https://github.com/xmentosx/1c-agent-workflow.git`
- Branch: the exact `<workflow-ref>` segment in the provided raw URL (`master` for the stable channel or `develop` for the development channel)
- Bootstrap file: `AGENT-INSTALL.md`
- Bootstrap script: `install-agent-1c-workflow.ps1`

Do not replace the URL's branch with the repository default and do not infer or try `main` for this package.

For every initialization, derive `<workflow-ref>` from the exact bootstrap URL supplied by the developer and clone that branch into a newly created unique empty temporary directory. Never probe for an existing temporary clone and reuse it. Do not run bootstrap from a clone retained by an earlier agent session. Immediately before invoking the installer, `git rev-parse HEAD` in that clone must equal `git ls-remote origin refs/heads/<workflow-ref>`. The installer derives the expected ref from the fresh clone and repeats this check for the canonical repository; an explicit `ITL_WORKFLOW_REF` must name the same ref. It stops before copying files when the source has tracked changes, the remote commit cannot be verified, or `HEAD` differs from the selected remote branch. `-NoInit` does not bypass source freshness. Never pass `-SkipWorkflowSourceFreshnessCheck` during normal bootstrap; it exists only for controlled maintainer tests of an unpublished source tree.

## Supported Agents

This package supports Codex, Kilo Code, Claude Code, Cursor, OpenCode, Kimi Code, Qwen Code, Command Code, Cline, Pi, ZCode, and MiMo Code. A project can keep several installed clients in `aiRules.tools`; one client is selected for the current invocation. The initialization wizard preselects the executing agent, falling back to Kilo Code when that context is unknown, and accepts additional clients immediately. Later use `itl-switch-client -Mode attach|detach|switch|status` to manage membership or the session choice; `other` is unsupported.

- Common workflow skill: `.agents/skills/1c-workflow`.
- Fast routine workflow skill: `.agents/skills/1c-workflow-fast`.
- Product documentation skill: `.agents/skills/product-docs`.
- User guides in 1C:DO: `.agents/skills/itl-user-guides` queries the corporate endpoint when the task needs a guide or a specific card.
- Branch data exploration skill: `.agents/skills/itl-roctup-1c-data`.
- Runtime form investigation skill: `.agents/skills/itl-vanessa-ui-mcp`.
- Remote worker skill: `.agents/skills/itl-remote-runner`.
- Remote agent skill: `.agents/skills/itl-remote-agent`.
- Local and remote measurement skill: `.agents/skills/itl-performance`.
- Change documentation skill: `.agents/skills/itl-document-change`.
- Mantis publication skill: `.agents/skills/itl-publish-change-to-mantis`.
- Common project guidance: upstream `AGENTS.md` from `ai_rules_1c` plus detailed ITL overlay notes in `USER-RULES.md`.
- ITL command source templates: `.agents/skills/1c-workflow/kilo-command-templates`; adapters render them for each installed client's native command, skill, or prompt path. Codex receives ignored context-specific `.agents/skills/itl*/SKILL.md` wrappers from the same templates.
- Client discovery paths and capabilities are registered in the helper for twelve clients: Codex, Kilo, Claude Code, Cursor, OpenCode, Kimi, Qwen, Command Code, Cline, Pi, ZCode, and MiMo Code. Kimi/Cline routines are skills, Pi routines are prompts, Qwen uses shared `.qwen/settings.json`, Command Code uses root `.mcp.json`, and Pi pins its MCP extension project-locally. ZCode and MiMo Code use project-local client config while preserving user-owned settings.
- Local MCP/client runtime state is ignored. Init writes the selected client set; update/refresh reconcile the installed set. `itl-switch-client -Mode attach|detach` changes membership through the ITL owner, while `sync-client-mcp -Client` writes managed vibecoding1c, on-demand, and UI MCP families to another client's config without attaching its rules or changing the current session client. Kilo uses `.kilo/kilo.json`; a neighboring `.kilo/kilo.jsonc` collision blocks writes. Tracked Cursor/OpenCode config requires explicit migration.
- Codex usage: type `$itl` to see the current lifecycle panel, then invoke one of the visible `$itl*` skills. Use `$1c-workflow` only for initialization, unusual recovery, or detailed workflow work; matching natural language remains supported.

Do not rely on Codex-only custom prompts for this workflow. They are local to one user and are not the team distribution mechanism.

## Supported Windows environments

Normal installed-workflow operation is supported for a standard, non-elevated
user in local desktop sessions and terminal-server sessions on:

- Windows 10;
- Windows 11;
- Windows Server 2019 and later Windows Server releases.

Windows PowerShell 5.1 is the compatibility baseline for workflow entrypoints.
Pinned helper runtimes are installed into user-local caches and do not require
administrator rights, machine `PATH` or registry changes, or writes below the
1C platform installation directory. The workflow must not request elevation
silently. User-local state, credentials, temporary files, and owned process
cleanup remain scoped to the current user/session unless an operation explicitly
uses a documented shared coordinator.

Administrative host provisioning is optional and separately invoked. Enabling
the Windows OpenSSH service, changing firewall rules, installing a service, or
provisioning a shared machine directory/ACL may require an administrator; these
actions are never a prerequisite for unrelated local lifecycle, MCP,
verification, or export operations. If an optional capability is unavailable,
the workflow reports that capability and its prerequisite as unavailable rather
than elevating, mutating the host implicitly, or claiming a weaker fallback has
the same isolation.

Exact coordination between simultaneous terminal-server users requires a
shared writable root configured by the host owner, including
`ITL_PORT_REGISTRY_HOME` and the database-access coordinator where applicable.
`ITL_PORT_REGISTRY_SCOPE=user` is an explicit best-effort fallback for separate
user-local registries; it does not prove cross-user port isolation. A missing or
unwritable shared root must fail with actionable setup guidance, not silently
degrade.

## Agent Input Collection

Prefer the root bootstrap script for initialization. It copies only managed workflow files into the target project and then starts the monitored PowerShell helper wizard. The wizard collects local setup values, writes `.dev.env`, ensures `.agent-1c/project.json` exists, generates the local Kilo command surface, and then runs the lifecycle. Use `-InitMode configured` only when `.agent-1c/project.json` and `.dev.env` are already prepared.

Default bootstrap command from the cloned workflow package:

```powershell
powershell -ExecutionPolicy Bypass -File <source>\install-agent-1c-workflow.ps1 -ProjectRoot <project>
```

Omit `-AgentModel` for automatic selection by the known running model. To pin a profile explicitly, use `opus5|sonnet5|fable5|gpt56|gpt6`. Use `off` to disable profiles. JSON init accepts the same optional `agentModel` field. The wizard never prompts for a model or infers one from the client. Later changes belong to `/rulesmodel`, with `reset` restoring automatic selection.

Create `<source>` with a fresh clone, for example:

```powershell
git clone --branch <workflow-ref> --single-branch https://github.com/xmentosx/1c-agent-workflow.git <new-empty-temp-path>
```

The bootstrap command copies `.agents/skills/1c-workflow*`, `.agents/skills/product-docs`, `.agents/skills/itl-user-guides`, `.agents/skills/itl-roctup-1c-data`, `.agents/skills/itl-vanessa-ui-mcp`, `.agents/skills/itl-remote-runner`, `.agents/skills/itl-remote-agent`, `.agents/skills/itl-performance`, `.agents/skills/itl-document-change`, `.agents/skills/itl-publish-change-to-mantis`, `templates/`, the root docs/guides, and `install-agent-1c-workflow.ps1`. It does not copy `.dev.env`, `.agent-1c/dev-branches/`, `.agent-1c/mcp/`, `.codex/config.toml`, `.kilo/kilo.json*`, or generated `.kilo/commands/`.

The bootstrap script then runs this monitored initialization command from the target project:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1 -- -Action init-project -InitMode wizard
```

The monitored launcher opens the wizard in an external PowerShell window and writes `.agent-1c/runs/<run>/status.json` plus `console.log`, so the agent can detect completion without waiting for the developer to close the window manually.

Agents must run this command in the foreground and wait for it to exit. Do not wrap it in a background PowerShell process, do not keep the launched PowerShell session open after the script exits, and do not call `agent-1c.ps1 -Action init-project -InitMode wizard` directly as the default agent path.

After successful initialization with a non-empty `userReport`, the final response must be exactly that report rendered as Markdown, with no introduction or conclusion. Do not translate it, convert it to a table, rename or merge fields, reorder or omit lines, summarize it, or replace it with `requiredAction` or a generic success sentence. The helper already includes every safe setting, MCP/Browser line, instruction, and next action in Russian. Do not wrap the report in a code fence, and do not read or reproduce the full `console.log` on success. For every compact-runner action, `userReportOmitted=true` means the complete report exceeded the transport budget: read only the full absolute `userReportPath`, using the file contents for `userReportSource=file` or only its `userReport` JSON property for `userReportSource=status-json`, and preserve the semantic status returned by the helper. For Codex, the report requires a full application restart so the generated project `.codex/config.toml` and MCP servers are loaded, followed by a new `Local` task. If Kilo Code was already open before initialization, the report tells the developer to run `/reload` once in that existing `master` window.

Do not run a separate `Test-Path` preflight before this launcher. The launcher validates the helper path itself and reports a clear error if it is missing. Raw PowerShell probes can emit serialized `CLIXML` progress records such as module preparation messages; those records are not the result of the check. The launcher uses the shared action timeout policy: `init-project` defaults to four hours (14400 seconds); an explicit `-MaxWaitSeconds` or bootstrap `-InitMaxWaitSeconds` overrides it within 1–86400 seconds. If the agent shell tool accepts a timeout, use a positive long timeout greater than the effective launcher limit, at least `14700000` ms by default; never use `timeout: 0` or an infinite timeout sentinel. A client whose foreground timeout is capped lower (Claude Code: 600000 ms) runs the same command with its `run_in_background: true` mode and waits for the completion notification; that is not a background PowerShell job.

If the outer shell interrupts bootstrap, the run is incomplete even when the dump files exist. Repeat the same root bootstrap command with `timeout_ms >= 14700000` for the default budget, or the configured budget plus 300 seconds; the launcher marks a dead or invalid prior init as `launcher.orphaned` and resumes from the first unproven stage. Never delete `index.lock`, commit files, run later lifecycle steps, or edit `status.json` by hand. A live recorded helper blocks a second init.

Use `run-agent-1c-window.ps1 -KeepWindowOnFailure -- -Action init-project -InitMode wizard` only for manual debugging when the developer explicitly wants the external window to stay open after a failure. Use `-MaxWaitSeconds <seconds>` on that launcher, or `-InitMaxWaitSeconds <seconds>` on `install-agent-1c-workflow.ps1`, when a project needs a different monitored init limit.

For non-interactive automation, write a JSON answers file and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action init-project -InitMode json -InitAnswersPath <answers.json>
```

For explicit local initialization, supply `catalogMode: "local"` without a project ID or profile. Omit the family for arbitrary configurations. See [local setup](.agents/skills/1c-workflow/references/init-setup.md). For catalog initialization the answers JSON also supplies `catalogMode: "catalog"` and an explicitly selected `projectId`; `catalogProfileId` is optional. Obtain IDs with `vibecoding1c-mcp-status -CatalogAction list`, without guessing from folders or endpoints. A legacy family value alone does not select local mode or authorize association. The answers JSON must include `sourceInfoBaseUnsafeActionProtectionMode` as `manual-confirm`, `defer`, or `confirmed`. Configured init reads the same setting from `SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE` first and then `project.json`. The normal wizard uses `manual-confirm`, opens the source Configurator only after a negative answer, and stores a local context-bound confirmation without passwords. `defer` leaves the copied-branch fallback active; `confirmed` is an explicit external assertion.

If the wizard fails because terminal input is unavailable, do not collect the initialization questionnaire in chat and do not continue the lifecycle manually. Run the monitored wizard command above, or use JSON mode only when the developer explicitly requested non-interactive initialization or an answers file already exists.

The agent should ask setup questions itself only when preparing a JSON answers file. Manual collection is not a fallback for unavailable interactive terminal input.

Ask interactively in a human-friendly format:

- Ask unrelated setup values one value at a time.
- Ask source infobase values after the source infobase kind is known; ask configuration repository values only when the source infobase is connected to storage.
- If the agent surface supports several structured fields/questions in one prompt, use one grouped form with separate short questions.
- If structured grouped prompts are not available, ask the same values sequentially, one question at a time.
- Never ask the developer to enter 6 or 7 lines into one free-form text answer; Enter may submit the first line in an agent client.
- The developer's answer must contain raw values only, for example `C:\Program Files\1cv8\8.3.xx.xxxx\bin\1cv8.exe`.
- Do not ask the developer to answer in `KEY=value` format.
- Do not require variable names in grouped answers.
- Do not show one large question that lists all missing project variables; grouping is allowed only for the source infobase and configuration repository values.
- Do not require the developer to type environment variable names such as `PLATFORM_PATH` or `SOURCE_INFOBASE_PATH`.
- Variable names may be mentioned only as internal storage hints after the human-readable label.
- In password lines of the grouped questionnaire, exact values `нет` and `-` mean an empty password. Compare these markers case-insensitively after trimming whitespace. Do not store the marker text as a password.
- When launching 1C, omit the infobase `/P` option when the infobase password is empty. For repository login, pass `/ConfigurationRepositoryP` only when `SOURCE_USES_REPOSITORY=true`; when the repository password is empty, pass it as a quoted empty native argument (`""`) so 1C does not open an interactive repository login dialog and the next option is not shifted into the password position.

Required for initial project setup:

- Current working directory is the project root. Do not ask the developer to confirm initialization in chat before starting the monitored wizard; the wizard owns interactive setup questions and visible confirmations. Print the absolute path only as execution context when useful.
- The absolute initial project-root path must be at most 35 characters. The bootstrap and helper stop before initialization when it is longer and explain that this reserves space below Windows `MAX_PATH=260` for long 1C configuration and extension source names. Only when the requested project is under the current user's profile, recommend the exact `<user-profile>\W` parent and report the project-folder name length available there; for example, under `C:\Users\e.ermakov\W` the project folder may use up to 14 characters.
- Current agent target. Detect the client that is executing the bootstrap, offer it first, and mark it selected `[x]` and recommended; an empty interactive answer installs only that client. Numbers or names separated by commas or whitespace add other clients to the preselected one, with duplicates removed. Detect Codex, Kilo Code, Claude Code, Cursor, and OpenCode at minimum, and use the same process identity contract for the other supported clients when their runtime exposes it. Fall back to `kilocode` only when the execution context is not recognizable. The developer can add `codex`, `kilocode`, `claude-code`, `cursor`, `opencode`, `kimi`, `qwen`, `command-code`, `cline`, `pi`, `zcode`, or `mimocode`. JSON init accepts `agentTargets` as a non-empty array and optional `agentTarget` for the session (otherwise the first array entry); legacy scalar `agentTarget` still selects one client. Configured init reads the existing `aiRules.tools` set; `-AgentTarget` retains its explicit single-client initialization behavior.
- Use the optional head-agent profile above. Leave it empty unless the user selects a profile or disables adaptation.
- Directory for development branch infobase copies: do not ask during normal initialization. Use `.agent-1c/infobases/dev-branches` inside the active branch worktree and ensure `.agent-1c/infobases/` is ignored by Git. Ask only if the developer explicitly wants a custom location.
- Directory for development branch Git worktrees: do not ask during normal initialization. By default, create each worktree next to the main project as `<project-folder>-<safe-branch>`, without an intermediate worktrees directory. `DEV_BRANCH_WORKTREE_ROOT` or `devBranchWorktreeRoot` overrides only the parent directory; the worktree leaf remains `<project-folder>-<safe-branch>`. A newly created worktree's absolute path must be at most 50 characters. If `<parent>\<project-folder>-<safe-branch>` exceeds that fixed limit, stop before creation and report the maximum safe-branch length calculated from the current parent and project-folder names; do not derive this limit from the current source tree.
- Development branch infobase copies must be registered automatically in the user's 1C launcher list `%APPDATA%\1C\1CEStart\ibases.v8i` under `/ITL/<project-root-name>`, with the launcher entry name equal to `<project-root-name>-<safe-branch>`. Write that file as UTF-8 with BOM and create a timestamped backup before changing it.
- 1C platform version/path. Before asking for a manual path, scan installed versions under existing standard folders such as `C:\Program Files\1cv8` and `C:\Program Files (x86)\1cv8`. Either folder may be absent; treat missing folders as normal and skip them without error. If versions are found, ask the developer to choose one of them and store the selected `...\bin\1cv8.exe` path. Do not offer the common root `C:\Program Files\1cv8` as a platform version. Ask for a custom full path only when no installed version is found or the developer chooses manual input.
- Catalog project. Before registry access the wizard offers local development without association. For catalog setup choose a published project before unattended work. Derive the product and PM4/PM5 family from the selected record, asking only for missing metadata; do not repeat configured code/graph/productDocs questions or require a version profile. The helper stores the common association and derived `baseConfigurationVersion`, preserving private overrides. Legacy settings retain PM4/PM5 defaults and `BASE_CONFIGURATION_VERSION` overrides. Missing optional links remain deferred. Catalog association does not enable memory. Details: [catalog setup and recovery](.agents/skills/1c-workflow/references/advanced-actions.md).
- Web-client testing. Ask whether new development branch infobases should be web-published by default. Store `WEB_PUBLISH_BY_DEFAULT=true|false` in local `.dev.env`, not in committed `project.json`. If the answer is yes, ask whether to attempt automatic publication during branch creation and store `WEB_PUBLISH_AUTO=true|false`. Automatic publication uses an already prepared `webinst`-compatible web contour; the helper may detect or ask for `WEBINST_PATH`, `APACHE_KIND`, `WEB_PUBLICATION_ROOT`, `WEB_PUBLICATION_URL_BASE`, and optional `APACHE_HTTPD_CONF_PATH`, but it must never install Apache or any web server.
- When `WEB_PUBLISH_BY_DEFAULT=false`, an empty `INFOBASE_PUBLISH_URL` is expected and must not be reported as required setup before a development branch.
- Dependency versions. Do not ask during the normal initialization wizard; use the installed workflow bundle. Legacy fresh/locked values migrate to workflow; a custom old pin requires an explicit decision before replacement. Qualified hotfixes are scoped to a worktree and retire when an update incorporates their complete build; versions, hashes and matching MCP catalogs come from one selection. Configured ai_rules_1c uses the selected immutable controlled fork build; upstream main does not change the bundle. See [dependency versions and continuation](docs/itl-workflow/dependency-versions.md). The on-demand facade v1 supports Windows x64 only and init fails before client-config mutation on another platform.
- UI tools. Init/update best-effort prepare the exact lock versions of `agent-browser` and Windows-MCP. Failure of Node/npm, uv or network is a warning, not an init failure. Both are direct `stdio` entries owned by `ui-tools`; do not route them through the on-demand facade or port registry, do not create a desktop lock, and do not change Kilo Browser Automation automatically.
- Vanessa Automation verification. It is required for executable development branch tests and provides the EPF used by branch-local Vanessa UI MCP. If `VANESSA_AUTOMATION_EPF` is missing or invalid, the helper installs it automatically inside the same init run; do not ask whether it is needed. Store workflow-managed downloads in the immutable `%LOCALAPPDATA%\ITL\artifacts\<family>\<version>\<sha256>` cache and bind the exact path in `.dev.env`; `ITL_ARTIFACT_CACHE_ROOT` is a maintainer/test override. Standard `/itl-check` uses `StartFeaturePlayer` through `TESTMANAGER -> TESTCLIENT` with branch-local `VANESSA_TEST_PORT` as the TestClient launch/connect port in VAParams, not MCP. That packet launch silently enables native VanessaExt in the TestManager session (`QuietInstallVanessaExt`, `useaddin`); this is distinct from installing `VAExtension` into the TestClient infobase. `verify-dev-branch helper alias` remains a compatibility alias. It also checks the local branch infobase event log against `.agent-1c/event-log-baselines/<branch>.json`; fresh non-baseline `Error` records fail verification. Foreign branch Vanessa processes are warnings by default; set `VANESSA_TEST_FOREIGN_WAIT_MODE=wait` only for conservative serialized local runs.
- ROCTUP MCP Toolkit. Init/update/refresh caches the branch-lock-compatible EPF and `itl-ondemand-mcp` executable, then registers `itl-roctup-data` with compact `resolve_tool`/`call_tool` for the active client. Resolution is local; the first inner call starts a client-owned branch backend but does not defer the normal dependency download. Idle/client exit stops it and releases its registry port.
- vibecoding1c MCP. Do not ask developers to choose ports, models, or keys during initialization. For remote setup only, immediately after the project questionnaire and source-infobase safety confirmation, refresh the endpoint registry and complete every required provider, `configId`, and `hostId` choice before downloads, 1C work, or Git baseline work begin. After the helper reports that all initialization questions are complete, the remaining lifecycle is unattended: late MCP setup must apply the saved selection with prompting disabled and stop with an actionable error instead of waiting for input. Use `vibecoding1c-mcp-select` or `vibecoding1c-mcp-setup -Force` for an explicit later reselect. Remote LAN vibecoding1c MCP is the default and is discovered from `VIBECODING1C_MCP_REGISTRY_REPO` (default `http://gitlabserv01.itland.local/root/MCP-vibecoding1c-registry.git`); config-specific remote vibecoding1c MCP always requires an explicit per-server `configId` selection, even when the registry has one configuration. The `code` and `graph` selections do not inherit `configId` or `hostId` from each other. Developers can override each server to local. Local vibecoding1c MCP still clones or fast-forwards the private GitLab distribution from `VIBECODING1C_MCP_DISTRIBUTION_REPO` (default `http://gitlabserv01.itland.local/root/MCP-vibecoding1c.git`) into `%LOCALAPPDATA%\ITL\MCP\vibecoding1c\distribution`, rotates license keys into `%LOCALAPPDATA%\ITL\MCP\vibecoding1c`, allocates ports from the local registry, writes only managed entries for the selected session client without dropping other installed clients, reconciles default upstream `ai_rules_1c` MCP entries only when ready vibecoding1c replacements are available, and keeps project/branch vibecoding1c MCP out of neighboring worktrees. New development worktrees inherit a complete `master` selection and rematerialize ready `remote` and `local + project` endpoints in the worktree context without copying raw state. Use `VIBECODING1C_MCP_REGISTRY_PATH` and `VIBECODING1C_MCP_DISTRIBUTION_PATH` only as explicit manual checkout overrides.
- Vanessa UI MCP. Init/update/refresh caches the compatible `client_mcp.cfe` and `VAExtension*.cfe` by version and SHA256 and registers `itl-vanessa-ui` with compact `resolve_tool`/`call_tool`. Its first inner call restores the packaged qualified empty TestManager infobase template, installs `client_mcp` there and `VAExtension` into the development/TestClient infobase, then uses a loopback-only Designer Agent session to set safe mode to `no` for exactly those extensions and verify both properties before recording installation state. The template's dedicated `itl_vanessa_service` user has unsafe-action protection disabled; the workflow neither edits the user's `conf.cfg` nor changes unsafe-action protection in the development infobase. The client-owned backend starts only after that proof. This remains distinct from `/itl-check`.
- External MCP. Treat future or user-provided MCP servers as a separate family. Preserve user-owned keys in every active-client config and remove only entries recorded in ITL managed state.
- Source infobase kind: `file` or `server`; ask this before the grouped questionnaire.
- For a file infobase, ask its directory first. If `.itl-source-credentials.json` exists there and has the exact supported five-field shape, ask whether to reuse it (`yes` by default). Reuse skips the repository-enabled, infobase-user/password, and repository path/user/password questions. If values are entered manually, ask whether to save them to that file (`yes` by default). The JSON contains exactly `ibUser`, `ibPassword`, `repositoryPath`, `repositoryUser`, and `repositoryPassword`; an empty repository path means storage is disabled. It is intentionally unencrypted and readable by anyone with access to the infobase directory, and this convenience applies only to file infobases.
- If no saved file-infobase parameters are reused, ask whether the source infobase is connected to a 1C configuration repository. Store `SOURCE_USES_REPOSITORY=true|false`.
- For `file` with storage and no reused parameter file, ask the source infobase and repository questionnaire as 6 separate questions:
  1. Source infobase directory.
  2. Infobase user.
  3. Infobase password, or `нет`/`-` if empty.
  4. Configuration repository path/address.
  5. Configuration repository user.
  6. Configuration repository password, or `нет`/`-` if empty.
- For `file` without storage and no reused parameter file, ask 3 separate questions: source infobase directory, infobase user, infobase password or `нет`/`-`.
- For `server` with storage, ask the source infobase and repository questionnaire as 7 separate questions:
  1. 1C server name.
  2. Source infobase name.
  3. Infobase user.
  4. Infobase password, or `нет`/`-` if empty.
  5. Configuration repository path/address.
  6. Configuration repository user.
  7. Configuration repository password, or `нет`/`-` if empty.
- For `server` without storage, ask 4 separate questions: 1C server name, source infobase name, infobase user, infobase password or `нет`/`-`.
- For a server infobase, build the connection string as `Srvr="<server>";Ref="<base>";`.
- Validate the number of collected questionnaire values before running 1C. If only one value is received from an attempted multi-line answer or the count is otherwise wrong, repeat the collection as a grouped prompt or as sequential single-value questions. After parsing, summarize the values without passwords and ask for confirmation.

Required for development branch setup:

- Development branch name.
- Git branch if not `itldev/<safe-dev-branch-name>`.
- Development branch worktree path if not derived from `DEV_BRANCH_WORKTREE_ROOT`.
- Development branch infobase path if not derived from `DEV_BRANCH_INFOBASE_ROOT`.
- Whether to web-publish only when the project was not configured during initialization or the developer wants a one-off override.
- If publication is requested and automatic publication settings are missing, let the helper ask inside `configure-web-publication` or `publish-dev-branch`; otherwise do not collect publication details in agent chat.

Secrets must go to `.dev.env` or process environment variables. Never commit secrets.

Encoding rules:

- Create and update `.dev.env`, `.agent-1c/*.json`, and `.agent-1c/dev-branches/*.json` as UTF-8.
- Preserve developer input exactly, including Cyrillic usernames and paths such as `D:\Git\PM5 КОРП 4`.
- Do not recode values through OEM/ANSI console encodings before writing them to files.
- Treat `.agent-1c/dev-branches/*.json` as local runtime state. It is ignored by Git because it contains local paths, worktree paths, launcher metadata, verification status, and result paths.

## Install Files Into Target Project

1. Determine the source directory containing this bootstrap package.
   - If this file was read from a cloned repository, use that repository root.
   - If this file was read from a raw GitHub URL and the repository root is unknown, derive the repository and `<workflow-ref>` from that exact URL, clone with `--branch <workflow-ref> --single-branch` to a temporary directory, and use that clone.
   - If the branch is not present in the URL, ask one short clarifying question instead of guessing the repository default or `main`.

2. Run the one-step bootstrap script and wait for it to finish:

```powershell
powershell -ExecutionPolicy Bypass -File <source>\install-agent-1c-workflow.ps1 -ProjectRoot <project>
```

For package-copy verification or other non-init automation, add `-NoInit`. Do not expand the normal bootstrap into manual copy commands.

## Manual Recovery Copy Steps

Use these steps only when `install-agent-1c-workflow.ps1` is unavailable or failed before copying the managed files.

1. Copy the common skills into the target project:

```text
<project>/.agents/skills/1c-workflow/
<project>/.agents/skills/1c-workflow-fast/
<project>/.agents/skills/product-docs/
<project>/.agents/skills/itl-roctup-1c-data/
<project>/.agents/skills/itl-vanessa-ui-mcp/
<project>/.agents/skills/itl-remote-runner/
<project>/.agents/skills/itl-remote-agent/
<project>/.agents/skills/itl-performance/
```

2. Materialize the active client's native command/skill surface through the ITL adapter. For example, Kilo uses:

```text
<project>/.kilo/commands/
```

3. Copy the whole bootstrap templates directory into the target project before running the initialization helper:

```text
<project>/templates/
```

4. Create `.agent-1c/project.json` from `templates/project.json` when missing. Use the default `devBranchInfoBaseRoot` unless the developer explicitly requested a custom location.

5. Create `.agent-1c/dependency-lock.json` from `templates/dependency-lock.json` when missing. The template deliberately has no installed workflow commit. Root bootstrap passes its source checkout origin/ref/full commit into init, which records the files actually copied; a non-Git source records `source=path` with an empty commit. Keep the resulting lock committed when the team wants reproducible bootstrap pins; fresh mode updates it with resolved dependency revisions, URLs, and hashes.

6. Create `.agent-1c/tools.json` from `templates/tools.json` when missing. Keep it committed so the team can adjust required software checks and install suggestions.

7. Create `.dev.env` from `templates/dev.env.example` when missing. Fill local paths, secrets, and web publication preference; normal wizard initialization writes `DEPENDENCY_MODE=fresh`. Write it as UTF-8 and ensure `.dev.env` is ignored by Git.

8. Append `templates/gitignore.append` lines to `.gitignore` if absent.

9. Append `templates/AGENTS.append.md` to `AGENTS.md` only as a fallback when `AGENTS.md` does not already reference `USER-RULES.md`. Current `ai_rules_1c` creates and manages the normal root `AGENTS.md`; do not modify it just to add ITL notes.

10. Apply the managed ITL block from `templates/USER-RULES.append.md` to `USER-RULES.md`. New helpers wrap this block with markers so future `update-workflow` runs can replace it safely.

11. Copy the namespaced developer-facing documentation into the target project. Do not copy or overwrite the target project's root `README.md`:

```text
<project>/docs/itl-workflow/PROJECT-WORKFLOW.ru.md
<project>/docs/itl-workflow/FEATURE-DEVELOPMENT.ru.md
<project>/docs/itl-workflow/MODES-AND-SETTINGS.ru.md
<project>/docs/itl-workflow/DEV-ENV-REFERENCE.ru.md
<project>/docs/itl-workflow/CHATGPT.ru.md
```

12. Do not add detailed workflow text to `AGENTS.md`. Keep ITL-specific rules in `USER-RULES.md` so upstream-managed `AGENTS.md` can continue to update cleanly.

## Diagnostic Tool Checks

The normal bootstrap path is the monitored `init-project` run. It owns required tool preparation and should not be expanded into `check-tools`, separate install actions, and a second init run. Use this section only for diagnostics or manual recovery.

To inspect the local machine readiness:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action check-tools
```

The helper must only offer install/setup commands from this diagnostic action. It must not install software without explicit developer confirmation.

Default checks come from `.agent-1c/tools.json`:

- Git: `git --version`, offer `winget install --id Git.Git -e`.
- 1C platform: check `PLATFORM_PATH` or `platformPath`; when missing/invalid, search installed versions in existing standard `1cv8` folders and offer the discovered `...\bin\1cv8.exe` paths before asking for manual input. Missing `Program Files`/`Program Files (x86)` `1cv8` folders are not errors.
- Vanessa Automation: check `VANESSA_AUTOMATION_EPF` or the immutable artifact cache; if missing, diagnostic output can mention `install-vanessa-automation`, while normal init/update/refresh installs it automatically.
- YAxUnit: the workflow-pinned CFE is installed automatically under `.agent-1c/tools/yaxunit` during normal initialization and `update-workflow`; `/itl-check` loads it into the copied development infobase only when unit-test sources exist.
- Web publication: check `webinst`/publication settings only when automatic web publication is enabled/requested. Prefer `WEB_PUBLISH_BY_DEFAULT` and `WEB_PUBLISH_AUTO` from local `.dev.env`; fall back to `project.web.publishByDefault`/`project.web.publishAuto` only for compatibility. If `WEBINST_PATH` is empty, use `webinst.exe` found next to the selected `1cv8.exe`. Detect an existing Apache/httpd contour from `APACHE_HTTPD_CONF_PATH`, Windows services, `httpd.exe` in `PATH`, or standard folders such as `C:\Apache24`; ITL workflow does not install or configure the web server.

When the workflow helper is available, the agent may list installed 1C versions with:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action list-platforms
```

When automatic web publication is enabled, inspect existing publication settings with:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action detect-web-publication
```

To change publication policy or collect settings after init, run:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action configure-web-publication
```

To finish, skip, or retry publication for an existing development branch, run `publish-dev-branch` from that branch worktree. The helper owns the manual prompt and records the URL/status in branch state.

For diagnostic/manual recovery, if Vanessa Automation is missing and the developer explicitly asks for the standalone install action, run:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action install-vanessa-automation
```

`install-vanessa-automation` downloads only the immutable workflow-pinned Vanessa archive, verifies both archive and EPF SHA-256, streams only the EPF and root license/provenance files into the short project-local `.tx\v` transaction slot, and atomically installs them under `.agent-1c/tools/va`. It does not expand or copy the archive's deep `features` tree. It creates `tests/features` and `build/test-results/vanessa` and saves compatibility version plus downstream revision to `.dev.env`. The lock contains the final immutable URL and hashes but no mutable publication-status field: maintainer qualification uses `ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE` for those exact bytes, publication uploads those bytes, and no post-qualification source commit is required. The helper also uses `VANESSA_TEST_PORT_RANGE=48051..48150` by default for final verify and stores the assigned TestClient port in branch state.

ROCTUP is exposed through the pre-registered `itl-roctup-data` stdio server and does not require web publication or manual helper actions.

Vanessa UI is exposed through `itl-vanessa-ui`. Its backend and CFE preparation are private first-call behavior; the final verify gate remains packet `StartFeaturePlayer` in `TESTMANAGER -> TESTCLIENT` mode.

`vibecoding1c-mcp-setup` refreshes the endpoint registry, applies `.agent-1c/mcp/vibecoding1c-selection.json`, connects selected endpoints, and writes only managed entries for the selected session client while preserving user keys and other installed clients. It never writes user-global Codex config. Use the select/status/update actions for their existing narrow purposes.

Dedicated vibecoding1c MCP hosts are prepared without the agent through `vibecoding1c-mcp-host/install-vibecoding1c-mcp-host.ps1`. The host can read configuration XML files from a Git `sourceRepo` or a local `sourcePath` and can publish shared BookStack and Mantis MCP endpoints. Local `sourcePath` folders can be refreshed manually with `-Action dump-config`, which updates the source infobase from 1C configuration repository storage and then runs incremental `/DumpConfigToFiles` when `ConfigDumpInfo.xml` exists. The managed `nightly-index-*` actions perform that fresh dump, regenerate `Report.txt`, skip unchanged inputs, run incremental Code and Graph indexing, and publish freshness only after both indexes succeed. The host publishes only `registry.json` endpoint/freshness metadata to GitLab; secrets, local paths, infobase credentials, `ONEC_AI_TOKEN`, BookStack tokens, and `MANTIS_API_TOKEN` stay in ignored `vibecoding1c-mcp-host/host.config.json`, the host-local distribution `config.env`, or local environment.

The current workflow refreshes the ITL workflow package, workflow-pinned Vanessa Automation, and ROCTUP MCP Toolkit in fresh mode. The configured immutable `aiRules.ref` remains pinned and is verified against its dependency-lock commit. Vanessa keeps its canonical immutable URL contract, compatibility version, downstream revision, provenance, archive SHA-256, and EPF SHA-256; runtime discovery never rewrites that entry. The helper records resolved workflow and `ai_rules_1c` commits plus other admitted dependency assets in `.agent-1c/dependency-lock.json`. `DEPENDENCY_MODE=locked` remains available as an explicit advanced setting; the normal wizard does not offer it. In locked mode the helper uses only pinned values and stops when a required pin or hash is missing or mismatched.

## Update Existing ITL Workflow

On the official repository's `master` and `develop` channels, normal ITL commands check for a newer published workflow at most once per 24 hours. The project's worktrees share a limit of three offers per version, at least 24 hours apart. `/itl-status` shows the available version after the offers end. The user decides when to run `/itl-update-workflow`. Installed projects receive the check with their first upgrade to a package that includes it.

For projects that already have this workflow installed, do not rerun `init-project`. From the published r33 helper the ordinary `/itl-update-workflow` completes the migration: the old helper copies the package without a snapshot, and the copied helper verifies that copy byte for byte against the old helper's clean source checkout, adopts it and continues the normal transaction, including development worktrees. Untracked files inside the managed package directories are removed by the old helper before that check. If the check refuses, it stops with `WORKFLOW_UPDATE_POST_COPY_RECEIPT_MISSING` and the reviewed source-side recovery in the installed workflow-update-recovery reference. The source-side launcher instead delegates to a clean, qualified source checkout's `update-workflow` owner before any project files are replaced, so the new pre-copy snapshot also covers those files:

```powershell
powershell -ExecutionPolicy Bypass -File <source>\scripts\update-installed-workflow.ps1 -ProjectRoot <project> -SourceRoot <source>
```

Once this generation is installed, the normal maintenance command is:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action update-workflow
```

Ask the active agent to update the ITL workflow or run the helper action directly. The command runs only from the `master` worktree. Before copying any managed file it requires the target source lock to contain an exact `aiRules1c` ref/commit with `compatibilityStatus=passed`; `pending`, missing, or malformed compatibility therefore leaves the project unchanged and reports that the workflow release must be completed. The explicit `-SkipAiRules` recovery mode bypasses only this dependency preflight. After it passes, the command updates managed files (`.agents/skills/1c-workflow*`, `.agents/skills/product-docs`, `.agents/skills/itl-user-guides`, `.agents/skills/itl-roctup-1c-data`, `.agents/skills/itl-vanessa-ui-mcp`, `.agents/skills/itl-remote-runner`, `.agents/skills/itl-remote-agent`, `.agents/skills/itl-performance`, command templates, `templates/`, and workflow docs), reconciles the native ITL surface for the active client, preserves local runtime/project state, records `workflowPackage` in `.agent-1c/dependency-lock.json`, populates immutable Vanessa Automation, ROCTUP, Vanessa UI MCP, and facade caches for the new pins, and runs pinned `update-ai-rules` unless `-SkipAiRules` is passed.

For the first upgrade that adds the `itl-user-guides` directory to an installed project, use the [source-side updater](docs/itl-workflow/dependency-versions.md#первое-обновление) from the exact candidate. It includes the new directory in the same copy and rollback contract.

Optional source overrides:

```powershell
$env:ITL_WORKFLOW_SOURCE_PATH = "D:\Git\1c-agent-workflow"
$env:ITL_WORKFLOW_REPO = "https://github.com/xmentosx/1c-agent-workflow.git"
$env:ITL_WORKFLOW_REF = "<workflow-ref>"
```

After a successful update, the helper creates an allowlisted local commit in master and updates each available registered itldev/* worktree from the same exact workflow candidate. Each branch gets its own workflow-only commit, rules, client surfaces, dependency lock, environment and MCP contributions. The update preserves unrelated business files, staged index entries and stopped lifecycle checkpoints. It does not merge configuration source from master, load an infobase or run tests.
The existing per-root execution-guard cutover enables the v2 generation only after that root has its new package; legacy runtime recovery files remain on disk and are removed only from Git tracking when necessary. A live owner, unavailable root or conflict in the workflow write-set is recorded as deferred or blocked in .agent-1c/snapshots/workflow-update-rollout.json. Repeat update-workflow from master after resolving the reported condition; completed roots are reused. Resume any stopped lifecycle action separately with its original command. Reload an active AI client when the report requests it.

## Install ai_rules_1c

After the first source infobase sync and configuration dump, let the ITL helper install project rules from `aiRules.repo` and immutable `aiRules.ref` in `.agent-1c/project.json`. The standard ITL path never clones or pulls a moving upstream branch directly. It checks the configured tag against `.agent-1c/dependency-lock.json` and runs that source's official installer.

For normal initialization, use only the monitored root bootstrap. For an already initialized project, use `update-ai-rules` below. Direct installer invocation is a non-standard recovery path for an explicitly configured custom repository; select and verify an immutable ref/commit first instead of following remote HEAD.

The wizard shows the detected executing client first and preselected as `[x]`, with Kilo Code as the fallback only for an unrecognized execution context. Press Enter to install only that client, or enter additional client numbers/names separated by commas or whitespace to install them together. The summary shows the complete set; rules, ITL surfaces, and MCP are reconciled for every selected client while the preselected client remains the session client. JSON init also accepts `agentTargets`; legacy `agentTarget` answers remain compatible. Later, from clean `master`, `itl-switch-client -Mode attach -Client <client>` adds a client without replacing existing members; `detach` removes only that client's owned surfaces, `switch` selects an installed client for the current invocation, and `status` reads the set. The helper snapshots managed writes, keeps unrelated user and RTK content, preserves client-specific models, and applies the pinned rules adapter. Existing multi-client `aiRules.tools` is reconciled as a set rather than collapsed to one client.

For an explicit configured-source compatibility check in the workflow repository, run:

```powershell
.\scripts\test-ai-rules-compatibility.ps1
```

To refresh `ai_rules_1c` after initialization, run:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action update-ai-rules
```

Ask the active client to update ITL rules. The helper runs only the pinned source installer, reconciles MCP for that client when ready, records the exact commit, reapplies the managed `USER-RULES.md` block, preserves `LLM-RULES.md`, regenerates native ITL commands and, when enabled, the Kilo/OpenCode routine agent, and avoids modifying source-managed `AGENTS.md` when it already points to `USER-RULES.md`.

`ITL_ROUTINE_MODE` is non-interactive and defaults to `off`. In `off`, every `/itl*` command runs in the main agent. In `auto`, `/itl`, `/itl-status`, `/itl-litemode`, and `/itl-result` remain direct while eligible long commands use `itl-routine` only when `SUBAGENT_MODEL_LIGHT` names an explicit inexpensive model. In `on`, every eligible command except `/itl-result` uses the routine and an explicit `SUBAGENT_MODEL_LIGHT` is required. `/itl-result` always stays in the current-dialog agent because that agent owns the task-level final summary; the isolated routine has no reliable preceding-task context. Empty or unknown values safely resolve to `off`; the helper never lets the routine inherit the parent model.

## Run Initial Lifecycle

After installing the workflow files, run the monitored script wizard:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1 -- -Action init-project -InitMode wizard
```

The wizard opens in an external PowerShell window, writes `.agent-1c/runs/<run>/status.json` plus `console.log`, collects setup values, writes `.dev.env` and `.agent-1c/project.json`, and then performs:

The agent must wait for the monitored launcher process to finish. A background launch that returns immediately makes the agent miss completion, and a persistent PowerShell session leaves a stale prompt open after the helper has already written its status. The launcher accepts terminal `succeeded`, `failed`, or user-declined `cancelled` status; it writes `failed` itself when the helper exits or times out without writing a terminal status.

On a repeated bootstrap, `cancelled` is left untouched and never resumed automatically. Only `succeeded` with `exitCode=0`, `stage=init.complete`, ordered timestamps, and the current project root is terminal success; other incomplete/failed init stages are eligible for recovery. Stages before a proven dump rerun 1C work, while `init.commit-dump` or later validates and commits the existing dump without repeating `/DumpConfigToFiles`.

1. Required software check with install suggestions.
2. Git initialization when `.git` is absent.
3. Checkout or creation of local `master`.
4. Apply the source repository policy. With `SOURCE_USES_REPOSITORY=true` and `SOURCE_REPOSITORY_UPDATE_MODE=workflow` (the backward-compatible default), update the source infobase from storage. With mode `external`, skip both repository and database-configuration updates against source and use its current state. When storage is not configured, this step is also skipped.
5. Dump of configuration files into fixed `src/cf`.
   - In `workflow` mode, the repository update command must pass `/ConfigurationRepositoryF`, `/ConfigurationRepositoryN`, and `/ConfigurationRepositoryP`.
   - In `external` mode, ITL must not pass `/ConfigurationRepositoryUpdateCfg` or `/UpdateDBCfg` against source; repository topology remains enabled so copied seeds and branch infobases are still unbound.
   - If `SOURCE_USES_REPOSITORY=false`, repository values must not be requested or passed; the developer manually updates the source infobase before `/itl-refresh` when needed.
   - First dump is full when `src/cf` is empty.
   - Later dumps are incremental with `-update -force` when `src/cf/ConfigDumpInfo.xml` exists.
   - If `src/cf` is not empty and `ConfigDumpInfo.xml` is missing, initialization stops with a clear error.
   - After the dump, `src/cf/ConfigDumpInfo.xml` must exist and the initial dump must be committed to `master`; if not, initialization stops.
   - The dump commit must stage and commit only `src/cf`. Unrelated staged files must not be included.
   - `src/cf` is tracked project content and must be force-added if a broad `.gitignore` rule such as `src/` would otherwise hide it.
   - 1C Designer commands must run strictly sequentially; the helper must wait for the repository update process to exit before starting the dump process.
   - For a repository-backed file infobase, the copied branch seed must be locally unbound with `/ConfigurationRepositoryUnbindCfg -force` before validation. Do not pass repository credentials to this command: the source repository binding must remain unchanged.
6. Commit of the baseline dump.
7. Installation of `ai_rules_1c`.
8. Commit of workflow/rules files.

If PowerShell is unavailable, start with `.agents/skills/1c-workflow/references/workflow.md`, then open only the matching topic reference for the manual equivalent commands.

## User Commands After Initialization

Developers should not need to remember exact names.

For Kilo Code, slash commands are generated per worktree. In the `master` worktree, show only:

```text
/itl
/itl-status
/itl-new-config-branch <branch name>
/itl-new-extension-branch <branch name>
/itl-update-workflow
```

In an `itldev/*` development worktree, show only:

```text
/itl
/itl-status
/itl-check
/itl-refresh
/itl-sync-master
/itl-refresh-lite
/itl-reset-branch
/itl-lock-objects
/itl-repository-commit-review
/itl-repository-commit-auto
/itl-finish
/itl-result
```

New branch commands create a sibling Git worktree by default and leave the current project folder on `master`. On success with a non-empty `userReport`, make the final response exactly that report rendered as Markdown, with no added introduction, conclusion, or separate worktree instruction. Do not translate it, convert it to a table, rename or merge fields, reorder or omit lines, summarize it, or replace it with `requiredAction`; the Russian report already contains branch paths, MCP/Browser state, instructions, advice, and the window-opening action. For Codex, that action tells the developer to add the existing worktree folder as a separate Codex project, restart the Codex app so it loads the worktree's `.codex/config.toml` and MCP servers, and only then start a task in `Local`; it must not ask Codex to create another `Worktree`. Use `-UseCurrentWorktree` only when the developer explicitly asks for the legacy single-folder checkout mode.

`/itl-refresh` remains the compatible full source → `master` → branch scenario and uses the same exact-response contract on success. Both refresh variants checkpoint accumulated non-ignored branch changes first. `/itl-sync-master` performs the shared source/master synchronization and always rebuilds the single latest-only seed; `/itl-refresh-lite` then refreshes one branch from the exact current `master` SHA without source or seed access. `/itl-refresh-all` performs one sync from clean `master` and refreshes every active ready branch with at most two workers. Their Russian `userReport` is authoritative. Do not read or reproduce `console.log` on success, replace the report with a generic success sentence, or build a separate summary from diagnostic output.

`/itl-result` has one command-specific response-composition exception. On success, render its complete `userReport` verbatim as one uninterrupted Markdown block. If the current-dialog agent already has reliable context from the preceding task, append a short `## Итог задачи` with the implemented change, verification evidence, and remaining risks or incomplete work. Do not call another tool to construct that summary or infer it from the export report, Git, or diagnostics. If reliable task context is unavailable, return only the `userReport`. This exception does not change the exact-only response contract of any other `/itl*` command.

From the main `master` worktree, `/itl-repository-mode workflow|external|status` changes or reports the local `SOURCE_REPOSITORY_UPDATE_MODE` without dirtying Git. The command is intentionally absent from `itldev/*` surfaces.

`/itl` must present the lifecycle as a process panel, not as a flat command list: current state, recommended next step, lifecycle path, visible client-native commands/skills or natural OpenSpec requests, then grouped additional helper actions. In a fresh clean `itldev/*` branch with `verification missing`, recommend choosing `executionPath=quick-fix|full-cycle` and, independently, `planningMode=direct|OpenSpec`, with `direct` as the default; do not recommend `/itl-check` before checkable changes exist. Never promise universal `/opsx*`; for the qualified Codex bundle, show the explicit-only `$opsx-explore`, `$opsx-propose`, `$opsx-apply`, and `$opsx-archive` aliases while keeping the six canonical OpenSpec skills for explore, propose, apply, archive, update, and sync available for implicit routing when the pinned bundle provides them. Recommend `/itl-check` after checkable configuration/extension/Vanessa feature changes or stale/failed/unknown verification.

The native `/itl` command wrapper must return successful helper `-Action help` stdout unchanged inside exactly one fenced `text` block with no content outside it, preserving every line break, blank line, and indentation. It must not summarize, translate, split the panel into custom sections, merge OpenSpec into visible slash commands, omit `Lifecycle:` or `Additional helper actions:`, or append a "no lifecycle actions executed" note; on helper failure it reports the actual error instead of fabricating a panel. Existing open worktrees may have a stale ignored command surface; run update-workflow from master and inspect its per-branch outcome. Repeat it for deferred roots after their active owner finishes; use switch-dev-branch when changing branches.

Advanced/helper actions such as extension setup/dump, project initialization, workflow/rules update, and vibecoding1c MCP remain available through natural-language requests or direct PowerShell helper actions. ROCTUP/Vanessa on-demand backend control is private and is not a user command.

OpenSpec remains owned by the pinned `ai_rules_1c` upstream snapshot. A healthy managed client bundle is reported as `native`; an intentional manifest `bundleSkipped` with a complete `openspec/` workspace, managed `sdd-integrations.md`, and ITL `USER-RULES.md` preflight is reported as `natural`. Missing/damaged managed artifacts are `unavailable` and must not fall back silently. The external `openspec` executable is diagnostic only: its absence does not block natural mode and never triggers `npm install` or `openspec update`.

Use the active client's command or skill picker to discover the generated project surface.

For Codex:

```text
master:
$itl
$itl-status
$itl-new-config-branch
$itl-new-extension-branch
$itl-refresh-all
$itl-update-workflow
$itl-repository-mode
$itl-switch-client
$itl-litemode

itldev/*:
$itl
$itl-status
$itl-check
$itl-verify-fix
$itl-refresh
$itl-refresh-lite
$itl-reset-branch
$itl-lock-objects
$itl-repository-commit-review
$itl-repository-commit-auto
$itl-finish
$itl-result
$itl-litemode
```

Only the skills valid for the current Git context are generated. They are ignored runtime files, refreshed by the normal client-surface synchronization, and configured with their exact hyphenated command token as `interface.display_name` plus `allow_implicit_invocation: false`. The Codex picker therefore shows names such as `itl-refresh` and `itl-result` consistently with the other clients without making the aliases compete for implicit routing context. Open a new Codex task after generation so the picker rereads them.

Natural language and the general workflow skills remain available for advanced or recovery work:

```text
Create a 1C development branch named order discounts.
Refresh the current 1C development branch from fresh master.
Export the result for the current 1C development branch.
Close the current 1C development branch and export the final result.
Sync master from storage or from the current source infobase state.
List current 1C development branches.
Show the master worktree path.
Show development branch worktree paths.
What 1C workflow actions are available?
```

`/itl-result` follows `VERIFICATION_POLICY`. On success its compact result and Russian `userReport` contain the normalized absolute CF/CFE path, adjacent schema-3 manifest path, and the full/partial configuration-repository transfer list for the current branch diff; return that report unchanged to the developer. The default `warn` policy emits a prominent warning and continues without confirmation. `block` stops result export until a fresh passed check; fingerprint changes during export always stop it. The legacy `-AllowUnverifiedResult` remains recorded only when explicitly passed. `close-dev-branch` keeps its separate explicit override contract.

## Completion Report

After each lifecycle action, report:

- Action executed.
- Git branch.
- Relevant commit hash.
- Source or development branch infobase path.
- Development branch worktree path when created or selected.
- CF/CFE result path when exported.
- Result manifest path when exported.
- Latest 1C log path.
- Publication URL when created.
- Any open risks or manual follow-up.
