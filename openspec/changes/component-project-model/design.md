# Design

## Context

Текущая конфигурация проекта содержит глобальные поля `exportPath`, `extensionsPath`, `testsPath`, `sourceInfoBase*`, `sourceUsesRepository` и один branch infobase context. Они обслуживают одну основную 1С-конфигурацию. Auxiliary contours добавляют дополнительные базы и source paths, но основной lifecycle, result и repository transfer остаются primary-centric.

Миграция PM5 в GitLab уже закрепляет GitLab `master` как источник веток для выбранных контуров, штатный XML-формат для конфигурации и расширений и сохранение старых хранилищ для ещё не переключённых продуктов. Этот дизайн расширяет источник и lifecycle на уровень компонента, не отменяя действующие решения PM5.

## Goals / Non-Goals

**Goals**

- Сделать компонентный контекст явным для агента и helper-команд.
- Сохранить точное поведение legacy-проекта с одной 1С-компонентой.
- Поддержать несколько равноправных 1С-компонентов в одной проектной ветке.
- Поддержать HTML/JS, Python, Go, Rust service и Rust native как компоненты с собственными проверками.
- Разрешить разные источники компонентов в одном проекте.
- Сохранить воспроизводимость через pinned commits, source identity и result manifests.
- Работать при недоступности необязательных Jenkins, GitLab, MCP или remote services, если текущая компонента может проверяться локально.

**Non-Goals**

- Автоматический перевод всех существующих проектов на новую схему.
- Одновременная запись одного компонента и в Git, и в хранилище 1С.
- Замена GitLab, Jenkins, MCP или 1С-хранилища вторым глобальным координатором.
- Принудительная публикация commit, push или MR без явного запроса.
- Автоматическое объединение конфликтующих XML-деревьев разных конфигураций.

## Decisions

### 1. Одна project branch с изолированным состоянием компонентов

Одна feature branch проекта и один worktree объединяют сквозную задачу. Каждый компонент получает собственные source paths, тестовые входы, runtime state и branch infobase при необходимости.

Отдельные ветки и worktrees на каждый компонент остаются разрешённым advanced-режимом для независимо выпускаемых продуктов, но не являются основным сценарием. Вариант с обязательной integration branch отклонён, потому что он усложняет сквозные задачи, требует дополнительного координатора и ломает простой путь пользователя.

### 2. Legacy normalization

Если в `.agent-1c/project.json` нет явного списка компонентов, workflow строит внутреннюю модель с одним компонентом `onec-main`. Существующие поля остаются источником совместимости. Их автоматическая миграция в новый формат не выполняется при обычном update-workflow.

### 3. Provider per component

Каждый компонент имеет `sourceProvider`.

- `git` содержит repository, path, ref и точный commit.
- `onec-storage` содержит хранилище, source infobase и transfer scope.
- `local` предназначен для локального или временного источника и требует явного закрепления перед release.

Для 1С-конфигурации Git source используется штатный XML-формат. Для PM5 конфигурация и связанные расширения могут находиться в одном GitLab-репозитории. Независимый сервис может находиться в отдельном репозитории.

### 4. Project manifest как интеграционный lock

Проектный manifest хранит точные commits внешних Git-репозиториев, source identity, component dependencies и совместимые результаты. Project `master` фиксирует стабильный набор компонентов. Task branch меняет только нужные component refs и source paths.

Submodule не становится основным механизмом. Он создаёт дополнительный HEAD и усложняет identity, recovery и агентские проверки. П pinned commit в manifest даёт тот же контроль с меньшим количеством Git-состояния.

Точная идентичность Git-компоненты определяется так:

- Компонента без `repository` и `repositoryPath` находится в репозитории проекта. Её идентичность задаёт commit проекта, отдельный pin не нужен и не допускается.
- Для внешней компоненты `component-pin` записывает в `project.json` полный commit id текущего HEAD её локального репозитория. Имя ветки, тег и сокращённый id отклоняются при экспорте результата.
- Если объявлен только удалённый `repository`, commit проекта никогда не подставляется вместо него. Полный pin получает статус `pinned-unverified`.
- `paths` заданы относительно проекта. Если путь лежит вне репозитория компоненты, он читается относительно этого репозитория.
- Незакоммиченные изменения в `paths` дают статус `modified`, отсутствие пути в commit даёт `path-not-in-commit`. Квитанция и pin в этих случаях не создаются, а manifest сохраняет честный статус с предупреждением.

### 5. Context-first agent routing

До изменения файлов агент получает component context. В нём видны component id, type, source provider, repository, source paths, runtime, tests, dependencies и artifact route. Неоднозначный запрос требует выбора компонента. Изменение пути, принадлежащего другой компоненте, останавливает operation до уточнения.

Проверки, MCP и базы 1С выбираются по component context. Для legacy-проекта component id не показывается в обычном пользовательском потоке.

### 6. Component-specific delivery

Git-компонент проходит task branch, component checks, commit, push и MR. Для внешнего repository проектный manifest затем обновляет pinned commit. Компонент `onec-storage` использует существующие lock, review и auto commit команды. Не-1С-компонент не может попасть в storage route.

