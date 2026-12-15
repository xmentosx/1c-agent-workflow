# Design

## Context

The earlier 40-defect laboratory sample found 39 defects in a small EDT project with selective metadata. It could not prove that the same approach scales to unrelated products or simultaneous requests. The intended clients use XML and BSL without local EDT.

## Goals / Non-Goals

Measure the smallest useful context and distinguish workspace separation from concurrent execution. No new runtime requirement, real client connection, server installation, direct database access or release activity.

## Decisions

- Run a bounded local CLI experiment with one EDT instance. Compare one shared project, separate reusable projects and grouped requests with overlapping identifiers. Never assign a process per developer. Treat projects within a process as a single trust domain.
- Evaluate real source copies locally only. Compare the standalone parser, the appropriate module type, signatures of existing dependencies, and a selected metadata subset. Keep diagnostics of absent dependencies distinct from proven new defects. The original source is a baseline, not a correctness oracle.
- Check every result against its request, model and fresh diagnostics. A missing, stale or mixed response cannot qualify as a clean check. Measure setup, analysis and observed queue delay separately.
- Keep the existing workflow as the fallback. Record the experiment's limits, resource cost, licensing questions, recovery needs and recommended next step before considering shared deployment.

## Risks / Trade-offs

One process reduces startup duplication but shares failure and memory pressure. A reusable project must invalidate previous content. Project separation alone cannot enforce confidentiality. Larger context can introduce unrelated diagnostics. The prototype stops and releases its own workspace at completion. No persistent process, queue, credentials, migration or workflow changes are introduced.
