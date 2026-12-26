---
name: itl-vanessa-ui-mcp
description: Use only when a 1C development-branch task needs runtime UI evidence from Vanessa UI MCP: observe a changed form or command, reproduce or debug UI behavior, or clarify/record steps for a Vanessa Automation scenario that static code and metadata analysis cannot establish.
---

# ITL Vanessa UI MCP

Vanessa UI MCP is branch-local runtime tooling for the current `itldev/*` worktree. Its TestManager and `client_mcp` run in the worktree's empty service infobase; its TestClient and `VAExtension` run in the development infobase through Vanessa Automation `runMcp`.

It is distinct from **Vanessa Automation verification**: `/itl-check` runs `StartFeaturePlayer` in the `TESTMANAGER -> TESTCLIENT` topology, produces JUnit and checks the event-log baseline. That verification flow is not an MCP operation and must not be replaced by this skill.

## When To Use

Do **not** start Vanessa UI MCP merely because a request mentions a form. For static questions about form structure, attributes, commands, handlers, bindings, or a direct source change, first use graph/code MCP and the configuration sources.

Use Vanessa UI MCP only when one of these conditions is true:

- you changed what a form, command or message shows or does: observe the result after the edit, as `verification-change.md` describes; no failed static analysis is needed;
- the user explicitly asks to inspect, show, reproduce, or debug behavior in user mode;
- the task needs actual UI steps for recording or clarifying a Vanessa Automation scenario;
- source and metadata analysis leave a named runtime gap because the final form depends on indirect code, roles, functional options, opening parameters, extensions, or dynamic form changes;
- ROCTUP returned `ITL_ROCTUP_DANGEROUS_KEYWORDS_REJECTED` for code the task needs in the branch infobase: put that code unchanged into one `И я выполняю код встроенного языка на сервере (Расширение)` step of a `.feature` under `build/agent-artifacts/<task-id>/tmp` and run it with `run_scenario` and that `filePath`. The step returns no value; write what you need to read back to a file in the same directory.

Before calling the MCP, name the changed result to observe or the runtime question. Do not call it for a question the sources already answer; reading the source does not prove a changed result.

## Runtime Flow

1. Work only in the active `itldev/*` worktree.
2. If configuration or extension sources changed since the last branch-infobase load, run the supported `update-dev-branch-base` helper action first. Its fingerprint check skips Designer/Enterprise when the infobase is already current; a `.feature`-only edit needs no base update. If the facade still returns `ITL_INFOBASE_APPLICATION_NOT_READY`, run that helper once and repeat the original MCP call once without asking the user.
3. Call the pre-registered `itl-vanessa-ui` MCP server. It exposes compact `resolve_tool` and `call_tool`; the verified 38-tool catalog stays inside the facade. For a known parameterized semantic tool, call `call_tool` directly with its exact inner `name` and `argumentsJson` containing one JSON-encoded object with only explicitly intended fields; this preserves arbitrary inner property names across schema-restricting clients. For a no-argument inner tool, use `arguments={}`. Never send both forms. Use `resolve_tool` once only when the name or schema is unknown; resolution does not start Vanessa or 1C.
4. The first `call_tool` invocation installs missing cached CFE tooling, silently installs/enables the embedded VanessaExt component, and starts a backend instance owned by this client process. There is no confirmation dialog to click; startup fails closed if VanessaExt is not ready. When a UI tool needs TestClient, invoke inner `manage_test_client` with `action="connect"` and `profileName="itl-ondemand"`. Do not create/edit that profile and do not launch `1cv8.exe` yourself: Vanessa Automation starts its TestClient on the separately leased port supplied by the gateway.
5. Use its semantic tools only to answer the recorded runtime question. The backend and its owned TestClient may stop after ten minutes without completed calls. Database ownership is call-scoped and ends only after the result and bounded owned cleanup; idle time between calls owns no database resource.
6. Do not invoke helper start/stop/status actions and do not call the backend through raw HTTP. Report structured facade, catalog, unsafe-action-protection, VanessaExt, or TestClient errors as returned.

