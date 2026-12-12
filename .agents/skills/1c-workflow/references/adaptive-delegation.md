# Adaptive delegation

At the parent decision in the active client's `subagents.md`, use the existing triage, thresholds, role purpose, exclusions, model profile and permissions. Never call another model to classify. Keep quick-fix and docs-fix direct. Review, cold reading, planning and work outside search, BSL, metadata and forms keep their existing gates. Never set `analysisExplicit` from this decision.

For an eligible full-cycle assignment, read the current host's named agents, effective tools, model offers, route, quota and restrictions. Use only a verified Omega pool for Codex, native Claude subscription for Claude Code or the confirmed Kilo subscription. Never infer billing from a model name. An ambiguous route, unavailable named agent or host ban means parent execution within existing rights. No explorer substitution, alternate command, account, API key, chat transfer, installation, config write or restart.

Call from the installed project root in PowerShell. Bind the example variables to current facts, never assume an example permission. Use `choice=direct` for opt-out, `native` for an explicit allowed assignment (including the same model), `auto` for evidence-based selection. Check project rules and any temporary override on each call. If no host evidence is available, continue directly. No question is required to build the context.

```powershell
$helper = '.\.agents\skills\1c-workflow\scripts\adaptive-delegation.ps1'
$context = @{
    client=$client; version=$build; route=$route; boundary=$subscriptionProfile
    leader=$parentModel; leaderEffort=$parentEffort; access=$permissionProfile
    path='full-cycle'; work=$work; risk=$risk; choice=$choice; role=$projectAgent
    hostAllowed=$permitted; eligible=$fitsRoleAndRules; soleWriter=$exclusive
    routeConfirmed=$verifiedSubscription; available=$hasQuotaAndModel
    perCall=$canChooseModel; offers=$modelEffortPairs
    required=$neededTools; granted=$effectiveTools
    interrupted=$needsReconciliation; suppressAutomatic=$previousMismatch
}
$decision = & $helper -Context $context
```

- Use `codex/omega-pool`, `claude-code/claude-subscription` or `kilocode/kilo-confirmed` as client/route pairs. Resolve shared catalog links by name within the active adapter. Boundary and access are verified nonpersonal profile labels including billing conditions and effective restrictions. Report the effective child tools in the role's vocabulary. Extra capabilities outside the role exclude automatic selection. Offers are exact `model@effort` strings from this boundary. Use `search|bsl|metadata|form` and only mark risk `bounded` after the parent has resolved material decisions. Require one owner for related metadata, form XML and BSL. Keep permits, offers and retry decisions local to this assignment.
- `direct` means parent work under existing rules. `reconcile` means inspect actual files, ownership, active operations and fresh evidence before continuing the affected work. Preserve other edits, never replay a load or mutation blindly. Other independent work continues.
- `native` preserves explicit selection, the client's configured mapping or economy mode. Follow the normal named launch and inheritance rules. `delegate` supplies a qualified role and model. Recheck availability in this session. Use the host's named project agent in Codex, Claude Code Agent or Kilo Task only if it can invoke that exact installed role. For `launch=call` pass the returned model and effort through supported call options. For `role` verify actual inheritance. If impossible, use the parent. Never simulate a named role with a generic prompt.
- Send only the goal, approved decisions, allowed objects and tools, required skills, evidence fingerprints and expected return. Keep execution on this route. For search use only `1c-explorer`, read-only, separating file evidence from IB facts and reporting missing mandatory providers. For a linked form use one owner and the required metadata and form tools, no raw XML edits. Return actual scope, checks and fingerprints, limitations, partial operations and unresolved decisions to the parent.

On return or interruption use `$status = & $helper -Decision $decision -Observation $facts`. Supply only observed `attempted`, `launched` booleans, `client`, `boundary`, `role`, `model`, `effort`, `meter` (attributed, isolated, contaminated or unknown) and `result` (returned, interrupted or failed). Omit unknowns. Keep `suppressAutomatic` for this case on retry and reconcile any uncertain effects. On request explain the decision, attempt, actual launch, model confirmation and measurement quality separately. A configuration or returned report proves neither launch nor acceptance.

The parent reviews primary evidence, invalidates stale checks, owns integration, guarded IB operations, checked load and rollback, required UI/QA and final acceptance under the normal fresh `/itl-check` rules.
