# Task Completion

Open for `/itl-finish`, for the Mantis issue of a task, or when a delivery stops with `TASK_ISSUE_REQUIRED`.

Two sources answer two questions. The project rules (`completion` in the product catalog and in `.agent-1c/project.json`) say what is required. `ITL_APPROVAL_DELIVERY`, `ITL_APPROVAL_KB` and `ITL_APPROVAL_MANTIS` in `.dev.env` say who approves: `ask` is the human, `auto` is you. The helper combines them; do not read or merge them yourself.

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action task-completion -TaskCompletionStep <step>
```

| Step | Use |
|---|---|
| `status` | Rules, approvals, results and the next action. From any project folder add `-TaskIssue <number>`: the results survive a reset or deleted branch |
| `link -TaskIssue <number> -TaskTitle "<title>"` | Bind the issue after reading it in Mantis. Without a title the issue is marked unchecked. Linking a finished issue again starts its next round |
| `employee [-TaskEmployee "<surname and name>"]` | Show or change the name that signs Mantis texts |
| `postpone -TaskText "<user's words>"` | The user does not want to decide now |
| `create -TaskTitle "<title>" -TaskMantisProject <id>` | Reserve one `operation_id` for the agreed new issue |
| `objects` | Changed objects that can have help, and whether it exists |
| `help-draft`, `help-document` | The help document in Word: editable draft, then the file and its comparison with the configuration |
| `comments` | The request and every comment of the issue with its state and `read` value |
| `reply -TaskFile <answers.json>` | Answer comments and mark those that ask for nothing |
| `documents [-Force]` | Take the revision in force from the issue as the base of the next one |
| `publish [-TaskFile <document-set.json>] -TaskText "<what changed>"` | Replace the files of the issue and update their one comment |
| `resolve`, `reopen` | Final status after a fresh reading; return a resolved issue to work |
| `start [-ApprovalDelivery ask\|auto] [-ApprovalKb …] [-ApprovalMantis …]` | Begin or continue; one-off choices last until this completion ends and change no setting |
| `record -TaskItem <item> -TaskResult <result> -TaskText "<text>"` | Save the outcome of one item |

## The issue

- At the start of a task take the number from the request, the linked documents or the user. A branch name is never a number. If it is unknown and `status` reports `не выбрано`, search similar issues and offer: link one, create one, or decide at delivery.
- Any refusal before delivery, including “no Mantis”, only postpones the question. Record it with `postpone`, do not ask again while working, and ask at delivery with a reminder of that answer.
- Delivery and completion do not start without a choice. Skip Mantis only when the user says so in answer to that question or in the request itself (“помести без Mantis”): repeat the stopped step with `-TaskMantisSkipped "<user's words>"`. It covers this delivery and its completion. Silence, `auto`, “заверши сам”, “как есть” and “сейчас некогда” are neither a skip nor consent to create an issue.
- Create an issue only after the user has seen the title, the description and the Mantis project. Run `create`, call `execute_write` with action `create_issue` and the reported `operation_id` and `actor`, then `link`. After an interruption run `create` again: it returns the same `operation_id`; check it with `write_operation(action="status")` before writing.
- When Mantis is unavailable, name the cause. A known number can be linked without a title; creation waits, or the user chooses to skip.
- `TASK_EMPLOYEE_REQUIRED`: nothing is written to Mantis without the name of the employee. Ask the user for the surname and first name and repeat the step with `-TaskEmployee`. It is kept for the Windows user, so other projects and branches do not ask. Never take it from Git, a login or an agent name.
- After `link`, or after `-TaskMantisSkipped`, continue the stopped operation without a new request from the user.

## Order

1. **Before the final check.** Bring comments in the changed code up to date. Run `objects`; where a user can see the change, write the help document first (below), then edit the help in the sources with `1c-help-manage`. Record `help` as `not-applicable` with a reason when only internal modules changed. For a component without 1C this item means its README or API description. These edits change the configuration, so `/itl-check` follows them.
2. **Delivery.** For a 1C repository run the transfer of `/itl-repository-commit-review` without `-RepositoryTransferMode`: the approval setting selects the mode. The helper adds the number and the title and records the version. For Git use the text of `Текст версии или коммита`, push with `component-publish`, open the merge request, and after it is accepted run `record -TaskItem delivery -TaskResult done -TaskText <full commit in the main branch>`, for a component with `-ComponentId`. With `ITL_APPROVAL_DELIVERY=auto` the setting is the user's agreement to the push and the merge request; merge yourself only where the user allowed it and the required checks passed. While the merge request waits, report whose action is needed and stop there.
3. **Documents.** Prepare the technical and the user document once with `itl-document-change` and use them for Mantis and the knowledge base. `/itl-finish` is the explicit request that this skill and `itl-publish-change-to-mantis` need.
4. **External records.** First the articles and the contents page (`kbUser`, `kbTech`) through `product-docs`; follow the design rules on `rulesPageId`, update the existing article before creating another. Then `publish` and `reply`; these steps and `resolve` record their items themselves. `resolve` is last and refuses while a comment or an item is open.

Unfinished documents never hold the code back; they hold back only «Решено». A new version of the same component returns the documents and answers to unfinished, because they describe the earlier result.

## Help document

The user guide is later assembled from it, so its text comes first and the configuration follows. One file per issue: `Справка.docx` next to the task record in the main project folder; it survives a reset branch.

1. `help-draft` writes a text draft with the full help of the changed objects. Remove sections whose help does not change, write the complete new text of the others, add `# <object>` for new help.
   The draft uses `## section`, `### subheading`, `- ` and `1. ` lists, `| a | b |` rows, `**term**`, `[text](Catalog.X/Help)`. Start with `## Назначение`, then one section for every form.
