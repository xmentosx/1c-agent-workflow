# Workflow update recovery

Use `scripts/update-installed-workflow.ps1` from a clean compatible Git source
checkout, outside the installed project. The launcher delegates to the existing
`update-workflow` owner and its per-root operation lock. Never edit a transaction
receipt, reset the project, run an old installer over new client membership, or
delete the only before snapshot. No infobase load or test run is part of these
file/settings recovery operations.

## Optional rules packs

For an explicit selection run `update-workflow -AiRulesPacks zup-hr,data-exchange,1c-compatible`
with only the desired ids, or `-AiRulesPacks none` to turn them off. The source launcher
accepts the same option. Omission preserves project selection. ITL records the target
in the existing snapshot, plans files with the pinned installer and saves the
confirmed set in `aiRules.packs`. A busy root catches up on the next ordinary update.
Finish pending work without a new selection first. Preserve conflicting user files,
resolve the exact named contribution, then repeat the command. Do not edit the manifest.

## Long development-branch rollout

The parent helper publishes its PID-owned heartbeat throughout development-branch
rollout, including `workflow-update.resume-branches` when master is already current.
Silent synchronous preflight/post-copy work can exceed the generic 120-second
stale-status threshold without losing the parent's liveness signal. Each
`update-workflow-branch` child keeps the same heartbeat; a sidecar briefly held by
a reader is retried, and only its removal ends the signal. This heartbeat
does not assert task progress or extend the operation deadline; native stall
checks, helper-exit detection and the hard operation timeout remain authoritative.
Recovery still belongs to the preserved snapshot and the original update command.

A finished post-copy child does not finish the update. At `workflow-update.finalize`
the parent verifies the retained snapshot and every worktree under the same
heartbeat; only its own later terminal status is the result of the command.

After master, development worktrees run in parallel `update-workflow-branch`
helpers (`-MaxParallelWorkflowBranches`, default 3). Each child takes its own
branch lease with zero wait, reuses the master pass's verified machine inputs,
never prompts, and keeps its own run log and step timings; the parent prints
each branch's outcome, duration and log path. Children stop with the parent's
runner; each branch then recovers from its own receipt and snapshot.

Rollout saves its existing report after every classified root. An interrupted
report cannot establish aggregate completion. On restart, a branch with no pending
update can also prove completion from its retained terminal capsule: exact source
commit, HEAD, verified before backups, current owned bytes and required client
files must agree. This recovers older interrupted rollouts that did not save an
aggregate report, without copying package files or rewriting settings again.
A matching dependency pin alone remains insufficient. Changed completed bytes
stop for their existing reconciliation instead of being silently recopied.
Keep the original transaction scope; completed roots are inspected without
replaying installation, while unfinished roots retain their original owner.

## Legacy copy without receipt or backup

An old updater can copy a transactional package, remove its temporary backup,
then fail before the new post-copy owner because no transaction was created.
When the published r33 helper hands an ordinary update to the copied post-copy
owner, that owner runs the `legacy-status` checks itself against the parent's
clean source checkout and, if all pass, adopts the copy with the ordinary
branch rollout (`legacyCopyRecovery.scope = legacy-parent-handoff`). It stops
with `WORKFLOW_UPDATE_POST_COPY_RECEIPT_MISSING` and the refused check otherwise.
Do not commit that incomplete package or loop through its dirty installed updater.
Use a clean fixed source checkout and preserve the separate exact copied payload:

```powershell
powershell -ExecutionPolicy Bypass -File "<fixed-source>\scripts\update-installed-workflow.ps1" -ProjectRoot "<project>" -SourceRoot "<fixed-source>" -Recovery legacy-status -LegacySourceRoot "<copied-payload-source>"
```

The owner verifies pre-transaction HEAD, unstaged index, exact raw package bytes,
lock-only workflow fields and unknown untracked ownership. Review its ignored
`reportPath` and every path. Write a decision JSON containing that `reportPath`,
the returned `reportSha256` and `"decision":"adopt-observed-legacy-copy"`; then use
the same fixed-source launcher with `-Recovery legacy-copy -ReconciliationFile
<decision.json>`. Late HEAD/index/source/file edits require a fresh review.

Recovery captures a new snapshot of the **observed raw copy and current settings**;
historical pre-copy/ignored bytes and historical untracked absence are unknown.
It records that limited provenance, preserves the observed index and retirement
archive, and enters the existing post-copy/allowlisted commit transaction without
recopying payload bytes. A failure retains that transaction for the same explicit
source-side recovery command. Repeating a completed decision creates no
new commit. Recovery updates **master only**; development worktrees, infobases
and publication remain outside its scope. Inspect them separately before any
later normal update. A restore of this capsule returns observed recovery-start
bytes in an inverse commit; it cannot recreate the lost pre-incident Git state
or untrack files accepted by the reviewed package commit. Reload client context
after the owner reports completion.

