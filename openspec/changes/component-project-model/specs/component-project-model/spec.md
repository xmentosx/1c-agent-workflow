# Spec Delta

## Purpose

Даёт проекту явную модель нескольких технологических компонентов и сохраняет совместимость с существующим проектом, в котором есть только одна основная 1С-конфигурация.

## ADDED Requirements

### Requirement: Component inventory

Проект с explicit component model MUST содержать уникальный идентификатор, тип, source paths, source provider, runtime needs, tests, artifacts и dependencies для каждого компонента.

#### Scenario: Agent selects one component
- **WHEN** задача явно называет component id или путь компонента
- **THEN** workflow строит context только с этим компонентом и его declared dependencies

#### Scenario: Ambiguous component request
- **WHEN** запрос затрагивает несколько компонентов и не содержит достаточного scope
- **THEN** workflow останавливается до mutation и предлагает конкретный список компонентов для выбора

### Requirement: Legacy one-component compatibility

Проект без explicit component inventory MUST нормализоваться во внутренний компонент `onec-main` без изменения существующих вопросов init, branch lifecycle, verification, result и storage commands.

#### Scenario: Existing simple 1C project
- **WHEN** существующий проект обновляется без explicit component model
- **THEN** он использует прежнюю исходную базу, `src/cf`, `src/cfe`, tests и команды

### Requirement: Per-component runtime isolation

Каждая 1С-компонента MUST иметь собственный runtime context и branch infobase. Не-1С-компонента MUST NOT требовать 1С infobase для своего local build/test route.

#### Scenario: Two 1C configurations
- **WHEN** project branch содержит две 1С-компоненты
- **THEN** каждая компонента проверяется в своей базе и её runtime evidence не может быть подменено evidence другой компоненты

#### Scenario: Service-only change
- **WHEN** изменена только Python, Go, Rust или web-компонента
- **THEN** workflow запускает её declared build/tests и не запускает 1С lifecycle без declared integration dependency

### Requirement: Component ownership guard

Mutation MUST fail before external side effects when source path, infobase, MCP or repository target does not belong to the selected component.

#### Scenario: Wrong infobase
- **WHEN** operation component context не совпадает с recorded infobase identity
- **THEN** operation stops with an actionable component mismatch and preserves prior state

### Requirement: Shared project branch

The primary component model MUST support one project task branch and worktree containing multiple components while preserving independent component state and checks.

#### Scenario: Cross-component feature
- **WHEN** task changes a 1C component and a service component
- **THEN** one project branch records both changes and the final evidence lists each component result plus the integration result

