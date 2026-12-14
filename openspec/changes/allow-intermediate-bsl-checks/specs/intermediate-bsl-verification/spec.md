# Spec Delta

## Purpose

Permit an explicitly requested intermediate run of selected tests before full module validation on an isolated development file database while ensuring that an unresolved candidate never becomes a final result.

## ADDED Requirements

### Requirement: Explicit, limited intermediate scope
Only an explicit intermediate development check MAY defer CheckModules on a partial edit to the implementation of existing common modules in the owned local file copy. Static checks do not prove native success. A changed interface, directive, unsupported module or uncertain input SHALL retain full native checking.

#### Scenario: An eligible intermediate edit
- **WHEN** a caller requests Fast and a local compiler accepts the bounded body-only edit for the module contexts
- **THEN** the owner can apply and normalize the candidate and run selected tests in provisional state with a visible instruction to finish by ordinary verification

#### Scenario: Other scopes
- **WHEN** the action, target, request, evidence, runtime or changed input is unsupported
- **THEN** the owner rejects the incompatible request with an ordinary continuation or performs the original native validation

### Requirement: Pending validation is not completion
An intermediate candidate MUST NOT yield accepted verification, authorize release or provide a reusable native success. The pending state SHALL survive a process restart.

#### Scenario: Final check with unchanged source
- **WHEN** the next ordinary check finds the same provisionally loaded configuration
- **THEN** CheckModules still runs before the final test assessment can pass, and a failure leaves the candidate unqualified

#### Scenario: A correction after a diagnostic
- **WHEN** the developer corrects rejected code
- **THEN** the existing checked-load path can apply and verify the correction, and an unsuccessful attempt preserves the pending boundary

#### Scenario: Incompatible delivery
- **WHEN** export or close encounters outstanding module validation
- **THEN** the provisional result cannot be delivered through an unverified-result override
