# ITL Workflow feedback

Use this route for a reproducible workflow defect or a workflow suggestion from
chat. For a confirmed defect, save an immutable local handoff under
[incident rules](workflow-incidents.md), then run `Prepare`.
The project owner's saved answer decides whether reports are sent:
`ITL_WORKFLOW_FEEDBACK=on` in `.dev.env` is their standing permission, `off`
forbids sending. Without an answer the helper returns `ask-permission`: ask
once, as its `question` says, and repeat the step with `-Permission always`,
`once` or `never`. Pass only an answer the person gave; `always` and `never`
are saved for the project. Honor a request to keep one report local, also when
other reports are sent later. If delivery fails, report the
local path or receipt ID and resume the original task.

## Prepare and deliver

In a new handoff, include `incidentKey: <CODE>@<owner>` and
`incidentGeneration: <g>`. Use the installed `known-defects.json` to determine
the generation. An absent key means 0. A record without `generation` means 1.
Add one fenced block labeled `itl-feedback` with JSON fields `incidentKey`,
`incidentGeneration`, `client`, `symptom`, `steps`, `expected`, `actual` and
`workaround`. Free-text fields are limited to 2000 characters. Keep personal
names, infobase paths, logs, attachments and credentials out of those fields.
The helper gets the code and owner from the key and the version from the
installed lock.

For a suggestion, prepare UTF-8 JSON with `suggestion.title` and
`suggestion.description`. The title is limited to 128 characters. Keep the
JSON used between the helper and MCP in ignored artifacts in the current
worktree. Use `.agents/skills/1c-workflow/scripts/workflow-feedback.ps1` from the
project root. Pass the JSON file through `-DataPath`, the handoff through
`-ReportPath` and the receipt ID through `-ReceiptId`. The helper returns
JSON. Copy MCP replies from their exact `structuredContent`.

1. `Prepare` checks the local setting and report fields. For `read-capabilities`,
   call `workflow_feedback` as returned; it sends nothing from the report.
   Repeat `Prepare` with the result in `capabilities`. With organization
   authorization and the owner's permission, continue with duplicate search and
   deliver without asking about each report. Return a local result when the tool
   is missing or disabled.
   On `capabilities-data-shape`, wrap the response in `capabilities`, keep any
   `suggestion` alongside it and repeat `Prepare` with that file. On
   `handoff-generation-required`, add `incidentGeneration` to the JSON block
   using the installed generation and repeat `Prepare`.
2. For `read-target`, run the returned searches. In `searchPages` and
   `previousSearchPages`, save each page as an object with the input `cursor`
   (empty for the first page) and the complete search `structuredContent` as
   `response`. Include `project_scope` even when `issues` is empty. Continue to
   an empty `next_cursor`. On `search-incomplete` from missing page data, fetch
   the full pages and repeat `Plan` with the same receipt. Leave the receipt
   pending on limited coverage or read failure. Read candidates with
   `read_ticket`, using `include_comments=true`
   and `include_attachments=false`. The helper checks `access_check=fresh`.
   Put results in `tickets` and `previousTickets`. For a suggestion, provide
   `issueId` and `ticket` after confirming a live semantic match. For
   demonstrably distinct causes under the same key, provide a reproducible
   `distinctCause` marker of 3–100 characters from `A-Z a-z 0-9 . _ -`.
   The maintainer reviews the resulting related case.
3. `Plan` takes `capabilities` and the read results. When the receipt already
   has an operation, follow `read-journal` and pass `journal`. After a confirmed
   creation or observation, get a fresh `ticket` for the next step. For a
   relationship also read `relatedTicket` and get `inspect` from
   `write_operation(action=inspect)`. Call `Plan` immediately before **each**
   write or retry, including for a saved plan. Pass `operation.arguments`
   unchanged to the indicated tool. The helper checks local `off`, and the
   server checks organization authorization.
4. `Confirm` takes `journal` and the live `ticket`. Continue until the helper
   confirms delivery or reports a pending reason. On an ID conflict, read the
   journal. Confirmation validates the live ticket, observation or relationship.
   Retry an unknown outcome with the same ID through Writer reconciliation.
   If Writer cannot prove the outcome, give its ID to the operator and suspend
   automatic retries for that receipt. Refresh `inspect` for a version conflict.
5. `Pending` returns up to five receipts for the originating worktree. Retry
   through `Plan` with the current authorization and destination. For local
   cancellation, use `Confirm -Cancel` with the receipt ID. A `Pending` check
   removes expired receipts after 90 days.

`ITL_WORKFLOW_FEEDBACK=off` in the main checkout's `.dev.env` applies to the
clone. The same setting in the originating worktree also covers its saved
receipts. For a request already sent, reconcile its outcome in the journal.
A handoff remains local when sending was disabled before the first write.

Tell the user the confirmed link, the pending receipt ID, or the reason for a
local result. When the result includes publication proof, use its channel and
full SHA. An older installation can update within its own confirmed channel.
For another channel, report where publication is already confirmed.

## Keep workarounds in organization memory

Record a verified workaround immediately through the existing Scoped Memory
route in the `organization` scope. Use the title
`Обход — Дефект ITL CODE@owner — после g` so old searches for
`Дефект ITL CODE` still find it. Include `applicability.incidentKey`,
`applicability.incidentGeneration`, the conditions of use and the evidence
from the handoff. For a long key, use the shorter title
`Обход — Дефект ITL CODE` and keep the full key and generation in
`applicability`. The index preserves ambiguous titles, and recall evaluates
the original note.

Once `Confirm` returns a link, use `remember` with the existing `note_id` and
`data_id` to add it to that note. When reusing a legacy note, save and confirm
a discoverable copy with the protected title and the existing evidence.
Legacy notes without a generation describe the initial case. An updated
installation hides fixed generations locally. The memory owner controls
availability of the shared note.
