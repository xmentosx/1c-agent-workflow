# Spec Delta

## Purpose

Select the intermediate development path for a concrete executable milestone without requiring a separate developer instruction. Keep the final native verdict independent of all local diagnostics.

## ADDED Requirements

### Requirement: Agent selection follows purpose

The agent SHALL choose the existing Fast option on an eligible isolated branch when the next implementation decision depends on a runtime observation and further edits are expected. It SHALL use ordinary unfiltered verification for completion. An explicit unqualified check, explicit full check, repair, export, refresh or release MUST NOT be converted to Fast.

#### Scenario: An iterative UI change
- **WHEN** testing the current implementation will determine the next edit to a managed form and server module
- **THEN** the agent can request a single intermediate check without another prompt and treats the result as partial

#### Scenario: The implementation is complete
- **WHEN** the developer asks for the ordinary check or the agent has reached the last relevant edit
- **THEN** the agent runs ordinary verification directly without a preliminary Fast pass

### Requirement: Whole-batch eligibility

The owner MAY defer native checking for a complete eligible set of modified existing BSL modules and proven presentation-only edits. It MUST check every entry. Empty, incomplete, untrusted, structural or unsupported input SHALL use the native path.

#### Scenario: Multiple existing modules
- **WHEN** a single change includes a common module larger than the original 256 KiB threshold, a form module with client and server methods and a supported title edit
- **THEN** every input is checked and the eligible change can use the intermediate path

#### Scenario: Unsafe tail of a list
- **WHEN** any input changes a metadata structure or a protected signature, fails the local structural checks or drifts from its expected bytes
- **THEN** the entire batch uses native validation, regardless of earlier eligible files

### Requirement: One local structural check

The intermediate path SHALL inspect BSL without loading a compiler or creating another infobase. Only balanced region markers MAY be ignored in the provisional comparison. Conditional directives, existing signatures and ordinary verification SHALL retain their previous protections.

#### Scenario: Organize a supported module
- **WHEN** an edit adds or renames a balanced region around a method and changes its body
- **THEN** the unchanged interface can qualify for provisional testing with only structural evidence

#### Scenario: Incomplete source
- **WHEN** a region is unclosed, a branch is incomplete or the structural check fails
- **THEN** the whole load returns to ordinary validation before application

### Requirement: Provisional validation cannot qualify a result

Any deferred load SHALL retain the existing pending identity, ordinary verification and recovery contract.

#### Scenario: Tests succeed after a provisional load
- **WHEN** the intermediate test result is successful
- **THEN** acceptance, export and close remain blocked until mandatory native verification, and unchanged inputs cannot skip CheckModules
