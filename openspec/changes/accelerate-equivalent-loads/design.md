# Design

## Context

The branch load owns the exact source fingerprint, previous Git tree, editable load, CheckModules, application and restoration. Its development receipt can already be verified for the same normalized base. The functional tests and export use their own freshness checks.

## Goals / Non-Goals

**Goals**
- Remove redundant validation when only ordinary BSL trivia or explicitly harmless existing presentation values change.
- Keep fresh source transport and all readiness semantics.

**Non-Goals**
- No new backup or rollback mechanism. No always-on service, server or migration.
- Do not infer independence from an unchanged signature, a file extension, or a successful application launch.

## Decisions

1. Reuse the current receipt owner, with its binding to the loaded branch, normalization, platform and verifier hashes. Record the loaded tree in the editable evidence. Ignore prior verdicts without that proof. Use immutable Git objects, a NUL-delimited raw diff and strict decoding. Check actual changed input bytes and exact load list membership. A classifier refusal means native checking.
2. Keep the complete source fingerprint. Accept a bounded subset of whitespace and ordinary comments only outside literals and special lines. Compare existing localized text and limited dimensions in supported XML using a strict structural allowlist. Reject other changes. Never set the source fingerprint to the prior value.
3. Preserve the native module result and record provenance on an equivalent load. Revalidate it at the check boundary. Keep the existing pre-apply rollback point, source guard, application, normalization and delivery. A new complete production request retains all existing requirements.
4. Stage two concerns edits to executable code. First test independent compiler contexts, metadata names, call sites and real recovery on isolated copies. Only enable an intermediate load path if it cannot weaken the existing before-apply guarantee. A diagnostics-only outcome must stay distinct from final acceptance. The initial delivery is stage one.

## Risks / Trade-offs

The analysis deliberately misses safe opportunities. Any unproved case costs the original check. Full fallback, extension validation, special contexts and unsupported file shapes retain their native path. Raw diagnostics and experiments stay local. Rolling back the helper invalidates the environment hash. Previously installed clients do not need a data migration.
