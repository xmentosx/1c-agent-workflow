# Design

## Context

The same caller can have a valid signature in one branch and an invalid one in another. Commands share an EDT workspace and diagnostics can lag behind file changes. Local syntax alone lacks the names of dependencies. A full checkout per user is unnecessary.

## Goals / Non-Goals

Supply early diagnostics without altering product bytes or the existing native verdict. No access to project paths on the server, no user-supplied CLI commands, no direct infobase operation and no weakening of the final gate.

## Decisions

- A single queue serializes the private CLI. Bound admission, request sizes, time, retention and process recovery. A process belongs to one administratively trusted domain. Caller and content identity scope reuse. Use unique immutable projects for distinct inputs. Only reuse exact completed observations. Dispose a generation together before reassigning workspaces. Avoid the experiment's injected BSL marker.
- The client selects source using the existing immutable tree delta. Restrict its destination by worktree-local user approval outside the checkout. Project only used interfaces and selected context. Compare candidate and previous code under matching context. Newly reported issues and unavailable inputs remain distinguishable.
- Return bounded, revision-bound diagnostics with originating tool and scope. No server reply can promote evidence. For an eligible intermediate iteration, actionable new syntax errors allow correction before load. The ordinary command remains available. Do not route final, repair, extension or production activity through this service.

## Risks / Trade-offs

An immutable project costs more than overwriting a module. It avoids stale in-place diagnostics and allows reuse by exact identity. Unsupported metadata, partial models, missing syntaxcheck and timeouts reduce diagnostic coverage. One worker limits throughput and shares a failure domain. The server owns no branch lifecycle state. Operator rollback disables the endpoint and removes the private session. A network pilot requires licensing confirmation, access controls and explicit deployment. The local canary uses synthetic inputs and authorized source copies.
