# Spec Delta

## Purpose

Даёт каждому компоненту отдельный и воспроизводимый маршрут переноса изменений в Git или хранилище 1С и объединяет результаты внешних репозиториев в проектной поставке.

## ADDED Requirements

### Requirement: Provider-specific source

Each component MUST declare exactly one active source provider from `git`, `onec-storage` or `local`.

#### Scenario: Git 1C component
- **WHEN** sourceProvider равен `git` и component kind является 1С-конфигурацией или расширением
- **THEN** source identity содержит repository, path и exact commit, а storage commands не применяются

#### Scenario: Legacy storage component
- **WHEN** sourceProvider равен `onec-storage`
- **THEN** только storage lock, review и auto commit routes могут изменять source repository state

### Requirement: Git component delivery

Git-компонента MUST проходить task branch, component verification, commit и optional push/MR. Push и MR MUST требовать явного запроса пользователя или уже существующего подтверждённого delivery authorization.

#### Scenario: Git component commit
- **WHEN** component checks passed и пользователь запросил подготовку commit
- **THEN** workflow создаёт commit только в repository и path выбранного компонента и сохраняет delivery receipt

#### Scenario: External component repository
- **WHEN** компонент находится в отдельном repository
- **THEN** project manifest фиксирует exact candidate commit после component verification

### Requirement: Storage component delivery

Storage delivery MUST remain separate from Git delivery. Non-1C and Git components MUST NOT be passed to 1С storage commands.

#### Scenario: Mixed project delivery
- **WHEN** project содержит одну storage 1C-компоненту, одну Git 1C-компоненту и один service
- **THEN** каждая компонента получает собственный delivery report, а операция не пытается выполнить storage commit для Git или service

### Requirement: Reproducible project revision

Project master, task branches and release manifests MUST record exact component revisions. A branch or release MUST NOT depend on a moving external branch name alone.

#### Scenario: Release with external components
- **WHEN** release includes components from separate repositories
- **THEN** project release manifest contains all component repository identities, exact commits and artifact hashes

### Requirement: Legacy Git workflow compatibility

Existing projects without explicit component inventory MUST keep their current Git and branch behavior while exposing one implicit `onec-main` component to internal routing.

#### Scenario: Existing project update
- **WHEN** old project receives a workflow update
- **THEN** no source commit, repository binding or branch is rewritten solely to introduce the component model

