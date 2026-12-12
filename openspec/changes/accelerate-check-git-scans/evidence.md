# Pilot evidence

## Baseline

On 13 December 2026 in the isolated Windows vatest worktree, the instrumented baseline `bff2388d` accepted the unchanged plan. The unfiltered run took 214.876 seconds, reused both runner results and skipped the unchanged configuration load. The profile recorded the following 17 calls to git ls-files in order. Totals exclude planning and completion.

| # | Operation | ms |
| ---: | --- | ---: |
| 1 | Line-ending repair at entry | 7991 |
| 2 | Change-plan rebind assessment | 8022 |
| 3 | Assert current change | 7738 |
| 4 | Vanessa preflight selection | 8122 |
| 5 | Line-ending repair before update | 8499 |
| 6 | Load fingerprint before update | 6839 |
| 7 | Stale marking after update | 8210 |
| 8 | YAxUnit applicability during classification | 8512 |
| 9 | Configuration readiness in verification cycle | 6481 |
| 10 | Event-log fingerprint | 7434 |
| 11 | Cycle evidence fingerprint | 7993 |
| 12 | Cycle proof fingerprint | 7312 |
| 13 | Loaded source comparison during cycle assessment | 6788 |
| 14 | Independent cycle freshness check | 7853 |
| 15 | Final proof fingerprint after restoration | 7954 |
| 16 | Final loaded source comparison | 6372 |
| 17 | Independent final freshness check | 8216 |

Combined file enumeration took 130.336 seconds. Parent timings overlap. A previous run on the same package without the extra instrumentation measured 182.125 seconds in these scans, so elapsed time varies with host load.

## Query comparison

Git for Windows 2.54.0.1 used a separate index copied from vatest. Ordinary ls-files took 9.382 and 7.869 seconds. Porcelain with all untracked files, optional writes disabled and both FSMonitor and the untracked cache disabled took 2.886 and 2.105 seconds. All-file ls-files for the main configuration took 7.210 and 6.819 seconds versus 2.223 and 2.236 with traditional ignored enumeration. The separate index hash stayed unchanged. Earlier trials measured 9.500 seconds for a directory summary, 8.099 with the Windows filesystem cache disabled, 1.941 for warm cached normal status and 2.403 for full untracked status with the cache requested. The normal summary lacks leaf coverage. Those single trials do not establish a repeatable gain from a stateful solution.

The synthetic matrix compared 15 cases in both exclusion modes. All 30 untracked path sets matched. Two tracked sets differed when a staged edit was reversed on disk. The first candidate therefore retained the tracked diff for every read. The tests use exact path sets rather than elapsed-time assertions.

The smaller YAxUnit tree favored ls-files (80–125 ms versus 110–134 ms). The optimized query is limited to scopes including the main configuration. The mixed line-ending scope measured 2098–2115 ms with porcelain. The finished helper matched the original combined path sets in all 30 cases. With a warmed untracked cache and a directory timestamp restored after adding and removing a file, two independent reads found the file and the next saw its deletion. The temporary index and local Git configuration retained their hashes.

## Refinement

The initial candidate `39336eaf` passed adoption (94 unit tests and six scenarios) and accepted the unchanged check in 210.414 s. Its 17 status reads took 69.754 s, but Git diff rose from 29.118 to 59.515 s. Interleaved measurements on a separate index now showed 14.647–15.482 s per original untracked read, 3.829–3.931 s per HEAD diff and 4.417–4.701 s for status including submodules. These times motivated avoiding the redundant diff strictly on a proven empty status. Preserve it for any dirty result, warning or fallback.

## Final pilot and regression coverage

The final implementation at `39c71dce` passed a fresh adoption run in 918.944 s with the same six Vanessa scenarios and 94 YAxUnit tests. It used the existing r64 rules and required no configuration reload. The rows below describe subsequent ordinary checks in the same file infobase. Each change record was accepted separately. Elapsed times exclude the planning and acceptance commands.

| Workload | Run (s) | Broad scans | Broad scan time (s) | Git diff calls | Observed runners |
| --- | ---: | ---: | ---: | ---: | --- |
| Original unchanged | 214.876 | 17 | 130.336 | 37 | Both reused |
| Initial candidate unchanged | 210.414 | 17 | 69.754 | 37 | Both reused |
| Refined candidate unchanged | 164.862 | 17 | 73.328 | 22 | Both reused |
| Publication comment | 513.830 | 17 | 74.089 | 40 | One publication scenario, YAxUnit reused |
| Restore publication file | 400.944 | 17 | 51.752 | 26 | One publication scenario, YAxUnit reused |
| Refined candidate unchanged after restore | 105.853 | 17 | 48.310 | 22 | Both reused |

The two unchanged checks on the refined candidate were 23.3% and 50.7% shorter than the instrumented baseline. Only the second met the two-minute target. These are individual observations on a shared host, not a guaranteed improvement or a controlled estimate of host-independent speed. All 17 fresh observations remain. The reduced count of diffs comes from avoiding a redundant comparison in 15 proven clean HEAD reads. Both repair comparisons still ran. Each single-feature run also made two small ls-files calls outside the broad scope. Only a reversible comment changed. The restored file matched its original bytes and the worktree was clean.

The four focused suites passed 125 tests. A follow-up run passed all 21 cases in the affected suite after making the NUL check independent of culture-sensitive string comparisons. The final implementation matched both ordinary and load-inclusive path sets across the 30 synthetic comparisons. The regression checks cover dirty embedded repositories, a staged change reversed on disk, late additions, ignored subtrees, index isolation, unknown status, warnings, incomplete or malformed NUL streams, fallback failures, and the existing verification and repair flow.
