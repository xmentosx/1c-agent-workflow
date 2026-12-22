# Передача контекста для продолжения component-project-model

Дата подготовки: 2026-12-22

## Цель работы

Нужно расширить `1c-agent-workflow` с модели «один проект = одна обязательная 1С-конфигурация» до модели проекта с несколькими равноправными компонентами. Компонентами могут быть несколько конфигураций или расширений 1С, HTML/JS внутри 1С, Rust native-компонент, Python/Go/Rust-сервис или самостоятельное веб-приложение.

Ключевое требование совместимости сохраняется. Обычный существующий проект без явной карты компонентов должен инициализироваться и работать по прежнему сценарию с одной 1С-компонентой. Новая модель не должна требовать Jenkins, GitLab, удалённого MCP или доступной 1С-базы, если выбранный локальный маршрут может выполнить задачу без них.

## Где продолжать работу

- Канонический репозиторий: `C:\Users\xment\OneDrive\Документы\1c-agent-workflow`
- Изолированный worktree этой задачи: `C:\Users\xment\.codex\worktrees\component-model-implementation\1c-agent-workflow`
- Рабочая ветка: `codex/component-model-implementation`
- Последний коммит ветки: `377b8281129d3c338c7c4a4be614f91000a599d3` (`Route repository transfer by component provider`)
- База очереди и `origin/develop`: `e202b230be7a4ff794b9396c980de38fb7d53b18`
- OpenSpec change: `openspec/changes/component-project-model`
- Основные документы change: `proposal.md`, `design.md`, `tasks.md`, `inventory.md`
- Очередь source-delivery: `codex/component-model-implementation`

`D:\Git\pm5-plan-html` в этой работе не изменялся. Основной рабочий checkout в OneDrive не использовать для этой задачи, если он занят или содержит изменения. Для следующего вертикального среза создать отдельный worktree.

## Живой статус на момент передачи

- Worktree чистый.
- Ветка опережает `origin/develop` на 9 коммитов.
- `source-delivery -Action Status` показывает для этой очереди head `377b8281129d3c338c7c4a4be614f91000a599d3`.
- Последний зарегистрированный source candidate имеет статус `ready`, head `834e353994004bd0a883ea5ee5b48e523f926c2f`, tree `0e80cb0f31a4314ba94de24bcfb0180050e9e62a`, queue count `3`.
- Активной операции и попытки публикации нет.
- Последний Targeted run прошёл успешно на candidate `834e353994004bd0a883ea5ee5b48e523f926c2f`.
- `PublishDevelop`, продвижение в master и release не выполнялись.

Candidate может отличаться от текущего head ветки, потому что source-delivery фиксирует зарегистрированный снимок. Перед новой регистрацией всегда заново читать `scripts/source-delivery.ps1 -Action Status`.

## Архитектура, которую нужно сохранять

1. **Одна project branch и один worktree** остаются основным сценарием. Компоненты имеют изолированные source paths, runtime state, тесты, артефакты и базы 1С при необходимости.
2. **Legacy normalization.** Если `project.json` не содержит `components`, внутренняя модель строит один компонент `onec-main`. Старые поля остаются authoritative и не переписываются при обычном update-workflow.
3. **Provider per component.** Источник компоненты бывает `git`, `onec-storage` или `local`. Git-компонента не может выполнять команды хранилища. Компонента 1С с хранилищем сохраняет текущие lock, review и auto-commit маршруты.
4. **Context-first routing.** Перед изменением агент должен получить component context. Неоднозначный запрос требует выбора. Путь, репозиторий, инфобаза или MCP другой компоненты должны блокировать операцию до уточнения.
5. **Project manifest как lock.** Для Git-компонент нужны точные commits и source identity. Moving ref нельзя считать воспроизводимым result или release.
6. **Нет второго глобального coordinator.** Жизненный цикл ITL остаётся владельцем branch state, component state, locks, recovery и evidence. GitLab владеет refs и MR, Jenkins владеет CI result, хранилище 1С владеет storage versions, MCP владеет endpoint state.
7. **Standalone route явный.** Web, Python, Go и Rust-проект без 1С должен создаваться отдельным режимом и не задавать вопросы про source infobase, платформу, branch infobase, seed и хранилище.
8. **Недоступность внешних систем не должна ломать локальный маршрут.** Зависимое внешнее доказательство помечается `unverified` или `partial` с recovery action, а локальная работа продолжается.

## Что уже реализовано

### Фундамент и контекст

- Добавлена read-only модель компонентов и нормализация legacy-проекта в `onec-main`.
- Добавлены разрешение компоненты по id, path, repository, infobase и MCP.
- Добавлены guards владения, выбор компоненты и обработка неоднозначности.
- Для legacy-проекта новые обязательные вопросы не появляются.

Основные изменения находятся в `.agents/skills/1c-workflow/scripts/lib/agent-1c.components.ps1`, в quality contracts и в `tests/pester/ComponentProjectModel.Tests.ps1`.

### Источники и delivery

- Добавлены provider bindings для `git`, `onec-storage` и `local`.
- Для Git-компоненты добавлена read-only подготовка delivery, проверка scoped checkout, точного commit и receipt в игнорируемом `.agent-1c/component-delivery/`.
- Добавлен component manifest reader, который проверяет pinned Git commit. Объявленный commit при недоступном remote получает `pinned-unverified`, отсутствие commit блокируется.
- Добавлен `Get-ItlComponentDeliveryRoute`.
- Repository transfer для explicit component project теперь пропускает storage-команды только для provider `onec-storage`. Git и local останавливаются до внешнего transfer. Для multi-component без `-ComponentId` требуется явный выбор.

