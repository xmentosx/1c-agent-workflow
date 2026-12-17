# Mantis publication contract

## Comment shape

The write operation owns one existing issue and contains one step similar to

```json
{
  "action": "add_comment",
  "issue_id": 12345,
  "expected_version": "fresh-version-from-inspection",
  "fields": {
    "text": "Краткое резюме документации...",
    "files": [
      {
        "name": "implementation.md",
        "type": "text/markdown",
        "content": "base64..."
      },
      {
        "name": "user-guide.docx",
        "type": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "content": "base64..."
      }
    ]
  }
}
```

Use the exact field names and current metadata returned by the connected Mantis
server. The example is a shape guide, not permission evidence.

## Idempotency

Derive the operation ID from a stable normalized string such as
`itl-docs-<issue>-<manifest-hash-prefix>`. Persist the complete operation payload
locally before calling `execute_write`. On an interrupted call

1. call `write_operation` with `action=status`;
2. inspect the journaled steps;
3. reconcile an unknown step with `write_operation action=resolve` only when the
   server cannot prove the outcome;
4. repeat `execute_write` with the same operation ID and unchanged steps.

Never create a second comment merely because the first response was lost.

## Result proof

After the writer reports success, call `read_ticket` with fresh access and comments
enabled. Match the new comment by its operation signature, then match both file
names and sizes or hashes when the server exposes them. Store the resulting issue,
comment, operation, and attachment identifiers in the publication receipt.
