# Spec Delta

## Purpose

Кладёт готовую сборку компонента в макеты 1С так, чтобы её происхождение было известно, а чужая правка не терялась.

## ADDED Requirements

### Requirement: Only a recorded build is embedded

`component-embed` MUST записывать только файлы успешной сборки текущих исходников и MUST сохранять в `project.json` её коммит и контрольную сумму каждого файла.

#### Scenario: Sources changed after the build
- **WHEN** после сборки изменились исходники или её файлы
- **THEN** макеты не меняются, названа команда `component-build`

#### Scenario: Developer without the build tools
- **WHEN** в ветке нет репозитория и инструментов компонента
- **THEN** `component-status` показывает встроенный коммит и версию, работа с 1С не требует этих инструментов

### Requirement: Foreign template content is preserved

Команда MUST остановиться до записи, если содержимое макета не записано ею и отличается от сборки. Замена MUST выполняться только по явному параметру и сохранять копию.

#### Scenario: Template edited in Designer
- **WHEN** после встраивания макет изменили в Конфигураторе и собрали новую версию
- **THEN** макет остаётся прежним, пользователь видит путь и оба способа продолжить

#### Scenario: Next build
- **WHEN** макет содержит предыдущую встроенную сборку
- **THEN** новая записывается без вопроса

### Requirement: Stored as Designer stores it

Текст MUST записываться так, чтобы последующая выгрузка из 1С не меняла файл. Разница только в BOM и переводах строк MUST NOT считаться правкой.

#### Scenario: Round trip
- **WHEN** макет загружен в базу и выгружен обратно
- **THEN** файлы совпадают побайтно

### Requirement: Version in the template name

Для макета с версией в имени смена версии MUST переименовать существующий объект с сохранением UUID и назвать файлы, где осталось прежнее имя.

#### Scenario: New version of a native part
- **WHEN** версия изменилась с 0.6.11 на 0.7.0
- **THEN** остаётся один макет с именем новой версии, загрузка в базу проходит

#### Scenario: Write failure
- **WHEN** запись прервалась ошибкой
- **THEN** все файлы возвращены к прежнему виду

### Requirement: Check reports a build that is not embedded

Проверка компонента MUST NOT быть пройденной, пока макеты содержат другую сборку.

#### Scenario: Built but not embedded
- **WHEN** сборка и её тесты прошли, а макет прежний
- **THEN** статус частичный и названа команда `component-embed`
