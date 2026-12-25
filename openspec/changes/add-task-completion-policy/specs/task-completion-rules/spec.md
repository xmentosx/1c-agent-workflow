# Spec Delta

## Purpose

Определяет для каждого проекта, какие пункты обязательны при завершении задачи и где лежат связанные с ними разделы.

## ADDED Requirements

### Requirement: Rules come from the catalog and the project

Система MUST собирать правила завершения из значений workflow, продукта, профиля, проекта каталога и `.agent-1c/project.json`. Более поздний источник MUST менять только указанные в нём поля.

#### Scenario: PM5 project
- **WHEN** в каталоге для PM5 указаны книги БЗ
- **THEN** пункты пользовательской и технической документации обязательны и используют эти книги

#### Scenario: PM4 project without knowledge base sections
- **WHEN** раздел БЗ не указан ни в одном источнике
- **THEN** пункты БЗ выключены, остальные действуют без дополнительной настройки

#### Scenario: Mantis is linked in the catalog
- **WHEN** у проекта есть связь с Mantis и правила её не выключают
- **THEN** пункты Mantis обязательны

#### Scenario: Project without Mantis
- **WHEN** связи с Mantis нет и правила её явно не требуют
- **THEN** пункты Mantis выключены и вопрос об обращении не задаётся

#### Scenario: Project without a catalog record
- **WHEN** проект не привязан к каталогу
- **THEN** действуют значения workflow и локальные правила проекта

### Requirement: Local changes survive updates

Обновление каталога или workflow MUST NOT менять локальные поля правил. Поля без локального значения MUST обновляться.

#### Scenario: Another field changed in the catalog
- **WHEN** проект переопределил книгу, а в каталоге изменилась страница оглавления
- **THEN** книга остаётся локальной, страница оглавления обновляется

#### Scenario: The same field changed in the catalog
- **WHEN** в каталоге изменилось поле, переопределённое в проекте
- **THEN** действует локальное значение, а отчёт показывает оба

#### Scenario: Local value is removed
- **WHEN** пользователь убирает локальное значение
- **THEN** поле снова берётся из каталога

### Requirement: Projects may differ

Правила MUST позволять выключить пункт, сменить адрес и добавить собственный пункт текстом.

#### Scenario: Customer project
- **WHEN** внешний проект выключил «Решено» и добавил свой пункт
- **THEN** завершение не меняет статус обращения и требует итога по добавленному пункту

#### Scenario: Component without 1C
- **WHEN** изменён компонент не на 1С
- **THEN** пункт справки относится к его README или описанию API

#### Scenario: Invalid rules
- **WHEN** правила содержат неизвестный режим или неверный адрес
- **THEN** завершение называет поле и источник до внешних записей; разработка и проверки продолжают работать

### Requirement: Older workflow stays compatible

Каталог с правилами завершения MUST читаться предыдущей версией workflow без ошибки.

#### Scenario: Older installed project
- **WHEN** проект со старой версией получает новый каталог
- **THEN** его команды и настройки MCP работают как прежде