## Database Access Handoff

Do not create or finish a retained UI database phase. A conflicting lifecycle, test, or measurement execution waits on the exact call-scoped guard and proceeds automatically after owned cleanup. For an interactive profile owned outside this facade, use its existing exact `stop-vanessa-profile` action instead.

Release only access owned by the current task and exact facade/profile instance. Never finish or stop a foreign holder; report its owner as the blocker and leave its TestClient, process, and lease intact. Idle timeout or client exit is an abandonment fallback, not a normal handoff.

For changed feature development, pass known inner names such as `search_for_steps_by_keywords`, `open_feature_file`, `check_syntax`, `get_info_about_line_scenario`, `run_scenario`, `get_test_results`, `user_actions_recording`, `execute_form_actions`, `get_window_list_os`, and `get_window_screenshot_os` directly to `call_tool`; do not resolve them first. Search arguments are only `search_name`, `search_description`, `search_type`, `exclude_name`, `exclude_description`, `exclude_type`, and `limit`. Do not treat a knowledge-base entry as proof that a runtime step exists. Query it only for a named gap and in a bounded portion: `search_string` is text, so prefer a narrow `question_search` or `answers_search`, while `questions_only` plus one `one_question` remains useful when browsing by number is cheaper. Use only the calls needed for the current question and one facade instance. Pair `run_scenario` with `get_test_results` from that instance and feature SHA, but treat the result as diagnostic feedback rather than a persisted gate.

When an interaction fails twice without new evidence, change the route (recording, another entry point or the form/module code) or report the blocker (`AGENTS.md → Completion and repeated obstacles`); do not keep rewriting one scenario. For an unknown interaction, optionally record the shortest action with `user_actions_recording` `start`/`stop`. Returned Turbo Gherkin is a draft: remove noise, replace captions and coordinates with stable element names, establish deterministic setup, and add exact assertions. Prefer one short `execute_form_actions` `actions_json` batch for deterministic exploratory input, but end it before a modal dialog, window change, or intermediate assertion. For visual evidence, always call `get_window_list_os`, choose an exact returned title, and only then call `get_window_screenshot_os`. Never enumerate the whole command interface or form when a targeted read answers the question; command-interface `get_all` is reserved for an unknown route or an explicit complete-interface audit. If local libraries and semantic step search are insufficient, `frequently_used_steps` may suggest a fallback but never proves suitability.

`run_scenario` with `mode=reloadAndRunFromLine` and the real `lineNumber` can shorten diagnosis, but it may skip setup and cannot certify the scenario. Rerun the complete focused scenario before drawing a behavioral conclusion; `/itl-check` remains the gate.

`run_scenario` progress is conditional. Vanessa emits `step N/M` notifications, and the facade forwards them only when the calling MCP client supplied a `progressToken`; the client must also expose those notifications to the user. Without that metadata, no intermediate message is promised. The Vanessa backend uses one UI session, so a concurrent `get_vanessa_automation_state` can wait behind the active scenario and is not an independent liveness probe. Set the caller timeout from the expected scenario duration; silence alone is not a hang. `progressTokenProvided` identifies missing caller metadata. `progressNotificationsForwarded` is the count at outcome recording; asynchronous handlers can finish later. Correlate `progressEvidenceId` with `<instance>.progress.jsonl` for successful forwarding events, including late notifications; do not infer absent upstream progress solely from a zero completion snapshot.

## Step Notes

These notes apply to the pinned Vanessa Automation `1.2.043.42-itl-r20` backend.

