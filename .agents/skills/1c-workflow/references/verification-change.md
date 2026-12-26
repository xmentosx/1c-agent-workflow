# Current change verification

`ITL_VERIFICATION_MODEL=change` is the default for new and updated projects.
`cumulative` selects the previous catalog-wide assessment. Set it in the existing
project `.dev.env`; status reports the effective model. Switching starts no
runner and neither discards failures nor accepts pending task criteria.
`VERIFICATION_POLICY`, verification depth, UI/provider switches, named invocation
permission and repair budgets remain independent.

## Work first, record once

While working, do not write plans, receipts or tests. Two things come before the edit: reproduce a reported defect, and record the current results of an algorithm you optimize (`yaxunit-tests.md`). Repeat until the result is right:

1. Edit, then `update-dev-branch-base`. An unchanged source loads nothing.
2. Observe the changed result directly: form actions through `itl-vanessa-ui`, data or server code through ROCTUP. Use a saved test here only when it answers faster.

After the last edit, observe each changed result once more on the loaded infobase and save what you saw (form state, query result, screenshot with a structured value) in the ignored run directory. Then register the plan, run `/itl-check` and record all observations with one `complete-one-off-proof` file:

```json
{"results": [{
  "obligationId": "folder-result", "status": "passed",
  "actualResult": "The chosen folder contains the complete file",
  "providerId": "itl-vanessa-ui",
  "steps": [{"action": "Export to the chosen folder", "actual": "The file is there, size matches"}],
  "artifactPaths": [".agent-1c/runs/<run>/folder.json"]
}]}
```

No `begin-one-off-proof` and no `runToken` are needed: the helper compares the artifacts with the time of the last load. `VERIFICATION_ONE_OFF_OBSERVED_BEFORE_LOAD` means the infobase was loaded after that observation; repeat only it. An edit makes stale only the observations whose `inputPaths` it touches.

Decide about a new saved test last, when the behavior is settled. Keep one only when a named future edit can silently break the behavior and repeating the observation by hand costs more than maintaining the test: calculations, rights, posting and register movements, data exchange, a repeated defect. A form, a command, a message or a layout usually needs only the observation. Write that future edit into `retentionReason` of the new catalog entry: schema 1 on the suite or group, schema 2 on its obligation. `VERIFICATION_CHANGE_RETENTION_REASON_MISSING` lists new entries without it; when there is no such edit, delete the test and keep the observation. "Main user path" or "may change later" names no edit. Tests the user or an approved plan requires are kept; say so in the reason.

## Prepare one current plan

Short path:

1. Run `begin-verification-change` without a path. It returns the unaccepted delta and writes `draftPlanPath`. Its `checks` hold what runs anyway (`always`, unsettled, a changed test source), the one-off checks of a pending plan, and one proposed observation `observed-result` for every path nothing else checks. Name its expected result, or split it into one check per result with its own `inputPaths`. Every other retained suite or group covering a changed path is listed in `candidates` with its expected result and last time; `changedMethods` names the procedures you edited.
2. Edit the draft. Compare `changedMethods` with each candidate's expected result. Move to `checks` only a candidate whose result this edit can change, with a `reason` naming that result. Replace every path's `DRAFT:` reason and give it a sufficient check; add the task description and source (or `requirementPaths`) and every criterion.
3. Run `begin-verification-change -VerificationEvidencePath <draft>`, then the normal `/itl-check`, then `complete-verification-change`.

Retained coverage does not run by default. Covering a changed file is no reason to run a suite: a large module is covered by most suites, while one edit usually concerns one result. The helper runs the Vanessa suites and YAxUnit groups the plan names, plus `always` suites and suites or groups that failed or whose own test source changed. Each decision is yours and is shown in the check report.