2. `help-document` builds the Word file: one table per object with its title, sections and text. In help that existed before the issue additions are yellow and removals struck through; new help has no marks. Pictures and formatting made in Word stay.
3. Move the text into the help and repeat `help-document` until every object matches. Text found only in the configuration is a direct edit: put it into the draft, never overwrite it.

With `ask` show the file together with the changes before delivery. `record -TaskItem help -TaskResult done` refuses while the two differ. The project may switch the document off with `help.document`.

## Comments and documents of the issue

The helper talks to the Mantis server itself: do not send files or long quotes through your own tools.

- At the start of work and before finishing run `comments`. Show the original request and the later requests separately. Read a long comment in full with `read_comments`. One comment with several requests closes only when all are done, and the answer names each.
- Answers go into the comment they belong to. Put them in one JSON file under `build/agent-artifacts/`: `{"replies":[{"comment":7,"read":"<value>","status":"Закрыто","answer":"…"}],"notRequests":[{"comment":8,"read":"<value>"}]}`. Statuses: `В работе`, `Ждёт уточнения`, `Ждёт согласования`, `Закрыто`. Write the answer in one or two short sentences: the helper puts it above the unchanged text as one coloured line with the date and the employee, the way people do it. Yellow is done, blue in progress, pink waits for an answer. Green and orange belong to people: a green «решено» is an acceptance, any other new line of a person opens the request again. A changed comment is refused: read it again. A question (`Ждёт …`) goes into one new comment, because Mantis sends no mail about an edited one; its own comment only gets a mark with the number.
- The issue holds one set of documents. Before preparing a next revision run `documents` and continue those files, so that earlier work stays described. A file attached by a person becomes the base and is never deleted; ask the person to remove it. An old file that stays for a missing right is named in the comment and the report; `publish` again removes it once the right exists.
- A finished issue with a new request: `link` it again, `reopen`, then work as usual.
- `TASK_MANTIS_UNAVAILABLE` keeps everything confirmed; repeat the same command. Only when the project has no server address do the step with the Mantis tools of your client and save its proof with `record`.

## Approvals

With `ask` stop at most twice: before delivery, and once before the external records with all articles and answers together. With `auto` decide yourself. The knowledge base tool keeps its own confirmation of a page; `auto` does not waive it.

| The user says | Meaning |
|---|---|
| “заверши сам”, “без моего утверждения”, “меня не спрашивай” | `start` with all three approvals `auto`; tests still run |
| “статью покажи”, “изменения покажи” | `ask` for the named part |
| “как есть”, “без тестов” | the as-is route of the transfer; approvals do not change |
| “без проверок”, unclear whether tests or approval | one clarifying question |

`auto` still stops for: a failed or missing check without “как есть”; a change you cannot explain by the task; conflicting requirements, a foreign capture or a refused merge; a missing issue; an article edit that removes or changes text outside the task; a missing knowledge base token or right. Ask once and continue independent items.

## Results

`done` needs proof: a link, an identifier, a commit. `not-applicable` needs a reason. `skipped` needs the user's words. `pending` reopens an item. The record is a memo, not evidence: after an interruption compare Mantis, the knowledge base and the repository first and write only what is missing. The task closes by itself when no required item is left; the next task in this branch then needs its own issue.
