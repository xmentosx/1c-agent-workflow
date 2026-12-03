---
name: product-docs
description: Use BookStack product documentation through the BookStack-product-docs-mcp server, when the project has it, before answering, researching, planning, proposing, applying, or changing product business logic, technical or implementation architecture, internal subsystem design, technical decisions and constraints, user workflows, terminology, permissions, reports, integrations, acceptance tests, and OpenSpec explore/propose/apply tasks. Search BookStack before broad repository traversal, then close task-relevant current-state gaps with the minimum sufficient non-duplicative code, metadata, test, runtime, or MCP evidence, cite relevant pages, and surface conflicts.
---

# Product Docs

For an explicit request to create or edit a BookStack page, use the [personal write and approval flow](page-write.md).

For a standalone user-guide question about using or configuring a product, or a supplied 1C:DO card link, start with [ITL user guides](../itl-user-guides/SKILL.md) when installed. Use BookStack for product context and open design questions.

## Availability Guard

The project registry decides whether a project has product documentation (its `productDocs` role); the helper configures `BookStack-product-docs-mcp` and the installed `USER-RULES.md` accordingly. A legacy project without a registry binding keeps the old rule: `baseConfigurationVersion` `PM4` in `.agent-1c/project.json` has no product docs. When `USER-RULES.md` says the project has no product documentation MCP, or the server is absent from this session's tools after deferred discovery (`1c-workflow/references/mcp.md`), do not use it. Continue from the user request and the minimum sufficient available code, test, current-metadata, runtime, or non-product MCP evidence, and explicitly state that product docs were skipped because the project has none.

## Workflow

Use `BookStack-product-docs-mcp` as the source of product context and intended behavior for the scope in the description, including OpenSpec explore/propose/apply.

### OpenSpec Context Reuse

Evaluate the availability guard before either BookStack lookup or reuse. A project without product docs must not reuse recorded BookStack context as product evidence.

For the same OpenSpec change and unchanged scope, do not repeat `search_docs` or `read_page` when the conversation or proposal `## Context Sources` contains a sufficient handoff. In `proposal.md`, record each material page title, URL, exact `updated_at` returned by BookStack, and relevant conclusion. Explore may reuse the conversation; propose writes the handoff; apply reads it through OpenSpec `contextFiles`.

Reuse only complete, relevant entries not marked provisional or unavailable. Re-query on scope change, missing URL or `updated_at`, a page update known or suspected, an explicit freshness request, conflicting code/MCP evidence, or an unresolved product-context gap. For same-page freshness call `read_page` by ID or URL; repeat broad `search_docs` only when scope or source relevance changed.

Stored `updated_at` is provenance, not proof of live freshness. Never call reused context confirmed current. Reuse avoids only repeated BookStack lookup; close unresolved current-state gaps under the evidence policy below.

### Lookup When Reuse Does Not Apply

1. Search first with `search_docs`, before a broad repository traversal. Use 2-4 focused queries with `limit=3` to `5`: user-facing terms, subsystem/architecture terms, 1C object names, report names, integration names, and Russian synonyms when relevant. Stop searching when the same relevant pages recur or the evidence is sufficient. When the task explicitly requires exhaustive coverage, follow `next_cursor` until `has_more=false`; do not increase the per-call limit merely to avoid pagination. A question such as "как устроена архитектура редактора планов" is a mandatory BookStack-first case.
2. Read only the 1-2 relevant pages with `read_page`, preferring markdown and narrowing the first call with `query` or `heading`. The default response is bounded; follow `next_cursor` only while the missing continuation is relevant. Use `max_chars=0` only when the task explicitly requires the entire page. Keep the BookStack page URL and `updated_at` in your notes when available.
3. Use `list_structure` only when search terms are unclear or when you need to locate the right shelf/book/chapter. Prefer a specific `scope` and keep `limit` at 30 or less.
4. In plans, code explanations, PR notes, and review findings, cite the BookStack page titles, URLs, and relevant `updated_at` values that influenced the decision.
5. Close task-relevant current-state gaps with minimum sufficient evidence; stop when the question is answered instead of collecting every channel. Explicitly describe documentation/implementation differences.
6. Before changing business logic or recording an architectural/product decision, record a concise chain: `BookStack context`, `Code/MCP evidence`, `Decision`.

## Evidence Policy

Current code, tests, 1C metadata, runtime behavior, and domain MCP results are evidence of factual behavior. BookStack supplies intent and architecture context; BookStack is advisory, not automatically authoritative. The user's task and acceptance criteria define the requested change.

## Verification Workflow

After BookStack, gather minimum sufficient non-duplicative evidence only for unresolved current-behavior facts; stop when those gaps are closed.

For 1C objects, code, forms, dependencies, graph relationships, and source locations, follow the hard delta-aware routing contract from `mcp-first-search.md`. Before the first project-source search in an ITL development branch, build or reuse one path-only delta against local `master`, covering committed, staged, unstaged, and untracked source paths through NUL-delimited Git output. Do not fetch, calculate a fingerprint, persist new state, or repeat the delta while branch state is unchanged. Search and read branch-delta targets from the current worktree first; do not ask a remote project index to establish their existence, absence, path, or current contents.

For untouched baseline source, use the single best-fitting `1c-code-metadata-mcp` or available code/graph MCP tool before native discovery. Allow at most one substantively changed retry for the same search intent, then fall back locally; an MCP miss is not proof that code or metadata is absent. A targeted read complements discovery and is not a second search. Do not run `rg`, glob, scan modules, or repeat a lookup after sufficient MCP evidence answered the baseline gap. For transport/discovery failure use the bounded recovery below before local fallback; a substantive search error permits local continuation without discovery, health, restart, or reindex loops. State the reason briefly.

Use tests or runtime evidence only to establish behavior, resolve a conflict, or validate a change. They are not mandatory for every explanation, research task, plan, or proposal.

For platform APIs and standard 1C mechanisms, use `1C-docs-mcp`, `1c-syntax-checker-mcp`, `1c-ssl-mcp`, and other relevant MCP tools when connected.

For connection/initialize failures, missing expected tools or `Session not found`,
first follow the bounded registry/config recovery in
[MCP recovery](../1c-workflow/references/mcp.md#availability-recovery-and-return-to-work):
one immediate same-selection sync, supported reconnect and discovery; subsequent
attempts only on demand after 60 seconds. Business/search errors do not trigger
this recovery. If tools remain unavailable, continue with files/tests when safe
and explicitly report omitted MCP verification. If the current client exposes
no reconnect channel, report reload-required; never claim that a repeated call
on the same stale session restored verification.

## Conflict Handling

If code/MCP evidence and BookStack disagree, state the conflict, link the page, cite current evidence, and explain which behavior the implementation follows.

If BookStack is unavailable, say so before code-only research. Continue only when safe and do not claim product-intent certainty.
