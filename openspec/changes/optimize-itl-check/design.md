# Design

## Context

The change-mode cycle assesses selected checks, then prepares a report and history. Each state lookup can materialize a dirty Git tree and traverse proof dependencies. Source, loaded target and evidence may change during an operation.

## Goals / Non-Goals

Reduce redundant work for ordinary checks. Keep filtered diagnostics separate from acceptance. Preserve failure, skip, repair, cancellation and user-report semantics. Do not retain live sessions, share process ownership or add an installed cache.

## Decisions

1. The check timing owner collects optional, bounded per-call aggregates in the current run. Attribute overlapping intervals separately. Never persist arguments, paths supplied by the user, source text or credentials in profile samples.
2. Within a stable read, derive repeated identities from the same immutable tree. Invalidate at mutations and phase boundaries. Keep a fresh final assessment following load restoration. Report and history consume that same result. Do not carry pre-run decisions across an edit.
3. The existing component receipt owner validates the complete target identity, checker, passed JUnit, artifact hashes and relevant inputs. Only the dedicated YAxUnit identity may exclude demonstrably unrelated Vanessa-only content. Unknown, changed shared inputs and explicit requests stay conservative. Preserve old receipt readability and downgrade safety.
4. Measure probe costs before combining requests. The existing guard owns every 1C launch. Do not reuse observations across installations, changed generation, target or independent processes.
5. The benchmark uses the current isolated vatest branch. Hold the product workload constant, restore only experiment edits, record cold and warm runs separately and keep the last unfiltered result current.

## Risks / Trade-offs

Cache lifetime, implicit dependencies, late writes, old receipts and stale diagnostics dominate the risk. Avoid time-to-live or branch-name-only keys. A measured saving does not justify unverified evidence. Revisit these decisions after profiling. Any wider runtime authority or installed migration needs a separate architecture checkpoint.

## Refinement after profiling

The unchanged baseline spent 464 of 648 seconds in Git file enumeration. Three priorities follow from the observations in [pilot evidence](evidence.md).

1. Give each read phase one lazy, immutable Git tree for the same project and exact path scopes. Start fresh for classification after preparation, runner evidence, post-run assessment and post-restoration assessment. Drop the read before changing the workspace or starting a runner. Keep state, proof files and artifact verification live. Use the same final result for reporting and history. Recheck the effective tree at the end of a proposed pass so a late edit cannot be hidden by sharing.
2. Keep the configuration fingerprint format and full coverage. Git without exclusion rules enumerates ignored and ordinary untracked files together. Include tracked changes as before. Memoize only immutable object-derived content within the process. Directory listings use exact object IDs and ordinal keys. No live result depends on a timestamp or a previously populated index.
3. Preserve the full component fingerprint and event-log comparison. For YAxUnit only, allow a mismatch if the only changed field is the Vanessa subtree and Git proves edits to existing classified application feature files only. Reject support files, missing trees, ambiguous scopes, unknown classification and overlap with declared YAxUnit inputs. Keep the exact passed receipt, loaded target, checker and artifact checks in the existing assertion. Named and diagnostic requests still execute. Do not combine 1C probes across installations or runner boundaries. Avoid a probe by eliminating an unnecessary run only when its proof is valid.

## Early feedback on BSL edits

Use the existing static review step for early feedback. An edit to an exported
routine needs caller review in metadata context. A literal reference search
helps locate examples but misses aliases, dynamic calls, extensions and some
formatting. Even a body-only change with an unchanged signature can fail in a
conditional branch. The [vatest experiment](bsl-feedback.md) measures these gaps.

Keep this step read-only and optional as an optimization. Existing required
checks still apply. Do not start a second load path, publish a verification
result, introduce a session or make an analyzer an installation dependency.
The checked-load owner continues to validate the editable configuration in the
required modes before applying it. A failure retains the existing rollback
path. Enterprise normalization still needs its own fresh result after loading.
A BSL-only diff cannot predict the branch database state or application hooks.
