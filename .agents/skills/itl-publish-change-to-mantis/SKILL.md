---
name: itl-publish-change-to-mantis
description: Run itl-document-change when needed and publish its Russian Markdown and DOCX result to the Mantis task for the current development. Use only on an explicit request to document and attach development results to Mantis.
metadata:
  short-description: Document a change and attach the result to Mantis
---

# ITL documentation publication to Mantis

Run this skill only after an explicit request. It performs the documentation
handoff and the external Mantis write. It does not commit the generated documents.

## Prepare the documents

- If the user supplied a valid `document-set.json`, verify its files and hashes,
  then use that package.
- Otherwise run `itl-document-change` in the same task and keep its task directory
  until the Mantis write is confirmed.
- If the scope contains several semantic change groups, show the groups and let
  the user choose selected groups or all groups before generating the package.
- Do not publish a package whose DOCX is missing, invalid, unreadable, or whose
  manifest hashes do not match the files.

## Resolve the Mantis task

- Use an explicitly supplied `issue_id` when available.
- Without one, search the current conversation and available project context for
  a reliable relation. Use the change name, OpenSpec identifiers, branch name,
  commit subjects, existing Mantis references, and known task links.
- If one candidate is clearly related, present the candidate and use it for the
  requested publication. If several candidates remain, show them and ask the
  user to choose one or more. If no reliable candidate exists, retain the local
  package and stop without writing to Mantis.
- Read the selected ticket before writing. Do not infer authorization, project,
  privacy, or file limits from a cached result.

## Publish one new comment

Use the Mantis MCP tools `read_ticket`, `mantis_metadata`, `execute_write`, and
`write_operation` as needed. This is an ordinary development publication, not a
workflow defect report. Do not route it through `workflow_feedback`.

Create one new comment with both files in the same `add_comment` step

- `implementation.md` as Markdown
- `user-guide.docx` as an Office Open XML document

The comment should contain a short Russian summary, the selected scope, baseline,
current commit or working-tree identity, verification statuses, known gaps, and
the document names. Do not paste the full documents into the comment.

Use a stable `operation_id` derived from the selected issue, the package identity,
and the document-set hash. It must contain only letters, digits, `_`, and `-`.
Prepare and execute the exact write operation through the MCP contract. If the
response is interrupted or unknown, inspect the operation journal and retry with
the same `operation_id`. Never repost an unknown step with a new operation ID.

The publication is successful only after the operation journal and a fresh ticket
read prove that the new comment and both attachments exist. Record the comment
and attachment identifiers in the local publication receipt.

## Failure and cleanup

- If Mantis is unavailable, writing is disabled, permissions are insufficient, or
  the file policy rejects an attachment, keep the local package and report the
  exact pending reason. Do not claim that publication happened.
- If the operation outcome is unknown, reconcile it before any new write.
- Do not delete the package until publication is confirmed or the user explicitly
  abandons it. Then write the common completion receipt and run the existing
  `clean-artifacts` action for disposable files.

Return the Mantis ticket link or identifier, the new comment identifier, the
publication receipt, the document hashes, and any remaining local artifact path.

For the exact comment shape and retry rules, read
[the Mantis publication contract](references/mantis-publication.md).