`itl-result` остаётся экспортом и доказательством. Для multi-component проекта он создаёт per-component manifests и общий project manifest. Legacy-проект получает прежний CF/CFE report.

Маршрут хранилища выбирается так:

- Команды захвата и переноса работают только с компонентой `onec-storage`, которой принадлежит `src/cf`. Она выбирается без `-ComponentId`, даже если компонент несколько. Другая 1С-компонента с хранилищем получает отказ, чтобы её перенос не попал в хранилище основного контура.
- Если компоненты объявлены, подключение к хранилищу определяет provider основной компоненты, а не `sourceUsesRepository`. Проекты без `components` сохраняют прежнюю настройку.
- `component-delivery-report` читает состояние у владельцев: перенос в состоянии ветки, Git-квитанцию и pin. Отдельная копия состояния не хранится. Ошибка одной компоненты не скрывает отчёты остальных. Публикация показывает последний подтверждённый push этого коммита без обращения к сети.

Публикация Git-компоненты устроена так:

- `component-publish` без `-ConfirmComponentPush` не обращается к сети и показывает репозиторий, ветку и коммит. С этим параметром отправляется ровно тот коммит, на который выдана квитанция. Принудительная отправка не используется.
- Доставку подтверждает ссылка в удалённом репозитории, а не код завершения push. Повтор после обрыва находит уже принятый коммит и ничего не отправляет.
- Merge request создаётся через push options GitLab, отдельный токен API не нужен. Если сервер их не поддерживает, результат содержит адрес для ручного создания.
- Для компоненты в репозитории проекта push переносит всю ветку проекта. Команда сообщает об этом до согласия.

### 7. Explicit standalone route

Обычный `init-project -InitMode wizard` сохраняет текущие вопросы для 1С-проекта. Standalone и mixed routes выбираются отдельным пользовательским запросом или явным JSON/project kind. В standalone route нет source infobase, platform question, branch infobase, 1С seed и storage operations.

### 8. Existing owner reuse

Lifecycle ITL остаётся владельцем branch state, component state, locks, recovery и evidence. GitLab владеет refs и MR, Jenkins владеет CI result, 1С-хранилище владеет storage versions, а MCP владеет своим endpoint state. Второй глобальный coordinator не создаётся.

До реализации per-component locks, branch state и aggregate result нужен архитектурный checkpoint по `docs/package-architecture.md`. Реализация должна расширять существующих владельцев или явно ограничивать scope, а не добавлять теневую очередь.

## Source and branch model

### Monorepo

Одна project branch содержит несколько компонентных каталогов. Это основной вариант для тесно связанных 1С-конфигураций, расширений и интеграционных tests.

### Polyrepo

Каждый компонент имеет отдельный repository. Project branch хранит pinned commit. Component branch может иметь имя `feature/<task>/<component-id>`. Интеграционная проверка выполняется по проектному manifest.

### Hybrid recommendation

Для PM5 конфигурацию и выпускаемые вместе расширения хранить в одном GitLab-репозитории. Web, Python, Go и Rust-компоненты хранить отдельно, если у них независимый lifecycle или toolchain. Проектный repository хранит manifest, интеграционные tests и deployment contract.

## Risks / Trade-offs

- **Агент выберет неправильный компонент** → явный context, path ownership, обязательный выбор при неоднозначности и hard guard на runtime/source.
- **Legacy-проект изменит поведение при update** → отсутствие components означает внутренний `onec-main`, старые поля и команды остаются authoritative.
- **Git и storage начнут записывать один компонент одновременно** → provider-specific capability и запрет смешанного write route до явного migration transition.
- **Внешний repository изменится после теста** → pinned commit, source identity и manifest проверяются перед result и release.
- **Недоступен внешний GitLab/Jenkins/MCP** → локальный component route продолжает работу, а зависимая проверка получает `unverified` или `partial` с коротким recovery action.
- **Состояние компонентов разрастётся** → хранить per-component state в существующем lifecycle ownership и не создавать проектную глобальную очередь.

## Migration Plan

1. Зафиксировать и проверить legacy normalization на обычном PM5-проекте.
2. Ввести read-only component inventory и context report без изменения lifecycle.
3. Добавить source provider contract и Git delivery receipt для одного Git-компонента.
4. Перевести PM5 pilot на GitLab source для основной конфигурации и связанных расширений, сохранив storage route для других контуров.
5. Реализовать per-component checks, result и project manifest.
6. Реализовать standalone init и lifecycle.
7. Добавить несколько равноправных 1С-компонентов с отдельными базами и source roots.
8. Провести mixed pilot с 1С, HTML/JS, Rust native и внешним service.
9. Публиковать каждый этап обычным source-delivery route. Rollback для legacy возвращает предыдущий workflow package. Rollback component model выключает только новый explicit project kind и не переписывает legacy projects.

## Open Questions

Нет вопросов, меняющих выбранную архитектуру. Точные имена новых helper actions, формат component manifest и состав CI receipt уточняются в отдельных задачах реализации без изменения описанных контрактов.

