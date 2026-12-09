# Dedicated Linux Docker host

This backend runs pinned native Code and Graph containers in a dedicated Linux
VM. Windows remains the owner of 1C Designer exports. Docker Engine and the
systemd timer run without a logged-in session. The Windows host installer and
its existing watchdog remain separate and unchanged.

For the shared native Cognee service, its container-local healthcheck, Portainer
status and the separately approved LAN setup, see [Cognee operations](COGNEE.ru.md).
Its diagnostic status does not widen Code/Graph watchdog recovery authority.

Runtime Compose files, credentials, sources, indexes and `host.config.json`
are local deployment data and must remain outside Git. Use this configuration:

```json
{
  "hostId": "dev-example",
  "composePath": "/opt/itl-mcp/compose.yml",
  "containers": ["itl-example-code", "itl-example-graph", "itl-example-neo4j"],
  "lockPath": "/var/lib/itl-mcp/maintenance.lock",
  "statusPath": "/var/lib/itl-mcp/watchdog-state.json"
}
```

Every Compose service must have an explicit allowlisted `container_name`, an
image pinned with `@sha256:...`, and label `itland.mcp.host=<hostId>`. Install
this directory as `/opt/itl-mcp/host` and the units under `/etc/systemd/system`;
then enable `itl-mcp-watchdog.timer`. Keep Compose and secret files readable
only by the administrator. Recovery validates all existing container identities
before starting or restarting any. It does not delete containers, volumes or
indexes. A failed Docker daemon may be restarted because the VM is dedicated.

The same owner serializes watchdog recovery and indexing. Run every indexing,
source replacement, intentional stop or other maintenance command with:

```sh
sudo python3 /opt/itl-mcp/host/watchdog.py --config /opt/itl-mcp/host.config.json --hold <command> <arguments>
```

The watchdog skips while that OS lock is held. Waiting maintenance is blocking;
cancel the waiting command normally to stop waiting. Process exit releases the
lock automatically; there is no stale lock-file deletion step. Timer recovery
is bounded by the service timeout and records state in `statusPath` and the
journal. Disable the timer before leaving containers intentionally stopped.
`healthy` means container liveness; initial acceptance separately requires MCP
initialization, tools, full index status and representative searches, including
after a Windows restart without user login.

## Nightly refresh

`windows_nightly.py` is the Windows scheduled-task entrypoint. The existing
Windows host export helper remains the Designer owner and inherits the exact
infobase execution guard. It exports one configuration and calls `refresh.py`
over SSH using a dedicated key and a pinned guest host key. The VM reads the
Windows export directory through a read-only SMB 3.1.1 share. The exact export
infobase guard remains held through refresh, so another authorized Designer
export cannot change that input. The export runs in a kill-on-close Windows
job, so the 8-hour export timeout ends PowerShell and every `1cv8.exe` it
started before the guard is released; that configuration is recorded as failed. Configurations run sequentially; failure
of one is recorded and does not prevent the next configuration from running.
Use a password-backed Task Scheduler principal with access to the repository
share for unattended exports. Enter that password locally during provisioning;
never put it in JSON, arguments or logs. `IgnoreNew` prevents overlapping task
instances. Set the same 02:00 schedule as the existing Windows host.

The deployment-only Windows config extends the normal host export config with
`rootPath`, `workflowPath`, `guardRoot`, `linuxHost`, `linuxUser`, `identityFile`,
`knownHostsFile`, `hostKeyAlias`, `sshPath`, and `timeoutSeconds`. On a host with the ITLand AI
Gateway Client, add `aiGatewayMaintenance` with `enabled`, `scriptPath` (the installed copy of
`ai-gateway-maintenance.ps1`) and optional `timeoutSeconds` (default 300): the nightly task refreshes
and restarts the gateway before the first export and records `aiGateway` in its state without
blocking indexing.
Each configuration keeps the canonical `sourcePath`, `mainConfigPath`, and
`dump` settings, including its own platform version and repository address.
Provision dedicated export infobases first. The default infobase root is
`<rootPath>/bases`. Set `basesRoot` to the absolute dedicated directory when the
infobases are on another volume. The nightly task verifies the resolved infobase
path against that root before taking the existing export guard. Use an SSD for
the active export when refresh duration matters.