## Completed update

`-Recovery status` lists retained completed snapshot ids and any pending root
phase. `-Recovery restore -SnapshotId <id>` returns the selected package and
owned settings in a workflow-only inverse commit. Original business bytes and
staging remain intact. The snapshot includes ignored dotenv, MCP ownership and
originally absent paths. Later HEAD, changed owned files or corrupted backup
proof stop before restoration. Interrupted restore and a lost commit
acknowledgement resume through the same command and root receipt. An unresolved
business merge needs its original compatible lifecycle recovery before backward
rollback; do not abort it as a package-update workaround.

CLI caches and external stores remain outside this return. Git local runtime
excludes keep the retained CLI cache and execution-generation file ignored even
after restoring an older tracked `.gitignore`. Reopen/reload the client context
after completion. Completed capsules remain ignored project runtime and contain
settings; do not commit or publish them. The current owner has no automatic
age cleanup for completed capsules.

## Ambiguous post-copy state

A hard interruption can leave `post-copy-running` with outputs that were written
after the last path-state checkpoint. A mismatch does not prove whether those
bytes came from the helper or from later user work. The normal command keeps the
guard strict and supplies this continuation:

1. Run `-Recovery status -SnapshotId <pending-id>` from the compatible source.
   It validates the recorded candidate, branch/HEAD, runtime scope and before
   backups, then preserves changed current files and available exact source
   candidates inside the pending snapshot. The bounded result gives `reportPath`
   and `reportSha256`; file contents, including settings, stay in ignored runtime.
2. Inspect every report path against its recorded phase and writer. A raw source
   file is not the rendered client/settings candidate. Reconstruct generated
   output from preserved before bytes and the recorded writer when needed.
   Genuine user/foreign edits remain blocked for semantic reconciliation; do not
   describe them as helper output merely to continue. Partial directory output
   also requires an owner-specific repair and fresh report.
3. Write a decision file for the reviewed paths:

   ```json
   {
     "schemaVersion": 1,
     "reportPath": "<absolute path returned by status>",
     "reportSha256": "<exact report hash>",
     "paths": [{
       "relativePath": "<report path>",
       "observedState": "<exact report hash/state>",
       "decision": "resume-confirmed-helper-output",
       "reason": "<concrete writer/content evidence>"
     }]
   }
   ```

   Use `resume-confirmed-helper-output` for interrupted installer output. For a
   path with `branchEvidence`, use `preserve-confirmed-branch-output` to retain
   the confirmed later branch context or catalog entries. Review all files of a
   catalog write together, including its ownership file. Evidence is computed
   only during recovery using the existing snapshot and local owner data.

   Cover exactly all changed paths, once each. Run `-Recovery reconcile
   -SnapshotId <pending-id> -ReconciliationFile <absolute decision path>`.
   It checks the unchanged report, receipt, source, HEAD, backups and every
   current owned path. A new edit refuses acknowledgement. It persists reviewed
   hashes and their audit; project files, HEAD and business staging do not change.
   If a rules update stopped before replacing its manifest, the next post-copy
   attempt can return a reviewed installer output to its saved pre-install
   bytes before normal placement. This requires an unchanged old manifest,
   an intact previously owned file and a byte match with an isolated render
   of the admitted pin. This extra render runs only for interrupted placements.
   User files, uncertain output and older receipts without explicit decisions
   grant no such permission. If the file changes or recovery itself stops,
   preserve the snapshot, request a fresh status report and review the new
   difference. Never mark a user edit as installer output to resume.
4. Repeat the update through a compatible source helper. The recorded exact
   candidate checkout must still exist, clean and unchanged. A newer clean source
   can supply the executing helper through `scripts/update-installed-workflow.ps1`;
   recovery records both identities and keeps the old package payload pinned.
   When a verified committed legacy payload predates the cutover entrypoint,
   the clean exact executor supplies its existing cutover owner without copying
   files into that payload. Snapshot, source and live-runtime checks still run;
   a missing entrypoint in a modern candidate remains an error.
   The existing post-copy owner continues, commits, retains terminal proof and
   reports branch rollout separately. `WORKFLOW_UPDATE_NEW_CANDIDATE_PENDING`
   means that recovery completed the old update: repeat the same source-side
   command to install the requested new package. The agent owns this repeat.
   A scoped update continues only with its recorded roots file (receipt
   `rolloutScope`, same sourceCommit); the new candidate's scope is rejected as
   `WORKFLOW_UPDATE_SCOPE_IDENTITY_MISMATCH` until this repeat. Use this route,
   not the old source, when the recorded candidate's helper is the defect.
   After a lost acknowledgement, inspect status and repeat the original update;
   do not treat a stale decision report as authority.

