# Shared EDT operational handoff, 18 December 2026

## Deployment

- Host: testserv02.itland.local, Jenkins node testserv02_s1.
- Install root: C:\ITL-EDT-Pilot.
- EDT 2026.1.0+324, Python 3.13, Java 17.
- Service package source commit: b2e5761f. Authentication is disabled by design. The current service package is deployed from the no-auth source tree.
- Service process runs as NT AUTHORITY\\SYSTEM and listens only on 127.0.0.1:18761.
- Jenkins build 51 passed 9 offline tests, 9 synthetic requests, four concurrent clients, two CLI sessions and restart recovery.

## Autostart and watchdog

- ITL-EDT-Pilot is enabled with `At system start up`, SYSTEM principal, guard.py, restart count 3 and one-minute restart interval.
- ITL-EDT-Pilot-Watchdog is enabled as SYSTEM with a five-minute schedule. It checks only loopback and starts the main task if the listener is absent. It writes a bounded status log.
- Jenkins build 80 confirmed both tasks and a listener. Do not treat the current process alone as proof after reboot. Verify the task trigger and listener.

## vatest route

- The backend listens only on 127.0.0.1:18761.
- `ITL-EDT-Pilot-Proxy` runs as SYSTEM and listens on 0.0.0.0:18762. It forwards HTTP to the loopback backend and rewrites the Host header, avoiding MCP's 421 Host validation response for the corporate DNS name.
- Firewall inbound rule allows TCP 18762 from any address on the corporate
  network profile. The server is an internal corporate host by deployment
  decision. The backend 18761 remains loopback-only.
- Workstation relay: 127.0.0.1:18762 -> 10.0.10.18:18762.
- Client file: `%LOCALAPPDATA%\ITL\edt-validation.json`.
- Client roots may be added per developer worktree. Client mode is advisory
  `/itl-check -Fast` only. Full `/itl-check`, native `/CheckModules`, separate
  `/CheckConfig` and tests remain mandatory.
- No bearer token is used. There is no token field in the client file and no authentication key is required.

## Registry

Published in the common registry as a separate server entry, not Code/Graph:

- Registry commit: `98312dd70f5d1a1aa06af43a7b1f49564d54e602`.
- Host: `testserv02`.
- Server id: `edt-validation`.
- Config id: `vatest`.
- URL: `http://testserv02.itland.local:18762/mcp`.
- Family: `edt-validation`, provider `remote`, scope `project`.
- Registry contains no token, password or local path.

The registry URL is an internal HTTP route. Access is limited by the corporate
network boundary. Publishing it does not make the endpoint public or TLS-protected.

Each user needs a local relay or direct route to `testserv02:18762` and a local
`edt-validation.json` with the user's worktree root.

## Recovery

1. Check ITL-EDT-Pilot and ITL-EDT-Pilot-Watchdog task state and triggers.
2. Check listener 127.0.0.1:18761 and owner SYSTEM.
3. Check the workstation relay and client configuration.
4. Run MCP initialize through the local relay.
5. Run `/itl-check -Fast` on isolated vatest.
6. Run the unfiltered final `/itl-check` before acceptance.

If guard.py reports non-empty private state, stop first and check for EDT processes and listeners. Remove only known abandoned `pilot-*` generations. Do not remove the whole private root blindly.
