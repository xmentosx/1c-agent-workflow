---
name: 1c-workflow
description: Route non-routine work in installed ITL 1C projects for initialization, MCP, repository review comments, unclear development modes, recovery, unusual topology, and detailed explanations. For routine status, branch creation, checks, refresh, export, or switching use 1c-workflow-fast or an explicit generated itl-* skill. Never use for development, review, tests, or docs of the 1c-agent-workflow source repository.
---

# Detailed ITL workflow router

Explicit generated `itl-*` skills run alone. Natural-language routines use only `1c-workflow-fast`.

For a suspected workflow defect or rule conflict, use `references/workflow-incidents.md` to recover or propose a scoped exception and resume the original task.

Use `scripts/agent-1c.ps1` when PowerShell is available. Open only the matching topic below. Open `references/workflow.md` only for help, an unclear request, or the complete client-aware command menu:

- `references/init-setup.md`: init, checks, web publication/Vanessa setup, `update-workflow`, `update-ai-rules`.
- `references/project-components.md`: several components, Git sources, project panel, or a project without 1C.
- `references/base-work.md`: `base-only` work without branches, external processors/reports.
- `references/mcp.md`: ROCTUP data MCP, vibecoding1c MCP, branch Vanessa UI MCP, External MCP, legacy Data MCP.
- `references/branch-lifecycle.md`: branches, worktrees, extension helpers, context activation, refresh, list/switch, advanced close.
- `references/verification-result.md`: `/itl-check`, Vanessa Automation, event-log baseline, result export, review comments, `verificationPolicy`.
- `references/yaxunit-tests.md`: author algorithmic unit tests, boundary partitions, and dangerous invariants with YAxUnit.
- `references/dev-branch-development.md`: unclear development mode, the complete branch-development menu, or pending extension setup inside an existing `itldev/*` branch.
- `references/dev-branch-quick-fix.md`: an already classified direct quick-fix inside `itldev/*`.
- `references/dev-branch-direct.md`: an already classified direct full-cycle change inside `itldev/*`.
- `references/dev-branch-openspec.md`: an already selected OpenSpec planning flow, with quick-fix or full-cycle execution chosen independently, inside `itldev/*`.
- `references/vanessa-tests.md`: author or edit focused Vanessa Automation feature tests.
- `references/vanessa-authoring.md`: use MCP selectively while developing or diagnosing Vanessa tests.
- `references/vanessa-recipes.md`: open one matching pattern after `vanessa-tests.md` selects the check.
- `references/advanced-actions.md` and `references/auxiliary-contours.md`: agent-led extra configurations, bases, tests, CF, extensions, MCP.

Human-facing guides live under `docs/itl-workflow/`; read only for explanation. For unclear intent, show helper `help` unchanged.

## Safety Guardrails

Fresh target projects must start with the package bootstrap:

```powershell
powershell -ExecutionPolicy Bypass -File <source>\install-agent-1c-workflow.ps1 -ProjectRoot <project>
```

Bootstrap owns managed-file copy and the monitored launcher; do not expand it into manual copy steps.

Installed projects must start with the foreground monitored launcher:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-agent-1c-window.ps1 -- -Action init-project -InitMode wizard
```

Do not call the wizard helper directly, preflight with `Test-Path` (raw probes may emit CLIXML), use background PowerShell or `timeout: 0`. If terminal input is unavailable, do not collect the questionnaire in chat and do not continue the lifecycle manually. The launcher owns status and uses the shared action timeout policy (`init-project` defaults to 14400 seconds); use `-KeepWindowOnFailure` only for debugging.

Long actions use a positive long timeout above their action limit: `timeout_ms >= 14700000` for default `init-project`/`sync-master`, `timeout_ms >= 3900000` for other long actions; raise it for a higher limit. A client with a lower foreground cap (Claude Code) runs the same command with `run_in_background: true` and awaits its notification; that is not background PowerShell. Do not use `120000 ms`; status/help do not need it. 1C Designer/Enterprise may run `/LoadConfigFromFiles ... /UpdateDBCfg`.

If monitored bootstrap is interrupted, repeat the same command with `timeout_ms >= 14700000` for the default limit, or configured limit plus 300 seconds; the launcher owns orphan detection and resume. Do not delete Git locks, continue init manually, or edit run status.

After any successful compact-runner action with a non-empty `userReport`, the final response must be exactly that Russian Markdown. Exceptions: on `classify-tests-after-refresh:*`, follow its `advanced-actions.md` continuation before finalizing; on `export-dev-branch-result`, follow its explicit wrapper's verbatim-report plus context-only task-summary contract. Never ask the developer or run 1C. Do not translate it, convert it to a table, rename or merge fields, reorder or omit lines, use a code fence, summarize, substitute `requiredAction`, read `console.log`, or lose settings, evidence, MCP/Browser, advice, and actions. New worktree windows need no reload. On `userReportOmitted=true`, follow report recovery in `.agents/skills/1c-workflow/references/advanced-actions.md`; omission never changes the helper result.

With default `DEV_BRANCH_UNSAFE_ACTION_PROTECTION_SETUP=manual-confirm`, create branches through `scripts/run-agent-1c-window.ps1`: a valid source confirmation makes the run question-free, otherwise the copied base is confirmed immediately after repository unbind. Direct helper calls require that source confirmation or explicit automation with `DEV_BRANCH_UNSAFE_ACTION_PROTECTION_SETUP=skip`.

Ask setup questions only when the helper cannot collect them. Store secrets only in `.dev.env` or environment variables. Keep ITL overlay rules in `USER-RULES.md`.

Use sibling Git worktrees, leave the main folder on `master`, and load only the copied branch infobase. Stop on unexpected dirty Git state before lifecycle changes.

Use `/itl-check` or `check-dev-branch` for the final executable gate. It runs configured YAxUnit unit tests, Vanessa Automation through `TESTMANAGER -> TESTCLIENT`, reads JUnit, and checks the event-log baseline. For change/cumulative proof planning, follow `references/verification-change.md`. Never replace it with MCP, a headless EPF, or `/deploy-and-test`.

ROCTUP MCP is the preferred branch-local data channel in `itldev/*` and needs no web publication. Use Vanessa UI MCP only when static analysis cannot answer the UI question; `/itl-check` remains the separate verification runner. vibecoding1c MCP is helper-managed; External MCP is unmanaged. Never paste keys into chat or tracked files.

Read ignored runtime folders only when diagnosing a specific helper run or artifact.

Never start `1cv8.exe` through `Start-Process`: it bypasses the per-infobase session guard. Every 1C launch, including a user request such as "open Designer for base X", goes through `Start-OneCProcessBackground` with any command-line arguments, the exact base, and `-Visible` when the window is for the user (hidden otherwise); see `references/workflow.md`.