- `run_scenario` with `filePath` in modes `all`, `reloadAndRun` and `reloadAndRunFromLine` reloads the file from disk and returns `featureSha256` of the executed bytes; compare it with the file you just wrote. Without `filePath`, and in `selected` or `fromCurrentStep`, the previously loaded text with its selected scenario or step runs. `ITL_FEATURE_INVALID_XML_CHARACTER` names `file:line:column` of a control character, such as `\f` produced by an unescaped Windows path; `ITL_FEATURE_CHANGED_DURING_LOAD` means the file was still being written.
- In ITL runs every built-in code step `(Расширение)`, including the `через буфер обмена` variants, runs through the file-code channel and fails with the original exception or compilation error. `ITL_CLIENT_CODE_CHANNEL_UNAVAILABLE` rejects a clipboard variant that could not report its result; use the plain step.
- `execute_feature_step` runs one line without its scenario context. `ITL_VANESSA_STEP_FAILED` carries the step error; `ITL_VANESSA_STEP_NOT_PROVEN` means the line did not end with the status Success. Prove behaviour with `run_scenario`.
- `manage_form_elements` `navigate_to_row` succeeds only when the current row stays on the criteria row after the form's activation handlers. `ITL_ROW_NAVIGATION_NOT_CONFIRMED` reports the actual row: the form moved the cursor, so change the route instead of repeating the call.
- For an HTML document field, both `И в поле HTML документа ... я нажимаю гиперссылку '<текст>'` and `click_hyperlink` with `hyperlink_title` also reach anchors inside collapsed `<details>`; `ITL_HTML_HYPERLINK_NOT_FOUND` lists the anchors found as `text -> href`.
- A window title gets ` *` while its form is modified. `И Я активизирую окно` matches the title as a pattern where `*` stands for any characters, so use `'Администрирование рабочего стола*'` for a form that may be modified.
- `И я выбираю файл` presets the next file dialog with a file path. Before a directory-selection dialog, pass the directory with a trailing `\`; without it the product received the parent directory. Assert the resulting file location in a separate step.
- A TestClient closed with `И я закрываю TestClient` reconnects on its assigned port at once; leftover TIME_WAIT or CLOSE_WAIT connections do not occupy it. `ITL_TESTCLIENT_NO_FREE_PORT` means a process still listens on every port of the profile range, such as a TestClient that was not closed; do not widen the range or drop a profile to pass.

For a one-off dropdown check, open and inspect the list, select, and assert the resulting value; the steps may come in separate calls. In a hidden TestClient only the selection takes the user's focus and reopens the list first, so a filter typed into the open list is lost. `ITL_DROPDOWN_FOCUS_LOST` means another window took the foreground during the selection even after the step's own two repeats: the value is unconfirmed, so read it before any retry. With the user's agreement, set boolean `dropdownPrompt` on `run_scenario` or `execute_feature_step` to override the project and scenario policy.

## Failure Handling

For connection/cleanup failures, use the existing facade owner in [local MCP recovery](../1c-workflow/references/mcp.md#availability-recovery-and-return-to-work) before fallback; do not request a manual reset. Recovery does not replay an unknown UI action. For `ITL_VANESSA_TESTCLIENT_NOT_CONNECTED`, call `itl_recover_connection` before the next UI call.

A request-phase deadline returns `callOutcome: unknown` with the last received `lastProgress` step. The facade has stopped that backend, so `get_test_results` cannot report the call. After a mutating scenario times out, first run a read-only probe of the affected state, then repeat only the missing part; never blindly rerun setup that may duplicate data. A read-only scenario may simply be repeated.

If a call fails, report the structured facade error and its log path when present. Classify facade/backend/TestClient/path/unsafe-action failures as runner infrastructure and keep a previously passing feature unchanged. Treat syntax, unsupported-step, assertion, and product-behavior failures separately; do not relabel them as runner failures. Ignore stale or foreign-instance evidence. Then use static analysis only as an explicitly labelled diagnostic fallback: it cannot prove the missing runtime behavior.

Run `/itl-check` as the only Vanessa Automation verification gate after configuration or test changes. Diagnose its current run from `status.json`, JUnit, error files, fresh event-log report/entries, `vanessa.log`, and TestClient `/Out`, in that order; `/Out` is supplementary because Enterprise may leave it empty. A screenshot is supplementary: capture the intended TestManager window before cleanup, never an arbitrary active window, and do not substitute it for structured results. Never ask the user to click through an ordinary automated run. Do not delete, skip, filter, or weaken a core assertion merely to make verification green.