- A suite or group in `checks` needs its own `reason` (`VERIFICATION_CHANGE_CHECK_REASON_MISSING`); "covers this file" or "just in case" is not one. One reason repeated for several is reported in `planWarnings`. A covering suite left out needs no decision; `notSelectedSuiteIds` and the check report list it.
- `retainedDispositions` `unaffected` stays for a suite that would otherwise run or whose passed criterion you keep. A plan that both runs and excludes a suite is refused (`VERIFICATION_CHANGE_SUITE_CONTRADICTORY`): keep one. Explicit diagnostic suites are never selected by a check; naming one is refused (`VERIFICATION_CHANGE_SUITE_INVALID`).
- YAxUnit runs the required groups in one session (`yaxunit-tests.md`) and keeps a result per group; without a required group it is not started.
- The base is the last accepted increment, else the last successful check, else the last observed run that recorded a receipt for every suite of its plan (even a failed one), else the branch start. Suites without a passed receipt there (`unsettledSuiteIds` in the preview) are required until they pass or the user attests them (`attest-verification-suites`, `verification-suite-selection.md`) and cannot be declared `unaffected` (`VERIFICATION_CHANGE_UNSETTLED_REQUIRED`); the same holds for a suite that failed in this change.
- The branch start and master input are the accepted base and run nothing by themselves. The draft marks branch paths master also changed (`draftMasterOverlapPaths`) and candidates whose area both master and the branch changed (`masterChangedItsArea`, `draftOverlapSuiteIds`); `systemCoveredPaths.importedPaths` lists all master input for implicit dependencies such as shared modules. You decide.
- A changed branch feature file selects its suite. The goal is working configuration behavior, not a working test: when this change does not need that suite's observation, declare it `unaffected` with your reason. Only an `always` suite cannot be excluded. A changed shared Vanessa support file, verification owner or pinned runtime is only reported in the check's selection reason: earlier accepted results stay valid, and the suites you select exercise the changed support. The catalog `always` policy is kept.
- When no runtime observation is needed (a comment, a message text), give the path a one-off check with `admissibleProof: ["loaded-target"]` and say why. The check's own load, Enterprise update and event-log evidence prove it; `begin-one-off-proof` is not used for it.
- A plan broader than the edit needs can be narrowed while the change is `pending`: remove the suite or group from `checks` and register the plan again; `removedCheckIds` lists what left. A failed suite or group stays required until it passes. To drop a one-off check the edit no longer needs, list it in `removedChecks` with `id` and `reason`; omission alone is refused (`VERIFICATION_CHANGE_CHECK_PENDING`). The reason is recorded and shown in the check report. A wrong observed result is a defect, not a reason, and a criterion of the dropped check needs another check or stays `pending`.
- No complete run is required before handing over the task. `complete-verification-change` returns `outdatedCoverage`: suites and groups whose area changed after their last pass, with the last suite time. Run only those whose result the later edits can change. It never blocks acceptance.
- A complete acceptance run only on the user's request: name every acceptance suite with that reason, and pass `-ExplicitVerificationComponent yaxunit` for all YAxUnit groups.

Read `draftHints` alongside the draft. It samples matching paths and effective
input patterns (including the test itself), changed features, expected results
and mandatory reasons. Consult the indicated catalog for full details. Counts
do not establish impact. In a shared module, changing save success handling
calls for the retained save test. For a separate rounding fix, leave that
test out and cover the calculation with the appropriate unit group. When the expected result concerns visible UI, obtain
a client observation even for a text change.

The rest of this section and the next one explain the record and how to choose checks for uncovered paths.

Use the existing helper action `begin-verification-change` without an evidence
path to inspect its accepted base, full unaccepted source delta and prior task
criteria. A new commit does not advance that base. Prepare the compact JSON in
the current ignored run directory, then invoke the same action with
`-VerificationEvidencePath <plan.json>`. This is a runtime record, not a new
planning document or a new user approval round.

For OpenSpec, reference the existing proposal/spec; include every AC, including
pending criteria. For a direct task, record its description and user-request
source in this same runtime record. Do not invent an OpenSpec change.

```json
{
  "taskId": "desktop-file-transfer",
  "requirementPaths": ["openspec/changes/desktop-file-transfer/proposal.md"],
  "checks": [{
    "id": "folder-result",
    "expectedResult": "The chosen folder contains the complete exported file",
    "inputPaths": ["src/cf/DataProcessors/Example/Forms/Export/Ext/**"],
    "admissibleProof": ["runtime-observation"]
  }],
  "paths": [{
    "path": "src/cf/DataProcessors/Example/Forms/Export/Ext/Module.bsl",
    "checkIds": ["folder-result"],
    "reason": "Check the changed folder selection, delivery and cancellation"
  }],
  "criteria": [
    {"id":"AC-01","expectedResult":"Files reach the chosen folder","decision":"check","checkIds":["folder-result"]},
    {"id":"AC-02","expectedResult":"Web delivery works","decision":"pending"}
  ],
  "retainedDispositions": []
}
```

Use actual project paths and the helper's exact path list, including deletions
and uncommitted edits. Each path needs a reason and sufficient current checks.
Paths the helper reports under `systemCoveredPaths` (unchanged imports from the
accepted master ancestor, workflow-owned verification code, a changed pinned
verification runtime in `.agent-1c/dependency-lock.json` and the platform's dump
cursor `ConfigDumpInfo.xml`) need no entry and
select nothing by themselves. A retained
group or suite also covers its own test modules or features.
Instead of creating a new observation, `checks` may reference an existing
acceptance `suiteId` or default-fast `groupId` with your `reason`; use its existing obligation id in `checkIds`. A named explicit diagnostic run can supply a current one-off JUnit receipt; diagnostic status alone does not close acceptance.

