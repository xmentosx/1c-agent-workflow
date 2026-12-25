---
name: itl-publish-change-to-mantis
description: Run itl-document-change when needed and publish its Russian Markdown and DOCX result to the Mantis task for the current development. Use only on an explicit request to document and attach development results to Mantis.
metadata:
  short-description: Document a change and attach the result to Mantis
---

# ITL documentation publication to Mantis

Run this skill only after an explicit request. It performs the documentation
handoff and the external Mantis write. It does not commit the generated documents.
A whole task ends with `/itl-finish`, which includes this publication.

## Resolve the Mantis task

- Use an explicitly supplied `issue_id` when available, otherwise the issue linked
  to the branch: `task-completion -TaskCompletionStep status` names it.
- Without one, search the conversation and the project context for a reliable
  relation: the change name, OpenSpec identifiers, commit subjects, known task links.
  If several candidates remain, ask the user to choose. If none is reliable, keep
  the local package and stop without writing to Mantis.
- Read the selected ticket, then link it with
  `task-completion -TaskCompletionStep link -TaskIssue <number> -TaskTitle "<title>"`.
  If the branch already works on another issue, ask before changing the link.

## Prepare the documents

- An issue has one set of documents. Run `task-completion -TaskCompletionStep documents`
  first: the next revision continues the files in force.
- If the user supplied a valid `document-set.json`, use that package. Otherwise run
  `itl-document-change` in the same task.
- If the scope contains several semantic change groups, show them and let the user
  choose before generating the package.

## Publish the set

Run `task-completion -TaskCompletionStep publish -TaskFile <document-set.json>
-TaskText "<what changed>"`. The helper checks the package against its manifest,
attaches the new files to the issue, compares them, removes the files they replace
and updates the one comment about the set. The help document of the task joins the
set by itself. Do not send files through `execute_write` yourself and do not route
them through `workflow_feedback`.

- After an interruption repeat the same command: it continues and creates no duplicate.
- On `TASK_DOCUMENTS_CHANGED` somebody published another revision. Run `documents`,
  move the new work into those files and publish again.
- A file attached by a person is never deleted. Name it to the user.
- If an old file stays because a right is missing, report the right and that the new
  revision is already in force.

## Failure and cleanup

- If Mantis is unavailable, writing is disabled, permissions are insufficient, or the
  file policy rejects an attachment, keep the local package and report the exact
  reason. Do not claim that publication happened.
- After a confirmed publication write the common completion receipt and run the
  existing `clean-artifacts` action for disposable files.

Return the Mantis ticket link, the revision, the comment identifier, files that
stayed, and any remaining local artifact path.

For names, order of the replacement and the limits of deletion, read
[the Mantis publication contract](references/mantis-publication.md).
