# Shared EDT diagnostics

This is an opt-in pilot for one trusted group on a private host. Developers do not need EDT. The component runs one CLI process at a time and serves one MCP tool, `validate_bsl`. It never launches Designer or Enterprise. A diagnostic result cannot qualify a branch for delivery. Only the normal workflow decides that.

## Before deployment

Confirm the applicable 1C:EDT terms for shared use, access to the code, client authentication, retention settings and TLS routing. The source change does not install a service, expose a LAN port or enable any projects. Run under a dedicated unprivileged account. Restrict its private root and logs to that account, outside repositories, shared directories and synchronized storage. Provide a separate instance for each trust boundary. Anyone with a valid token can submit code to the same process. Projects separate results and do not provide OS isolation.

Use an operator-provided Python 3.13 environment. Install `requirements.txt` there and use 1C:EDT 2026.1.0+324 with Russian diagnostics and platform support for 8.3.27. The trusted template is the repository's `tests/fixtures/gate-stand/cf` directory. Copy it alongside the server when running outside this checkout. Only its configuration root, language, role and a common module descriptor are used. No connection to a product repository is required.

## Local qualification and startup

The commands below assume the component directory, an activated service environment, an existing private directory, and the paths in the example variables.

```powershell
$cli = 'E:\1C\components\1c-edt-2026.1.0+324-x86_64\1cedtcli.exe'
$template = (Resolve-Path '..\..\tests\fixtures\gate-stand\cf').Path
$private = 'D:\ITL\EDT private'
python -B -X utf8 test_validation.py
python -B -X utf8 qualify.py --cli $cli --template $template --private-root $private --rounds 16
```

Qualification uses synthetic inputs with two credentials and four simultaneous clients on a random loopback port. It checks matching responses for conflicting signatures, bounded project reuse, recovery after the owned CLI exits and workspace cleanup. It requires the real SDK, CLI and template. Offline tests need only Python. Do not start a canary against a developer workspace.

Supply `ITL_EDT_KEYS` through the service account's secret manager as a comma-separated set of distinct random bearer tokens (at least 32 URL-safe characters each). Use one per authorized caller and revoke by rotating and restarting. The server removes the variable before starting EDT. No tokens belong in project files.

```powershell
python -B -X utf8 server.py --cli $cli --template $template --private-root $private --port 18761 --syntax-url http://127.0.0.1:22002/mcp
```

The example syntax URL assumes an approved co-located BslSyntaxChecker. A separately hosted endpoint requires HTTPS. Omit the option for EDT-only advisory operation. Only the changed module texts from both revisions go to syntaxcheck. The service expects the compact single-file response with completeness and counts. Schema drift, timeout, malformed output and unavailable engines produce incomplete coverage. This server does not modify existing MCP registrations or replace the standalone syntaxcheck contract.

Only loopback is bound. For approved LAN operation use a TLS-terminating reverse proxy on the same host, restrict clients, pass bearer headers, rewrite Host to the loopback backend, and disable request and response body logging. Do not expose the EDT workspace, remote procedure tools, shell commands or unrestricted filesystem paths. Firewall, TLS, per-user provisioning, crash recovery supervision and access audits belong to the operator.

## Client selection

The workflow helper reads `%LOCALAPPDATA%\ITL\edt-validation.json` only for an eligible intermediate check. Create it outside Git with access restricted to that Windows user. Use exact absolute worktree paths without a trailing separator. The token must match an operator-provisioned key. The following example is disabled.

```json
{
  "enabled": false,
  "roots": ["D:\\Git\\Проект 1С - разработка"],
  "url": "https://validation.example.invalid/mcp",
  "token": "replace-with-private-per-user-token"
}
```

Only `/itl-check -Fast` on an isolated configuration file branch uses the endpoint. Direct ordinary checks, final verification, repair, production preparation, full loads, extension loads and other worktrees remain unchanged. Set enabled to false or remove the file for immediate client rollback. The service has no repository access. Do not enable a directory that can be replaced with a different project by an untrusted party.

## Data flow and limits

The PowerShell client sends two saved revisions of changed existing modules, owner XML, form metadata and form XML where applicable, referenced metadata descriptors, and projected declarations from direct common-module calls. Treat all XML and defaults as potentially sensitive. Export declarations are inferred from conventional Russian or English BSL headers. Dynamic calls, global methods, implicit variables, indirect references, conditional exports, multiline defaults and complex metadata can remain unresolved. The flag for missing context reports observed gaps. It does not certify completeness. The helper does not enumerate every reverse caller. A changed public interface still requires impact analysis and ordinary verification.

Version 1 uses a string `package` and 32 lowercase hexadecimal characters in `request_id`. The string contains UTF-8 JSON with version, files (path, before, after), context (relative metadata and declaration paths to text) and incomplete. The digest covers this exact string, including the context. The client also rechecks local hashes and missing dependencies. Unrecognized or unsafe input falls back. Limits include 32 modules, 2 MiB per revision, 4 MiB current module total, 32 MiB scanned file budget, 512 context entries and 8 MiB serialized packet. There is no chunked large-module workaround.

The server checks independent immutable snapshots with the same selected dependency context. A fresh project name, a unique auxiliary module with a known unresolved call, a scoped TSV and read-back of imported BSL (excluding UTF-8 BOM and line-ending spelling) guard freshness. No synthetic statement is injected into submitted methods. These checks reduce staleness risk but do not formally prove that every EDT validator ran. Failed observations invalidate the CLI generation. Changed diagnostic multiplicities count even if an old message moved to a different line. Findings are capped at 24, five in the user-facing report. No received text is executed.

A new syntax error independently identified by both tools on the same module and line stops the intermediate load before database mutation. Fix it and repeat the same intermediate check, or run the ordinary unfiltered check for the platform verdict. Other messages are advisory. A missing reply, changed revision or failed service cannot replace platform proof. Existing checked-load rollback and final acceptance remain unchanged.

## Operations

A single FIFO admits eight waiting requests. EDT has a 75-second request budget including queue time, syntaxcheck has 20 seconds, and the helper bounds network waiting at 90 seconds. Disconnects cannot transfer ownership of a running CLI command. Cancelled waiting work is skipped. A running command may finish within its budget. The generation is closed on failure, shutdown or expiry (default 300 seconds, checked between operations). Only exact completed snapshots are reused within the same credential. A maximum of 12 projects is retained by default. Capacity evicts the least recently used private project via a scoped CLI deletion. The host can adjust `--projects` and `--lifetime`.

Private generation directories contain source, reports and potentially sensitive EDT logs or indexes until cleanup. Temporary XML and TSV are removed after extraction. Keep the parent on fast local storage with a quota. Failed cleanup disables the worker. Stop the service and verify process ownership and open handles before removing any abandoned private generation. A forced host termination may leave an orphan CLI or files. Never clean a live or unknown workspace. Resolve service problems before restarting. No permanent coordinator, elevated installer or automatic network rollout is included.
