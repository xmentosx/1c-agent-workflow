# Mantis publication contract

`task-completion -TaskCompletionStep publish` owns this contract. Read it to explain a
result or an error, not to repeat the steps by hand.

## Files

Files belong to the issue, not to a comment, because only then they can be replaced.

| Document | Source | Name in the issue |
|---|---|---|
| Technical | `implementation.md` | `Результат - Техническое описание <issue>, редакция <n>.md` |
| User | `user-guide.docx` | `Результат - Описание для пользователя <issue>, редакция <n>.docx` |
| Help | `Справка.docx` of the task | `Результат - Справка <issue>, редакция <n>.docx` |

The prefix separates results from the files of the request. An unchanged document keeps its file and number.

## Order

1. Check that the revision in the issue is the one the new files were built from.
2. Attach the new file and compare its content.
3. Remove the file it replaces.
4. Update the one comment `документы по обращению <issue>, редакция <n>`; text that people added around it stays.

At least one complete file exists at every moment. Every write has an `operation_id`
derived from its content, so a repeated command finishes the rest.

## What is deleted

Only a file that the Mantis server attached itself, that has not changed since, and
that has a confirmed newer replacement. The server action is `delete_file`; it needs
`allow_delete_own_attachments` or the level `delete_attachments_threshold` in Mantis.
An older server does not know the action: then both files stay, and the comment lists
the old one as obsolete.
