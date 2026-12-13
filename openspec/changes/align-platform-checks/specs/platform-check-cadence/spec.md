# Spec Delta

## Purpose

Avoid running the same proven module validation twice on an unchanged development base while retaining the controls that precede apply and qualify a production result.

## ADDED Requirements

### Requirement: Check the editable configuration before applying it
The loading owner SHALL check the edited modules in ThinClient, Server and ExternalConnection before applying a change. Extension applicability, rollback and normalization remain mandatory where previously required. A static check, successful apply or Enterprise startup MUST NOT substitute for compilation.

#### Scenario: An unused module contains a syntax error
- **WHEN** a partial or full load introduces invalid BSL
- **THEN** the failed module check prevents database apply and the existing owner restores the editable configuration or reports unconfirmed recovery

#### Scenario: Development and release profiles
- **WHEN** a checked load runs in development
- **THEN** it retains compilation without requiring CheckConfig, while explicit production preparation and release qualification retain their full platform requirements

### Requirement: Complete production preparation from an exact compilation result
The preparation owner MAY consume the exact successful compilation from a completed development load of the same main configuration when no new load occurs. It SHALL still obtain the full CheckConfig result before granting a new production qualification. Reusing an existing complete qualification remains subject to its existing validation.

#### Scenario: Same loaded main configuration and intact evidence
- **WHEN** the developer requests production preparation for the unchanged loaded target and the applicable development receipt and native artifacts validate
- **THEN** the owner uses the original module verdict with its provenance, runs the full configured CheckConfig and records the actual outcomes

#### Scenario: Invalid, missing, foreign or obsolete evidence
- **WHEN** source, loaded identity, platform, checker, target, layer, modes, receipt, raw log, numeric result or normalization proof does not match, or the prior receipt predates the new binding
- **THEN** no shortcut applies and the existing checks or existing safety refusal remain authoritative

#### Scenario: Disjoint owners and scopes
- **WHEN** a new editable load, an extension, a vendor or test artifact, an auxiliary contour, a cross-branch operation or release qualification requires validation
- **THEN** the development shortcut cannot supply the checks for that operation

#### Scenario: Full check fails after a valid prior compilation
- **WHEN** the fresh CheckConfig result fails or qualification inputs change during the check
- **THEN** no new successful production proof is issued and the actual failure or the original full validation route is preserved

### Requirement: Report the actual qualification
An explicit development deferral SHALL appear once in the result as a short explanation. Missing evidence MUST NOT imply success or deferral. Native errors, accepted prior findings, intact proof reuse and later verification failures SHALL remain distinguishable.

#### Scenario: Ordinary development result
- **WHEN** platform preparation reports not-required-development
- **THEN** one line identifies CheckConfig as deferred and leaves details and launch instructions in the reference

#### Scenario: Production result
- **WHEN** production qualification completes or fails
- **THEN** the report shows the available real outcome without the development deferral, and a later verification failure remains a failure
