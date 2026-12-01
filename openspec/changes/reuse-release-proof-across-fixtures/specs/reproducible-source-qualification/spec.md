# Spec Delta

## ADDED Requirements

### Requirement: Retained Release evidence is admitted by verified scenario inputs

For a Release scenario with an approved reusable evidence contract, the Release owner SHALL verify the retained certificate against the candidate's exact source and scenario inputs, the trusted capsule and actual workload witnesses, and the hashes of all required evidence before using it in a different disposable copy. An old copy's path or the candidate Git tree alone MUST NOT establish equivalence. Current candidate qualification, required freshness checks and live execution for changed or unproven inputs SHALL retain their existing guarantees.

#### Scenario: Two disposable copies have equivalent scenario inputs

- **WHEN** a completed scenario in a disposed copy has a valid certificate and the next candidate establishes equivalent scenario inputs in its own copy
- **THEN** the Release owner reports the source certificate and reuses the scenario without repeating its native workload

#### Scenario: A relevant input or certificate has changed

- **WHEN** the current source, baseline, client, platform, component artifact, scenario prerequisite or proof is incompatible or unproven
- **THEN** the Release owner reports the first applicable rejection reason and executes the established scenario with its required checks

#### Scenario: A later matching attempt failed

- **WHEN** a later applicable failure supersedes an earlier matching success
- **THEN** the earlier certificate is ineligible and the scenario executes again
