---
name: itl-document-change
description: Prepare a Russian technical implementation document in Markdown and an analyst-facing user document in DOCX for explicitly selected development changes. Use only when the developer explicitly asks to document the current development or prepare a Mantis publication package.
metadata:
  short-description: Prepare technical and analyst documents for a development change
---

# ITL change documentation

Run this skill only after an explicit request. It does not run automatically after
development work and it does not write to Mantis.

## Select the scope

- If the user gives an explicit change, commit range, OpenSpec change, or set of
  paths, use that scope and record it in the result.
- Otherwise, from the current development worktree run the read-only scope helper.

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\run-itl-command.ps1 -- -Action get-review-scope -ReviewPurpose self
```

- Treat the helper's scope as the source for work after the latest branch reset.
  Include committed, staged, unstaged, and untracked change paths that belong to
  the selected change. Do not include work from before that reset.
- Group the candidates by semantic change. If several groups are present, show
  them and ask whether to document selected groups or all groups. Do not silently
  choose a subset.
- Preserve unrelated user changes. A failed or unavailable scope lookup is not a
  reason to guess a baseline. Explain the limitation and ask for an explicit scope.

## Gather evidence

Read only the selected change and the minimum evidence needed to explain it.

- Use current code, metadata, tests, OpenSpec artifacts, and available verification
  results to establish facts.
- When the installed project has product documentation, follow `product-docs`
  before broad repository traversal for product intent, terminology, workflows,
  permissions, and acceptance context. Record relevant sources and conflicts.
- Separate implementation facts, intended behavior, verified behavior, and open
  questions. Never turn a proposed design or an unrun test into a completed fact.
- Redact credentials, tokens, customer data, private logs, and unnecessary local
  paths. Keep only paths and identifiers that help the analyst reproduce the work.

## Produce the package

Use a task-specific directory under `build/agent-artifacts/<task-id>/`. Produce
exactly these handoff files unless a failure requires additional evidence files.

- `implementation.md` in Russian
- `user-guide.docx` in Russian
- `document-set.json` with the scope, baseline, commit or working-tree identity,
  verification statuses, known gaps, file names, byte sizes, and SHA-256 hashes

The documents are temporary publication artifacts. Do not add them to Git and do
not place them in the repository's tracked documentation directories.

A Mantis issue keeps one set of documents for all its work. When the branch is
linked to an issue, first run `task-completion -TaskCompletionStep documents` and
continue the files it reports; describe the new work without dropping the earlier.

The Markdown document must cover the technical decisions, architecture,
responsibility boundaries, changed objects, invariants, state transitions,
compatibility or migration concerns, error handling, tests, verification evidence,
known limitations, and links to the relevant OpenSpec or ADR artifacts.

The DOCX document must explain the user-visible behavior for an analyst. Include
preconditions, roles or permissions, step-by-step scenarios, expected results,
variants, negative and boundary cases, unchanged behavior, recommended checks,
known gaps, and the implementation or verification status. Describe internal
details only when they change observable behavior.

Use these status labels when useful

- `реализовано`
- `проверено`
- `не проверено`
- `ограничение`
- `вопрос к проверке`

The DOCX must be a valid Office Open XML document and preserve Russian text. If a
DOCX producer is unavailable or the result cannot be opened and inspected, stop
before publication and report the local package path.

## Finish

Return the absolute task directory, the manifest path, the selected scope, and a
short summary of both documents. Keep the package available for
`itl-publish-change-to-mantis` until that skill confirms publication. After a
confirmed terminal result, use the common artifact completion protocol before
removing disposable files.

For the document headings and manifest fields, read
[the document contract](references/document-contract.md).
