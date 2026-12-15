# Spec Delta

## Purpose

Define the evidence needed to select a shared validation strategy without developer-side EDT.

## ADDED Requirements

### Requirement: Bounded shared process experiment

The experiment SHALL compare serialized reuse and multiple projects under one EDT instance. It MUST track request identity, actual results and resource observations separately from project count.

#### Scenario: Concurrent clients send identical code
- **WHEN** clients use conflicting signatures for the same module
- **THEN** each result is checked against its own signature, including repaired code, and any stale result is flagged

### Requirement: Evidence on a representative corpus

The study SHALL exercise at least 70 actual modules across common, form, object, manager and record set code, using isolated copies. It SHALL distinguish pre-existing findings, unsupported contexts, inserted defects, their correction and the final baseline.

#### Scenario: A reference is outside the supplied model
- **WHEN** a finding depends on unavailable metadata
- **THEN** it cannot count as proof of a defect merely because the reference is missing in the test model

#### Scenario: The experiment ends
- **WHEN** the measurements and limitations are recorded
- **THEN** the recommendation specifies the cost of the selected context, any unresolved risks and the fallback, leaving native verification and installed projects intact