Before/current/source copies stay with the capsule after completion. Absolute
paths in the historical report refer to its original pending location; the
`*RelativePath` fields resolve from the report directory after retention too.
Copy/commit/rollback phases use their own existing recovery and cannot be
acknowledged through this file-only post-copy route.

At the master commit checkpoint, the original root snapshot still owns retired
rule files and tracked client config even if an interrupted writer already
advanced the current manifest. Commit uses its explicit recorded paths and
validated before backups, preserving foreign config text. Planned paths alone
never grant ownership of business changes; missing or changed before backups
retain the snapshot and require recovery of those exact bytes.

For a stopped development-branch package update, repeat `update-workflow` from
master. Its current owner verifies and completes the recorded old payload under
the same branch lease, then installs the requested new package. Both candidate
checkouts must remain clean and exact. Business staging, a pending merge and its
original lifecycle record stay with their existing owner; repeat that original
business command separately after the package update.

When that branch post-copy failed because the candidate itself is defective,
`-Recovery abandon -SnapshotId <pending-id>` against the branch root returns the
uncommitted update instead of resuming it. It accepts only a development-branch
`post-copy-running`/`post-copy-failed` transaction at its recorded HEAD, without
owned staged paths, an unresolved merge or a bound local patch. Each path must
still match the recorded failed state or its rollback target. The target keeps
any later branch records approved through reconciliation and restores the package
contribution from the saved before state. Drift stops before the first write.
The candidate checkout is not needed. The
snapshot is renamed to `itl-workflow-update-abandoned-<id>` as evidence; repeating
the command is a no-op. Master and committed updates keep `restore`.

A sealed temporary branch patch is retired through the existing patch owner
only for a confirmed package replacement. Its paths must cover every workflow
write conflict; the branch lease revalidates the plan before any write. Foreign
edits remain blocked. Before package copying succeeds, failure restores the
patch; after copying, the preserved patch archive and update snapshot own the
continuation. Unrelated business bytes and staging are retained.
The branch update receipt binds the retiring patch's exact receipt before
copying; Git state stays with the update owner's existing commit plan. After a
process interruption, that binding resumes the existing update transaction
without reapplying the old patch over new package
bytes. Retirement completes before the pending update snapshot is retained as
completed; changed receipts, sources or project bytes still require their
existing exact-state reconciliation.

For a stopped `fork-dev-branch`, repeat the original fork command from its source
branch. The fork owner retains its original business anchor and immutable base
snapshot. It accepts a replacement package only through the exact retained
completed-update chain and preserves target-branch settings and proven completed
restoration. Later source business changes do not replace the captured snapshot.

## User edit during legacy-file retirement

`WORKFLOW_UPDATE_LEGACY_RETIREMENT_CHANGED` means that a file captured as an
exact known legacy package file acquired user content during the update. Its
backup is not permission to commit that content. The operation preserves the
current file and index and refuses before acknowledging its retirement. A user
version in Git staging also counts, even if the working file is absent.

Use the pending snapshot's existing recovery status to inspect before/current
bytes. Preserve the user's text outside the owned path with an exact hash.
Resolve the file conflict by reconstructing the proven legacy writer's output
(absence), then obtain a fresh status report and acknowledge that reconstructed
output through the existing reconciliation procedure above. The decision must
explain the known before bytes, intended retirement and preserved user text;
never describe the custom text as helper output. Repeat the same update and
restore the preserved document as user-owned content after successful completion.
For an indexed user version, preserve its exact mode/blob/stage first. Resolve
only that named document's inputs to the proven original-before state, repeat
the same update and restore the user's indexed version afterward. Other staged
or unmerged entries stay unchanged. If a fresh report has no changed working
paths, repeat directly; do not manufacture a reconciliation decision. Do not
edit workflow state or receipts, discard user staging or relabel user output
to bypass the conflict.

If Ready already recorded absence and the user subsequently recreated the file,
preserve their text and restore that exact recorded absence before repeating the
same command. No reconciliation phase is widened. A lost acknowledgement after
the candidate commit instead uses its existing exact plan and index proof; it
does not require a legitimately retired file to remain in the old index.

## Client membership failure

Attach/detach snapshots cover client-surface and MCP ownership receipts plus all
client roots, including ZCode and MiMo Code. An ordinary failure restores those
files and the previous client set. When MCP preflight detects a user collision,
late edit or unconfirmed write, recovery preserves current MCP files and ownership
receipts instead of overwriting them with a snapshot. Other owned paths return to
their previous state. Review the reported conflict, then repeat the original
attach/detach command; completed MCP writes retain their ownership for that repeat.