### Result integration

- `New-ResultManifest` умеет принять `ComponentManifest` и добавить поля `components` и `componentModel`.
- `Export-DevBranchResult` подставляет component manifest для explicit component project.
- Legacy result остаётся прежним по CF/CFE-пути.

## Ключевые коммиты

- `e83bb2e6` — `Add read-only component project model`
- `3260c319` — `Add component ownership guards`
- `e85ff164` — `Add component source provider bindings`
- `2b6265b6` — `Add scoped component delivery plan`
- `cb89b2c7` — `Register component delivery action`
- `7dfef240` — `Persist Git component delivery receipts`
- `5377a751` — `Add component commit manifest contract`
- `55f224f9` — `Include component commits in result manifests`
- `377b8281` — `Route repository transfer by component provider`

Изменения проверялись focused-тестами `ComponentProjectModel.Tests.ps1`. Последний зафиксированный результат — 11 passed, 0 failed. Последний зарегистрированный Targeted тоже passed.

## Что пока только частично сделано

Это важно не считать завершённым:

- `project.json` ещё не получает полный управляемый manifest обновлений внешних component commits.
- Нет полного раздельного delivery отчёта для смешанного Git/storage проекта.
- Push и MR для Git-компоненты не реализованы. Подготовка локального receipt не публикует commit.
- `itl-result` пока расширен частично. Нет отдельных per-component result-файлов и полноценного project manifest для всех маршрутов. Интеграция сейчас проходит через `Export-DevBranchResult`.
- Нет per-component runtime state, scoped refresh/load и независимых branch infobase lifecycle.
- `itl-check` ещё не умеет полноценно выбирать компоненты, сохранять доказательства по каждой и агрегировать partial без ложного утверждения, что проверены неизменённые компоненты.
- Нет standalone init/build/test/package/result adapters.
- Нет завершённого mixed pilot с 1С HTML/JS, Rust native и внешним сервисом.
- PM5 GitLab migration ADR 0011/0012 ещё не подключена к generic component lifecycle.
- Acceptance matrix, rollout и публикация накопленной очереди не выполнены.

## Официальный незавершённый план

Порядок брать из `openspec/changes/component-project-model/tasks.md` и не менять без отдельного архитектурного решения.

1. **3.3** — project manifest с точными external commits.
2. **3.4** — provider-specific delivery reports и сохранение storage review/lock маршрутов.
3. **3.5** — явный push/MR continuation с авторизацией и recovery без дублей.
4. **4.1** — per-component source, tests, artifacts и runtime state для нескольких 1С-компонент.
5. **4.2** — scoped refresh/load и интеграционный маршрут.
6. **4.3** — component-aware `itl-check` и evidence.
7. **4.4** — per-component result manifests и общий project manifest при полном сохранении legacy CF/CFE пути.
8. **5.1–5.3** — standalone и mixed проекты без обязательного запуска 1С.
9. **6.1–6.3** — интеграция PM5 GitLab migration, гибрид Git/storage и release/CI identity.
10. **7.1–7.3** — compatibility matrix, multi-1C/hybrid/standalone pilots, installed guidance и только после этого публикация develop queue.

Не отмечать задачу выполненной только потому, что есть read-only inventory или верхнеуровневые `components` в result. Критерии completion перечислены в каждом пункте `tasks.md`.

## Как продолжать следующему агенту

Перед изменением:

```powershell
Set-Location 'C:\Users\xment\.codex\worktrees\component-model-implementation\1c-agent-workflow'
git status --short --branch
git log -5 --oneline
pwsh -NoProfile -File .\scripts\source-delivery.ps1 -Action Status
Get-Content .\openspec\changes\component-project-model\tasks.md
```

Для нового вертикального среза:

1. Прочитать `docs/source-planning.md`, `docs/package-architecture.md` и нужные разделы `docs/local-quality-gate.md`.
2. Проверить текущую реализацию и owner до изменения контракта.
3. Работать в новом изолированном worktree, если это отдельная задача.
4. Добавить focused regression к изменяемому owner-коду.
5. Запустить `scripts/test.ps1 -Targeted` по обычному source workflow.
6. Создать один связный commit.
7. Зарегистрировать через `scripts/source-delivery.ps1 -Action RegisterChange`.
8. Проверить `Status` и только затем переходить к следующему срезу.

Для диагностики текущей реализации полезны:

```powershell
rg -n "Get-ItlProjectComponentManifest|Get-ItlComponentDeliveryRoute|ComponentManifest|Export-DevBranchResult|Assert-RepositoryTransferBranch" .agents tests openspec
```

Не использовать `Start-Process` напрямую для workflow-owned 1С-запусков, не менять `D:\Git\pm5-plan-html`, не останавливать процессы из других worktrees и не добавлять CMake, MSVC, SDK, GitLab, Jenkins или MCP как обязательные зависимости всех проектов.

## Граница публикации

Текущая работа находится в source-delivery queue, но не опубликована в `develop`. Публикация должна быть отдельным последним шагом после acceptance matrix и rollout. До этого можно продолжать разработку в текущем queue по одному вертикальному срезу, сохраняя legacy compatibility.
