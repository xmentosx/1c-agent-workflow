# Spec Delta

## Purpose

Make the cost of checking an installed 1C development branch observable and avoid repeating independent work while preserving trustworthy acceptance.

## ADDED Requirements

### Requirement: Optional check profiling
The check SHALL allow explicit, run-local timing and count measurements. Profiling MUST exclude credentials and user data and MUST NOT affect acceptance.

#### Scenario: Opt-in measurement
- **WHEN** a profiled check finishes or fails
- **THEN** the operator can distinguish the measured Git, selection, proof, tooling, test and reporting costs using the run artifacts

#### Scenario: Checked load during a profiled run
- **WHEN** Designer loads a configuration and checks extensions during the same check
- **THEN** the profile separates editable load, module validation, apply, attempted rollback and Enterprise auto-update when invoked, with fixed labels for the configuration and extension scopes
- **AND** timings provide no admission to apply, skip verification or mark a result passed

#### Scenario: Default invocation
- **WHEN** profiling is absent
- **THEN** the ordinary command emits no new profiling artifact and requires no new setup

### Requirement: Exact component reuse
The workflow SHALL reuse a successful unfiltered component only for matching relevant inputs, target and checker with intact artifacts. It MUST still execute explicitly requested components and preserve ordinary retry and partial semantics.

#### Scenario: Isolated feature edit
- **WHEN** only a Vanessa scenario changes and valid independent unit evidence remains available
- **THEN** a normal check can reuse YAxUnit and run the due scenario while assessing the complete change

#### Scenario: Invalidated proof
- **WHEN** material source, test extension, environment, runner or loaded base changes, artifacts are missing or tampered with, or eligibility cannot be established
- **THEN** the affected result cannot be reused as passed and the original verification or recovery route applies

### Requirement: Consistent final observation
The report and history SHALL reflect one consistent final verification result from after the last material operation. Intermediate or diagnostic observations MUST NOT certify an edited tree.

#### Scenario: Late edit
- **WHEN** inputs change between preflight and final assessment
- **THEN** no stale plan, selection or receipt can produce a fresh pass

#### Scenario: Stable result
- **WHEN** the final assessment succeeds on a stable target
- **THEN** reporting and history preserve its result and the distinction between current checks and whole-task acceptance

### Requirement: Measured qualification
The change SHALL record comparable measurements and coverage for the four pilot workloads.

#### Scenario: Comparing revisions
- **WHEN** baseline and candidate have been exercised
- **THEN** the evidence distinguishes executed and reused components, setup and end-to-end costs, any misses against targets and any unverified limitations
