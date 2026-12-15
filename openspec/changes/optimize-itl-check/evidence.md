# Pilot evidence

## Setup and first observations

The installed command used the isolated vatest file infobase, the existing six acceptance suites, three YAxUnit groups and editor-intensity obligation. Each edit appends a comment to one existing file. Checks run without diagnostic filters. A completed change record is checked separately from command exit. Times below are run totals, excluding registration, completion, repairs and warm-up. Profiling times overlap and must not be added.

| Workload | Profiled baseline | Git ls-files calls | Git ls-files seconds | Observed work |
| --- | ---: | ---: | ---: | --- |
| Unchanged | 647.720 s | 50 | 464.1 | Both runners reused |
| Publication feature | 1036.061 s | 52 | 468.5 | Publication scenario and 94 unit tests |
| Unit module | 1003.178 s | 59 | 444.0 | Test extension update and 94 unit tests |
| Product module | 3075.729 s | 56 | 571.5 | One file loaded, 94 unit tests and four Vanessa scenarios, one-off due |

Baseline runtime revision `447aebfe` includes progress after completed Git scans. Two earlier attempts hit the existing stale-status watchdog and are excluded. The initial production case stopped at source integrity because the r64 configuration validator rejected WebSocketClient and ExternalDataSource. A local controlled-fork fixture at `678192c` passes the same validation, rejects a misspelled type and passed the fork qualification. It is scoped to the pilot and is not a new workflow dependency.

In the unchanged run, four state assessments accounted for 391.8 s inclusive. The report alone repeated 96.7 s of assessment. There were 42 working tree scans and 569 Git tree listings. In the feature run three extension probes accounted for 89.9 s. These results prioritize live tree collection and component eligibility. They do not establish that observations across a runner or an installation can be shared.

The product command used the same executable baseline (documentation-only revision `edb2a19b`). Designer took about 21 minutes and Enterprise auto-update about 8 minutes by console timestamps. The stage called stop-owned-runtime includes the latter operation. The command ended partial because the previous one-off was bound to the old loaded identity. Its time alone does not measure completed acceptance. The new editor-intensity observation passed (one case, 869.528 s for the separate diagnostic command). The original change was then accepted with no remaining criteria.

## Repeated workload

The local candidate `49a45f27` ran on the same branch and file database. The warm-up restored all three original files, loaded the configuration and executed all six scenarios and 94 unit tests in 2149.186 s before renewing the one-off. Each row then repeated the same single change in order. The feature was ОбменСУСО_Публикация. The unit test and product module were ОМ_упо_ОбменСУСОКлиентСервер and упо_ОбменСУСОКлиентСервер.

| Workload | Candidate | Reduction | ls-files calls | ls-files seconds | Observed work |
| --- | ---: | ---: | ---: | ---: | --- |
| Unchanged | 278.019 s | 57.1% | 17 | 182.1 | Both runners reused |
| Publication feature | 519.627 s | 49.8% | 19 | 174.8 | Publication only, YAxUnit reused |
| Unit module | 624.412 s | 37.8% | 22 | 178.2 | Updated tests, 94 passed, Vanessa reused |
| Product module | 1872.459 s | 39.1% | 22 | 214.6 | One file loaded, 94 passed and the same four scenarios, one-off due |

The product commands on both revisions selected discard, editor-e2e, editor-publish and status. Both required a new editor-intensity proof on the newly loaded base. The separate diagnostic command took 398.888 s on the candidate. Their combined command totals were 3945.257 s and 2271.347 s. All four change records on both revisions were explicitly accepted. The controller's completion time is outside those totals.

One run per cell on a shared Windows host is a paired observation. The product case includes a large independent speed difference in 1C. Designer running plus wait went from 1260.295 s to 895.642 s. Enterprise auto-update went from approximately 485 to 207 s. About 643 s of the 1203 s reduction therefore coincided with faster platform work. The patch makes no promise about load speed.

On unchanged input the state assessment count fell from four to two. The final reporting stage fell from 198.897 to 48.067 s and Git tree listings from 569 to 22. The 120, 420 and 360 second engineering targets were missed. The remaining full-directory walks are still expensive. The three live tooling probes on a feature change took 86.3 s on the candidate. Vanessa uses the project test extension, the target VAExtension and the service client_mcp. These observations concern different targets or are separated by readiness and installation work. The existing per-base guard and readiness checks remain authoritative. Further savings need separate evidence for a safe way to reduce live enumeration or probe cost.

Local evidence under the pilot task directory consists of run logs, per-run aggregate JSON, command log paths, plan and acceptance records. The failed source-integrity attempt, watchdog interruptions, setup, repair and filtered diagnostics are excluded from the four command rows.

