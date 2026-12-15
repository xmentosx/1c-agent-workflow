# Spec Delta

## Purpose

Offer pre-load feedback without turning remote analysis into acceptance.

## ADDED Requirements

### Requirement: Bounded isolated service

The service SHALL use one EDT process per instance, accept authenticated validation requests only, bound waiting and input, and keep project contents separated by principal and revision.

#### Scenario: Conflicting signatures
- **WHEN** several callers submit identical code with different declarations
- **THEN** the service returns diagnostics attributable to each supplied context and never reuses results across revisions or callers

#### Scenario: Process or workspace failure
- **WHEN** the worker times out, is interrupted or cannot verify an observation
- **THEN** it cannot claim success and discards unsafe state before continuing

### Requirement: Explicit scope and current inputs

Only an explicitly enabled isolated intermediate check MAY transmit supported saved BSL and minimal context. The helper SHALL verify the result identity and unchanged input before acting.

#### Scenario: New syntax defect
- **WHEN** a current comparison identifies a new actionable syntax defect before the database load
- **THEN** the helper gives a location and correction path and the ordinary check remains available

#### Scenario: Service cannot validate
- **WHEN** validation is disabled, incomplete, stale or unavailable
- **THEN** missing coverage is never a successful native verdict and the existing verification path remains available

### Requirement: Native authority

Diagnostics MUST NOT meet the final check obligation, waive the normal platform check or alter approved test scope.

#### Scenario: Provisional source is unchanged
- **WHEN** the developer requests completion after intermediate feedback
- **THEN** ordinary verification remains responsible for native validation and delivery eligibility
