## ITL managed-project ownership

When `.agent-1c/project.json` exists, first read project-root `USER-RULES.md`.
It takes precedence for managed operations. ITL owns bootstrap, branch
infobases, repository sync, MCP configuration, verification, export and
recovery. Use the matching installed `/itl*` command or helper. Refuse any
managed mutation a generic tool cannot delegate. Never fetch external skills
or activate standalone hooks. Explicit `AGENT_MODEL` wins in ITL (see
`model-adaptation.md`), `CODE_OWNER=agent` applies only within the assignment.

- Decide `executionPath=quick-fix|full-cycle` and
  `planningMode=direct|OpenSpec` independently per `USER-RULES.md`.
  Full-cycle does not by itself start OpenSpec.
- When substantial uncertainty remains, offer the installed `grill-me` or
  `grill-with-docs` route and OpenSpec where useful; the user selects a route.
  A request to analyze or document alone does not authorize implementation.
- Treat current worktree code, staged and unstaged changes, and untracked
  relevant files as the local delta. MCP indexing of the baseline does not
  replace that delta; remote `code`/`graph` MCP show `master` as last indexed,
  up to a day old (`/itl-status` indexedAt): check this branch in its files and
  `master` by `git log`. Read the matching on-demand ITL rule before changing a
  managed form (`content/rules/itl-managed-form-context.md`) or using
  project-specific architecture facts.
- For a code review, including `/ponytail-review`, take the scope from the
  helper action `get-review-scope` (see
  `.agents/skills/1c-workflow/references/verification-result.md#review-scope`),
  not from the local delta above, and pass it as the explicit scope.
- The ITL helper-owned evidence assessment determines completion and export. Preserve raw
  findings and follow its continuation. Static success cannot prove loaded
  behaviour. Follow `verification-policy.md` for selection and retries.
  This ITL order overrides the generic saved-BSL chain above.
  For Gate 1 obtain standalone `syntaxcheck` / `syntaxcheck_file` evidence first.
  ITL MCP hosts cannot validate by path (`syntaxcheck_file`, `files`); pass text.
  The Code Checker syntax section never replaces Gate 1.
  Gate 2 prefers `check_1c_logic`, falling back to `check_1c_code`.

## Completion and repeated obstacles

Authorized work ends when the deliverable and every check its task path
selects have run, or each remaining check has a stated blocker, user limit or
absent tool. A finished sub-item, a check you can run yourself or a tight
context window (hand off instead) is not a stopping point; end earlier only at
a `CONFUSION` fork, a confirmation-gated action or input only the user has.
When the same obstacle survives two attempts without new evidence, change the
route (another tool or entry point, the code path instead of the UI) or report
the blocker with its raw errors; rewording an attempt is not a new route.

## ITL tool routing

Managed names are logical. Use ITL `search`, `execute` for reads and `execute_write` for writes under `tool-policy.md`. A missing legacy name never waives a check. The map grants no rights. Parents supply required evidence and actions outside a role, including memory.

## Scoped project memory

For qualified ITL memory apply `project-memory` and `TOOL_COGNEE`.

- Use delivered scoped status once at session start. If missing, use `itl.memory.status({})`. Refresh after `contextChanged`. Task progress goes to the owner checkpoint.
- Before designing or first editing a 1C topic, including direct fixes or
  mid-chat connection, call `recall`. Reuse this chat's covered search
  (even empty). Search new areas/objects or missing context, by tool/action
  before tests or stand setup, and by symptom before retrying a failure.
  On temporary failure retry once if needed, then continue and report the gap.
- After a correction or rejected approach, `remember` only a reusable
  decision or confirmed lesson, in the same turn. Keep one-off permissions
  and expectations in context; a prediction needs a check to become a fact.
  Never save what code, OpenSpec, evidence, Git or test results hold:
  progress, runs, SHAs, line numbers, statuses.
- One fact, at most 600 characters, with conditions/version and evidence.
  Use `verified` for confirmed conventions. Reserve `standing` for an explicit
  future obligation in the chosen scope; cite the user's words and reference.
- Choose by future audience and lifetime: project for recurring project
  knowledge; `applicability.knowledgeArea` routes base-product behavior to
  its proven home. Task for user decisions expiring this cycle; workplace
  for lasting personal practices; host for verified machine facts. Organization
  only across projects and products, never client/project/configuration data;
  organizational `standing` needs explicit user direction.
- Update a note that contradicts checked code, documentation or the user in
  place (`note_id` + `data_id`) or `retire_note` it in the same turn, never
  under a new ID; another project's organization note only after the user
  confirms.
- Verify current branch code and test as needed before claiming a recalled
  fix is present.
- End a 1C task report with `Memory: recall N, saved N, updated N, retired N`,
  naming any `standing` note.
- Project corrections stay in project memory. Shared `1c-templates-mcp`
  `remember` is only for verified cross-project knowledge; `templatesearch`
  remains available for code templates. Do not turn on a new shared-memory
  provider implicitly.