## Restore and regression checks

The SHA-256 values of the three restored files matched the original byte copies. Restoration used the checked load, reloaded the test extension, passed 94 tests and four due scenarios, and renewed the editor-intensity observation. Its change record was accepted with no remaining criteria. This later load took 3648.140 s plus a separate 868.684 s one-off command under different machine load. The variability is material even within the candidate.

The extra no-load exercise explicitly named all components and the tests/features directory. It executed 94 unit tests and six scenarios with a clean event-log result in 1311.356 s. The configuration was already current. This diagnostic measurement missed 720 s and has no paired time on the old version. A directory-filtered run cannot qualify ordinary completion.

Regression coverage includes a real Git worktree with Unicode and spaces, ignored and ordinary new load files, real JUnit and Git feature changes, shared libraries, overlapping unit ownership, incomplete classification, artifact tampering, tool generation drift, named requests, partial results, repair and a mutation between selection and final assessment. The focused six-file batch passed 136 tests. A second overlapping batch covering the final event-log binding, tooling and diagnostics passed 266. The final package uses the same measured executable files and restores the normal r64 dependency through the selection owner. The validator candidate is local to this experiment. A future configuration reload against unmodified r64 can encounter the original validation failure again.

## Checked load on vatest, analysed 2026-12-13

Reconstructed from four 2026-12-12 compact runs on the same file infobase.
All four partial lists identify the same single production BSL module.
Only the first two rows are product-only trials. The other runs restored
additional inputs and loaded the tests extension later. Only the initial
configuration sequence appears below. Times in seconds.

| Run suffix | Editable load to check | Check to apply | Apply to loaded | Enterprise to report | EPF result |
| --- | ---: | ---: | ---: | ---: | --- |
| 145233-425-24bd5d2e | 57.469 | 1155.005 | 52.752 | 485.239 | НеТребуется, title set |
| 173341-863-1d9f4579 | 48.116 | 803.813 | 48.703 | 207.337 | НеТребуется, unchanged |
| 161512-140-ae9fe484 | 45.353 | 820.188 | 59.743 | 166.414 | НеТребуется, unchanged |
| 181637-424-69bd85a9 | 43.745 | 1122.824 | 101.587 | 452.921 | НеТребуется, unchanged |

Use command timestamps through the next command or the indicated marker.
These include orchestration, source checks and release waits. The interval
from designer-running to designer-wait for /CheckModules alone was 1147.135
and 795.801 s in the product trials. The longest Invoke-Designer sample in
each of the four profiles matches the corresponding check interval to within
0.5 s. Native logs report syntax success and a successful update, without
an explicit restructuring message. The logs cannot prove the absence of
internal storage work. The apply interval rules it out as the main delay.

The Enterprise interval starts at /Execute and ends at the auto-update log
report. The stop-owned-runtime stage label persists across this work.
All four schema 2 receipts match their invocation IDs. In the product runs
they were written 62.028 and 43.757 s before the report. That tail includes
shutdown, release confirmation and subsequent workflow work. A receipt
alone cannot authorize the next operation while processes are still active.

### Decision

- The syntax check accounts for 91.3% and 89.2% of the product Designer
  intervals. The installed 8.3.27.2342 Designer help (1cv8_ru.hbk,
  CheckModules) lists modes and extension selectors, with no BSL file
  selector. Preserve ThinClient, Server and ExternalConnection. Removing
  a mode can hide failures behind conditional compilation or in callers.
- LoadConfigFromFiles already uses -listFile and -partial. LoadConfigFiles
  -Module targets a different export contract and still needs validation.
  Even eliminating all pre-check time would save at most 57.5 and 48.2 s.
  A resident Designer would require evidence of equivalent diagnostics,
  process release and recovery. The existing Vanessa agent manages safe
  mode and provides no such checked-load contract. The pilot installation
  has no ibcmd in the platform bin directory or on PATH. No equivalent
  check or rollback was demonstrated through that route.
- Keep the separate editable load, source identity check, native verdict
  and UpdateDBCfg. Combining load and apply would bypass validation before
  mutation. RollbackCfg can restore the editable configuration before a
  successful apply. It cannot undo a completed database update.
- The auto-update EPF calls the application update routine, records the
  update legitimacy acknowledgement and handles the application title.
  A code-only delta cannot predict that outcome. Keep the fresh per-run
  result, title check and owned-process release. Do not reuse prior proof.
- Use opt-in command samples for future comparisons. No speedup or fresh
  live deployment is claimed for this instrumentation. If exploring earlier
  feedback, first measure a separate preflight on deliberate mode-specific
  errors and a broken caller. It cannot replace the final checked load.
