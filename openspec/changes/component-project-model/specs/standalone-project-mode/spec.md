# Spec Delta

## Purpose

Позволяет создавать и вести web, Python, Go и Rust-проекты без обязательной исходной базы 1С, сохраняя локальные build/test/result контракты и независимость от 1С lifecycle.

## ADDED Requirements

### Requirement: Standalone initialization

Standalone project initialization MUST NOT require a source infobase, 1C platform, 1C repository or branch infobase.

#### Scenario: Web-only project
- **WHEN** пользователь явно выбирает standalone web project
- **THEN** init asks for web component sources, build, tests and artifacts without asking for 1C database details

### Requirement: Standalone component checks

Standalone checks MUST run declared component build and test commands and MUST NOT start 1C processes unless an explicit integration component requires them.

#### Scenario: Python service check
- **WHEN** Python service is the only changed component
- **THEN** workflow runs service tests and package checks without platform or infobase admission

### Requirement: Standalone result

Standalone result MUST produce component manifests and project manifest with source revision, test status, artifact paths and hashes.

#### Scenario: Standalone package result
- **WHEN** standalone component build succeeds
- **THEN** result contains a reproducible package manifest and no CF/CFE requirement is created

### Requirement: Legacy init route remains default

The existing wizard MUST retain its current 1C flow unless standalone or mixed project mode is explicitly selected.

#### Scenario: Existing wizard
- **WHEN** user starts a normal installed-project initialization without an explicit project kind
- **THEN** workflow keeps the current 1C questions and baseline behavior