After an edit within the recorded plan, `check-dev-branch` repeats this same
registration itself, line-ending repair included, only when the tree alone
changed: the plan, requirements, assessor and target are unchanged, the
unaccepted delta has exactly the plan's `paths`, and the change is still
`pending`. It prints the rebound tree and the repaired files. A new or vanished
path, an edited plan or requirement, a changed assessor or an own edit after
acceptance still stops with `VERIFICATION_CHANGE_STALE`; update the plan and
repeat `begin-verification-change` as before.

After a refresh brought master input into an accepted change, `/itl-check`
carries the accepted result itself; write no new plan. It requires that the
branch's own edits are the same and that every incoming path inside an object of
the branch is covered by an accepted check. A check runs again only when its
declared inputs changed. The load, the database update and the event log are
always checked. The output lists carried and repeated checks; then run
`complete-verification-change`. `Accepted checks are not carried: <reason>` means
the ordinary plan is needed. Declare as inputs the shared modules a check really
depends on: an undeclared dependency does not repeat it. A result accepted before
this package version records no master commit and needs one ordinary plan.

The agent owns semantic sufficiency and impact analysis. In this same plan,
choose the least costly sufficient combination of existing or new checks for
the changed decisions, invariants and material interaction risks. Each added
check must close an identified gap; do not duplicate a boundary matrix within
or across unit, integration and UI layers without a distinct risk. Cost includes
fixture preparation, tool interaction, execution and result analysis. It selects
the method and informs test retention; it never makes incomplete proof sufficient
or waives approved criteria and independently required checks.

Keep optional release trials (clean install, upgrade, client matrix or load)
outside the ordinary check. Use separately selectable explicit suites for
these trials. If upgrade is an acceptance criterion, verify migration from
the specified earlier version or leave that criterion pending. A clean
install cannot establish migration.

After registering a plan, inspect `declaredVanessaScope` when available.
`lastRecordedSecondsSum` adds the last known feature times by title for
files named by checks or run decisions. It excludes setup and unknowns.
Actual runtime also depends on mandatory additions and reuse.
`unknownDurationFiles` counts missing measurements. For uncertain
optional work start with a small representative case. Explain the risk,
observed cost and next step before a costly expansion. Offer the available
result under the current export policy. Never credit unrun explicit suites.

Group cases by an established shared processing path. Exercise its common
mechanism with representative cases; check the remaining cases for differing
transformations, constraints and side effects. Repeat a full cycle for a distinct
risk or requirement, not automatically for each field or variant. Account for
every required case; sharing one internal handler alone does not establish
equivalent paths.

Derive expected results from the agreed outcome and domain contract, not from
the chosen implementation. Preserve the material preconditions of the reported
defect or criterion. Observing an internal method proves only its contract,
unless the remaining path to the required outcome is also established. Separate
successes do not prove a combination of conditions whose interaction matters.
Cover combinations required by the defect, criterion or an identified dependency;
do not invent an exhaustive cross-product. Technical invariants remain useful
checks, but cannot alone establish the whole user outcome.

Missing controls need inspection of the actual form, not blind scenario rewrites.
Changing the interaction method must preserve those material conditions. A
product failure remains a failure; do not change the expected outcome to make
it pass. Unknown mutation outcomes and foreign sessions retain their existing
recovery rules. Decide whether to retain a test separately under
`verification-suite-selection.md`; no additional planning document is required.

## Execute and accept

Run the normal unfiltered `/itl-check` against the current branch copy.
"Unfiltered" means no feature, tag or module filter arguments, not every
suite: the registered plan sets the scope. The
existing runner, applicability, event-log and load checks stay authoritative.
If a selected observation needs Vanessa UI, finish the necessary client
preparation on the current loaded base before `begin-one-off-proof`. The
first [Vanessa UI](../../itl-vanessa-ui-mcp/SKILL.md) `call_tool` can initialize
the service infobase and change the target identity. Resolving a tool name
alone does not prepare the client. If initialization invalidates event-log
evidence, repeat the unfiltered check. Keep valid observations. After
`VERIFICATION_ONE_OFF_CONTEXT_CHANGED`, begin a new observation on the
current target, reconciling any earlier write before repeating an action.

