# Spec Delta

## Purpose

Позволяет править конфигурацию или расширение в 1С:EDT и вести их через обычную ветку, проверку и результат.

## ADDED Requirements

### Requirement: Export from the EDT project

`component-edt-export` MUST выгружать объявленный проект EDT и менять в исходниках только отличающиеся файлы.

#### Scenario: One module changed
- **WHEN** в EDT изменён один модуль
- **THEN** в исходниках меняется один файл, загрузка в базу остаётся частичной

#### Scenario: Nothing changed
- **WHEN** проект EDT и исходники совпадают с последней выгрузкой
- **THEN** EDT не запускается, файлы не меняются

#### Scenario: EDT fails
- **WHEN** EDT вернула ошибку, даже если записала часть файлов
- **THEN** исходники не меняются, пользователь видит сообщение EDT и путь к журналу

### Requirement: Extension with adopted forms

Расширение с заимствованными формами MUST выгружаться вместе с проектом EDT своей конфигурации. Без него команда MUST остановиться до запуска EDT.

#### Scenario: Configuration project is not declared
- **WHEN** у расширения есть заимствованная форма, а у конфигурации нет `edtProject`
- **THEN** исходники не меняются, названы формы и недостающее объявление

### Requirement: Changes made past EDT are preserved

Команда MUST остановиться до записи, если исходники изменены не ею. Замена MUST выполняться только по явному параметру и сохранять копии.

#### Scenario: Module edited in Designer
- **WHEN** модуль изменён через базу или вручную
- **THEN** он остаётся прежним, пользователь видит список расхождений

### Requirement: Outdated export is visible

Компонент MUST NOT считаться проверенным, пока его проект EDT новее исходников. Для этого EDT не требуется.

#### Scenario: Developer without EDT
- **WHEN** на компьютере нет EDT
- **THEN** состояние видно, проверка и передача выгруженных исходников работают

### Requirement: The check stops on edits that were not exported

`/itl-check` MUST остановиться до загрузки в базу, если проект EDT новее исходников компонента, и назвать команду выгрузки. Независимые компоненты MUST проверяться дальше.

#### Scenario: Export and repeat
- **WHEN** проверка остановлена, агент выгрузил правки и повторил её
- **THEN** новый код загружен и проверен

#### Scenario: No EDT on this computer
- **WHEN** пользователь согласился проверить прежние исходники и указан `-AllowOutdatedEdt`
- **THEN** проверка выполняется, компонент не считается проверенным

### Requirement: Safe declaration

Объявление MUST отклоняться для хранилища 1С, папки вне проекта и общей папки двух форматов.

#### Scenario: Storage-owned extension
- **WHEN** источником расширения остаётся хранилище 1С
- **THEN** объявление отклонено, названа смена источника на Git
