# Spec Delta

## Purpose

Shorten installed branch verification while keeping Git input discovery trustworthy.

## ADDED Requirements

### Requirement: Equivalent input discovery
A branch check SHALL observe fresh untracked file paths within the requested scopes, preserving ignored content for configuration loads only, the original net tracked delta, ordinal Unicode paths and existing verification boundaries.

#### Scenario: Clean result
- **WHEN** a scoped status completes without warnings or records and includes submodule checks against an existing HEAD
- **THEN** the check may omit a second diff against HEAD, while a different repair reference still receives its own comparison

#### Scenario: An index change is undone on disk
- **WHEN** a staged change leaves the working file identical to its reference
- **THEN** the net tracked diff remains authoritative and unrelated new files are still included

#### Scenario: Ignored files under a new directory
- **WHEN** ordinary and ignored files coexist in a new directory
- **THEN** load discovery includes both classes while ordinary verification follows the existing exclusion rules

#### Scenario: A late edit after an earlier scan
- **WHEN** an input appears, disappears or changes after preflight
- **THEN** subsequent reads see the current input and the check cannot certify stale evidence

### Requirement: Safe operation and compatibility
The accelerated query MUST avoid writing the index, relying on persistent accelerators or changing user configuration. Unknown or unsupported output MUST preserve the existing verification path.

#### Scenario: Unsupported or ambiguous enumeration
- **WHEN** the optimized query fails or its records cannot be interpreted safely
- **THEN** the original query is used and its failure cannot become a clean result

### Requirement: Bounded scan profiling
The existing optional check profile SHALL distinguish scan timing and purpose using only known operation names.

#### Scenario: Profiled and ordinary runs
- **WHEN** a check is run with profiling enabled and then with default settings
- **THEN** only the profiled run records bounded scan timing without repository paths, arguments or source content