For a selected one-off observation, perform the authorized check on the loaded
infobase, retain expected/actual evidence, then record it with
`complete-one-off-proof` as shown in [Work first, record once](#work-first-record-once).
`begin-one-off-proof` stays for a run that must be pinned before it starts.
No `.feature` is required for an admissible runtime observation; do not convert
and rerun a sufficient observation merely to obtain a saved test file.
Declare a one-off check only with a concrete way to perform it in this session;
for managed-form UI that is the attached `itl-vanessa-ui` form actions (observe,
act, verify). Do not offer an unconfigured or unattached client as the route. A
`partial` result whose pending one-off checks the agent can perform is the next
step of the same task, not its final answer.

Before expanding a large runtime matrix, use the smallest suitable end-to-end
case to establish the required path, material preconditions and observability
of the result. If a test hook is needed, establish that it actually fires before
building further checks around it. Reuse adequate existing evidence; a successful
early check contributes to acceptance under the same evidence rules, rather than
becoming an additional mandatory run. Repeated setup or tool failures call for
reassessing the method, preserving the requirement and material conditions;
they do not justify weaker assertions or bypassing existing recovery rules.

Complete independent proofs as they become available. Failure of another check
does not discard them; reuse still requires the existing input, target and
artifact assessment. Preserve observations from an unfinished connected
scenario, but do not mark that scenario passed until its required outcome is
observed under consistent material conditions. After a repair, obtain the
missing or affected proof rather than manually repeating unaffected observations.

Finish with `complete-verification-change`. It validates current receipts and
records an immutable accepted increment. A changed input after planning stops
completion and keeps the previous accepted base. Update the same plan and
continue; successful unchanged observations need not be repeated.

Task acceptance is separate. A criterion is `check`, `pending`, or `unaffected`.
`unaffected` requires a passed criterion from an accepted increment and an impact
rationale; it cannot excuse missing or failed proof. Retained suite dispositions
likewise require existing passed evidence. Shared/runtime full-coverage reasons
and an existing `always` policy cannot be narrowed this way. General load readiness always checks the current
whole source; it does not turn every historical observation into a new run.

Status distinguishes current-change checks from whole-task acceptance. Pending
criteria prevent an ordinary complete-result claim; warn/block and explicit
unverified-result handling keep their original policy. Switching to cumulative
does not erase a task remainder recorded in change mode.

The updater writes the default once using its existing transaction and rollback.
An explicit cumulative choice survives subsequent updates. Historical raw
evidence is retained; migration neither reruns it nor declares it newly passed.

At first adoption, a valid catalog one-off may be `unaffected` with its exact
expected result and impact reason. Prepare the plan before loading the new
source: the old receipt must still pass the existing input/loaded-target/checker
and artifact assessment. Missing or stale historical proof stays pending. The
accepted snapshot carries that history; it does not become a current runner.

Check inputs must belong to the existing 1C/test envelope or bounded catalog
input scopes. Declare an external source scope through the existing catalog
before planning; an ignored/unsnapshotted file cannot establish current proof.
The helper pins the latest accepted tree locally, even before a commit. An
explicit branch reset retires the active task into history through its existing
owner; ordinary commits and task labels cannot do so.

## Portable identities and diagnostic runs

Proof input identities use the ordinal-v2 algorithm on Windows PowerShell 5.1
and PowerShell 7. Canonical string order is ordinal and culture independent.
Input-file identity deduplicates only exact normalized path strings; case-distinct
Git paths remain distinct. Obligation hashes retain declared duplicate entries.
Path matching, suite-id equality and scenario execution order retain their own
existing contracts; identity sorting does not redefine them.

Older receipts are not automatically accepted under the new algorithm/checker.
Keep their observations and artifacts. `begin-one-off-proof` preserves the exact
replaced receipt under `one-off/history/<id>-<sha256>.json`; it then creates a
current pending proof. Reassess the original observations against current inputs,
loaded target, checker and artifact bytes before completing it. Repeat only
observations whose material conditions cannot be established. A draft created
before the update must be begun again. Retained suites and component receipts
use their existing normal-check continuation when their checker is incompatible.
Current impact plans are renewed through `begin-verification-change`, preserving
pending criteria and the prior accepted base. Historical accepted records keep
their existing serialization and integrity checks.

A named feature or tag filter selects execution, while the configured feature
root defines the canonical verification scope and retained catalog. An auxiliary
contour keeps its own root. Diagnostic runs save `diagnostic-inputs.json` with
feature SHA-256, tag filter and loaded target; changing a feature during the run
prevents a passed result. Include this manifest alongside the JUnit file in a
one-off diagnostic proof's `artifactPaths`. Its bytes and referenced feature
content are checked during assessment. Diagnostic success alone cannot complete
ordinary retained coverage or pending task criteria.
A `-YAxUnitModule` diagnostic run saves the same manifest for its modules and
test-extension source; see `yaxunit-tests.md`.
