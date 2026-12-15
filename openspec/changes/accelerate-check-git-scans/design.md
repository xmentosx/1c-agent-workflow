# Design

## Context

The 17 reads belong to different obligations. Two support byte-preserving repair, eleven are verification tree reads and four compute load fingerprints. Runner preparation, checks, evidence writes and restoration separate them. Preserving their timing boundaries protects against late edits.

## Goals / Non-Goals

Reduce enumeration cost while preserving exact scope, ignored input semantics, ordinal paths, current proof, rollback and status heartbeat. Avoid a directory-mtime trust assumption. No user Git configuration, daemon, journal, infobase guard or new persistent state.

## Decisions

1. Keep the existing Git path-list transport. Only the two owners of untracked check input opt into a new query. Ordinary non-check operations retain their original path. A completely empty, successful status with explicit submodule inspection establishes both a clean index and a clean worktree for an existing HEAD. Skip the second comparison only in that case. Any record, warning or uncertainty retains the original tracked diff. Line-ending repair can use a reference other than HEAD. In the pilot an index edit undone on disk still appeared in status while the net diff was empty.
2. Run status with explicit porcelain v1, NUL termination, all untracked files and no rename pairing. Use traditional ignored enumeration only for load content. Disable optional locks, untracked cache and filesystem monitor for this child. Inspect submodules for the clean decision. Repair always uses its caller-supplied reference diff. Use literal ordinal path payloads after the two-character status and space. Fall back to the original untracked query on failure or ambiguity. A failed fallback remains an error.
3. For small independent scopes compare the cost of full status against the original bounded query. Avoid broad status reads there if they do not pay off. Use the existing compact liveness signal after a completed scan. Extend the opt-in profile with at most 64 timing records of up to eight allowlisted operation names each. Exclude command lines, user strings and file paths.
4. The Windows benchmark compares full scans, directory summaries, porcelain with and without Git cache options, and ignored content. Directory summaries cannot specify exact leaf paths. Warm cache gains do not justify reliance on retained directory metadata. FSMonitor and the NTFS journal require additional operational ownership and are outside the chosen stateless design.

## Risks / Trade-offs

Invocation overhead, ignored subtrees, adjacent staged and unstaged edits, nested repositories, unsupported options and moving worktrees require direct equivalence tests. A conservative retry can cost a second query. The change introduces no new acceptance decision. Existing input fences, proof evaluators and 1C readiness remain authoritative.
