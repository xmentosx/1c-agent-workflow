# Spec Delta

## Purpose

Avoid redundant platform compilation on proven non-executable edits without changing the saved configuration, rollback or test policy.

## ADDED Requirements

### Requirement: Equivalent module inputs
Only the checked-load owner MAY carry a validated prior module verdict across a partial development load of the same main configuration whose entire delta is certified equivalent. It MUST otherwise retain native compilation.

#### Scenario: Plain comment, harmless whitespace or existing presentation value
- **WHEN** the prior loaded identity, owner, native artifacts and environment match and every file in the exact load is proven equivalent
- **THEN** the owner can reuse the module verdict while recording its provenance and the new checked source identity

#### Scenario: Unknown or dangerous delta
- **WHEN** an input is missing, renamed, unsupported or contains any possible change to executable code, a literal, a directive, form wiring or metadata structure
- **THEN** the entire load takes the native route and preserves the existing failure and rollback rules

#### Scenario: Unproven previous state
- **WHEN** a previous receipt is stale, incomplete, unbound, not for this target or lacks intact native proof
- **THEN** the owner performs CheckModules as before

### Requirement: Exact result transport
An optimized load SHALL still carry the changed files into the database and subsequent export. It MUST NOT invent a fresh process verdict, skip tests or waive CheckConfig.

#### Scenario: Export a presentation edit
- **WHEN** the operator exports or closes the branch
- **THEN** the current configuration is loaded under the existing policy and the exported file contains the new presentation or source text

#### Scenario: Separate scopes
- **WHEN** an extension, test artifact, full load, fallback, release or production load is requested
- **THEN** its existing native checks still run

### Requirement: Intermediate diagnostics are advisory
Fast analysis of changed executable code SHALL NOT grant readiness or authorize an unchecked database update.

#### Scenario: Unsupported syntax or missing context
- **WHEN** static analysis cannot determine validity or misses a failure
- **THEN** the ordinary platform route and final unfiltered check remain authoritative
