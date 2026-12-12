# Verification plan

- Record scenario IDs, time and runner counts with the same branch, base, test library and policies. Start from known successful unfiltered evidence. Change only one material input per case. Check the actual selected set, load, JUnit and event log. Do not mix diagnostics with unfiltered qualification.
- Compare unchanged, one publication feature, one YAxUnit test module and one production BSL module. For the last two use a reversible comment in existing covered code. Keep the same assertions, state, topology and readiness. Restore the exact original bytes. Report full and incremental wall times separately.
- Engineering targets are 2 minutes unchanged, 7 minutes feature-only, 6 minutes unit-only and 12 minutes full without a load. Use results to refine estimates. A failed gate or unverified component is never a speedup.
- Regressions include missing or invalid receipts, product and test changes, checker and loaded identity drift, stale plans, failed test cases, explicit and filtered checks, partial status, non-ASCII paths and default profiling cost. Exercise an ordinary successful continuation after invalidation.
- Use the existing source gate and registration owner, without publication.