Linux `refresh.config.json` contains `dataRoot`, `exportRoot`, `metadataGenerator`,
`timeoutSeconds`, `pollSeconds`, and `configurations`. Each configuration has
`configId`, `exportPath`, `sourcePath`, `metadataPath`, `codeContainer`, `graphContainer`,
`codeUrl`, and `graphUrl`. Sources must be under `<dataRoot>/sources`, metadata
under `<dataRoot>/metadata`. `exportPath` is under the read-only `exportRoot`
mount. Use a dedicated Windows account with read permission only for the
owned export directory, SMB encryption, a firewall rule scoped to the VM and
credentials readable only by the administrator. Configure an on-demand systemd
mount with explicit `iocharset=utf8` and the `nls_utf8` kernel module so Cyrillic
names round-trip correctly and the share works after restart without a user session. Minimal
Ubuntu VM images require the matching `linux-modules-extra` package; retain it
for future kernels through the `linux-image-generic` package. If mounting reports
missing UTF-8 support, install that package and remount the owned export share
before rerunning the same refresh. Create
`<dataRoot>/incoming` for temporary report generation; install `rsync` and the
pinned metadata report generator.

`refresh.py` consumes the watchdog's existing maintenance lease. It validates
the export paths and Designer revision records and generates the report before
stopping either MCP. A failed export or report does not replace the live source. Both
container identities are checked against the existing allowlist and host/config
labels. Only the selected Code and Graph services stop briefly while their bind
directories are synchronized with only changed files; they restart in a `finally` block. No
daily archive or full transfer is performed. Neo4j and index
volumes are preserved. Native startup updates changed input incrementally with
database reset disabled. The Designer-owned `ConfigDumpInfo.xml`, configuration
identity and report define refresh input; this avoids rereading all BSL over SMB
just to compute a second content hash. Revision checks detect input changing
during report generation or synchronization. Identical successful input is
skipped. Disabled optional
Graph lanes are allowed; failed required lanes, empty Code indexes, local
embedding fallback and an unhealthy remote provider fail acceptance.

For an effective Code `GENERATION_RETENTION_COUNT=1`, the same refresh owner
waits for former reader pins to release, then requests one native
`reindex(force=false)` pass against the unchanged deployed input. This lets
native GC collect the predecessor after the reader switched to the published
generation. The host deletes no generation itself and performs no extra restart.
The measured ERP unchanged pass on dev-karimov-new took 84 seconds, preserved
the published generation and released its 22 GiB predecessor. Other retention
settings keep the existing single pass. SSE heartbeat comments, empty ping
events and unrelated notifications do not complete a native status request;
the client requires the matching JSON-RPC response and never replays a tool call.

`codeRetention` in the existing refresh state records the source/publication
binding and request intent before dispatch. `--wait-existing` observes that
same pass, including after a lost reply; it does not send the request again.
Completion requires a newly observed native run and unchanged publication/input.
If the pass cannot be proved, preserve the original state and inspect/resume
it, or explicitly rerun the normal guarded task. Unexpected publication/input
changes and native/Graph errors remain failures. Native pins and unfinished work
remain protected.

The metadata generator's documented exit code 1 means completed with warnings;
other nonzero codes fail refresh, matching the Windows host owner. The report
and its diagnostics are retained, and missing or empty reports fail acceptance.

Windows writes `state/nightly-index-state.json` and UTF-8 logs under
`logs/nightly`. Linux writes `<dataRoot>/refresh-state/<configId>.json`, report
logs and full native Code/Graph status snapshots. A successful timestamp is
recorded only after both native indexing statuses complete. The Linux refresh
runs in the exact `itl-mcp-refresh-<configId>` systemd unit and survives a control-channel
disconnect. Windows `refreshRuntimeSeconds` defaults to twelve hours; the SSH
wait is at least that runtime plus two minutes. Align it with Linux
`timeoutSeconds` and a Windows task execution limit covering both configurations
and their exports. Large initial graphs can require a longer bounded budget.
The configured refresh
deadline also bounds source synchronization: a first full ERP export can exceed
10 GiB and must not inherit a short command timeout intended for small updates.
Stop the Windows task
to prevent further configuration work; stop that exact Linux unit to cancel its
active refresh. Process exit releases the corresponding lease. After a failure,
inspect these states and rerun the same task: a fresh
export and incremental native refresh provide the continuation, without manual
lock or state edits. Initial full indexing and a reboot/search acceptance remain
separate from registration of the schedule.

If only the wait must be extended during an initial full index, stop the exact
refresh monitor unit and relaunch `refresh.py` with `--wait-existing` under the
same maintenance lease and a longer configured deadline. This checks both
container owners and the deployed Designer/report fingerprint against the last
`index-code-and-graph` state. It resumes status polling without report generation,
source synchronization or container restarts, and records success only after
both native completion checks pass. Changed deployment or an ineligible state
refuses continuation without overwriting the prior record; rerun the normal
refresh in that case. Cancel and restart the Windows task and its exact pending
Linux unit when their original control-channel/runtime budgets are too short.
