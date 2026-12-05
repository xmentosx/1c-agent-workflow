# Выделенная машина vibecoding1c MCP

Эта инструкция описывает установку и эксплуатацию общей LAN-машины, которая поднимает remote `vibecoding1c` MCP endpoints и публикует сведения о них в GitLab registry repo.

Машина не требует установленного Codex, Kilo Code, workflow agent или конкретного рабочего 1C-проекта. Она работает как отдельный хост Docker-контейнеров и registry publisher.

Каноническое описание инструментов и переменных MCP: [документация OneRPA по MCP-серверам 1С](https://docs.onerpa.ru/mcp-servery-1c).

### Обновления Linux VM dev-karimov-new

Перед заменой образов прочитайте постоянный контракт [hosts/dev-karimov-new в приватном GitLab-дистрибутиве](http://gitlabserv01.itland.local/root/MCP-vibecoding1c/-/tree/main/hosts/dev-karimov-new). Его установленный вход — `/opt/itl-mcp/host-upgrade/upgrade.py`; подробные команды и продолжение после отказа находятся в соседнем `README.md`. Этот владелец использует существующий watchdog lock, защищает тома, модели, nightly, настройки Neo4j/Graph и требует изолированную квалификацию Code crash/resume для каждого нового pin. Временный handoff агента не нужен; полный файл исправления от старого образа нельзя переносить без подтверждения совместимости. Windows installer ниже не управляет этой Linux VM.

## Что получается

После `setup` на выделенной машине будут:

- склонирован или обновлен приватный GitLab-дистрибутив `MCP-vibecoding1c`;
- склонированы или обновлены XML-выгрузки конфигураций из `sourceRepo` или прочитаны локальные XML-выгрузки из `sourcePath`;
- сгенерирован `Report.txt` через `norkins/metadata` для каждой конфигурации;
- запущены общие `vibecoding1c` MCP servers;
- запущены config-specific `code` и `graph` MCP servers для указанных конфигураций;
- опубликован `registry.json` в GitLab registry repo.

В GitLab попадает только endpoint/freshness metadata. Лицензионные ключи, API tokens, Mantis tokens, пароли ИБ и локальные пути хоста в registry попадать не должны.

## Репозитории

Обычно используются три группы GitLab repositories:

```text
MCP-vibecoding1c
  Приватный дистрибутив vibecoding1c MCP. Читается выделенной машиной.

MCP-vibecoding1c-registry
  Registry repo. Выделенная машина пишет сюда registry.json.

<project>-config-dump
  XML-выгрузка конфигурации 1C. Читается выделенной машиной для code/graph indexes.
```

Если в организации используются другие URL, укажите их в `host.config.json`.

## Требования к машине

На выделенной машине должны быть доступны:

- Windows PowerShell;
- Git;
- Docker и доступ к `docker info` от пользователя, который запускает скрипт;
- Python;
- доступ в GitLab для чтения `distributionRepo` и `sourceRepo`, если конфигурация берется из Git;
- установленная платформа 1C на машине, если используется ручной `dump-config`;
- доступ к исходной ИБ и 1C-хранилищу, если используется ручной `dump-config`;
- доступ в GitLab для commit/push в `registryRepo`;
- DNS или статическое имя, доступное разработчикам по LAN;
- открытые входящие TCP-порты из `portRanges`.

Рекомендуется заранее настроить Git identity:

```powershell
git config --global user.name "ITL MCP Host"
git config --global user.email "mcp-host@itland.local"
```

## Установка

Склонируйте workflow repo на выделенную машину:

```powershell
git clone https://github.com/xmentosx/1c-agent-workflow.git D:\ITL\1c-agent-workflow
cd D:\ITL\1c-agent-workflow\vibecoding1c-mcp-host
```

Создайте рабочий конфиг:

```powershell
Copy-Item .\host.config.example.json .\host.config.json
notepad .\host.config.json
```

Настройте поля:

```json
{
  "hostId": "vibecoding1c-mcp-host-01",
  "baseUrl": "http://vibecoding1c-mcp-host-01.itland.local",
  "distributionRepo": "http://gitlabserv01.itland.local/root/MCP-vibecoding1c.git",
  "registryRepo": "http://gitlabserv01.itland.local/root/MCP-vibecoding1c-registry.git",
  "stateRoot": "D:/ITL/MCP/vibecoding1c",
  "pythonPath": "C:/Python312/python.exe",
  "secrets": {
    "ONEC_AI_TOKEN": "<local-1c-assistant-token>"
  },
  "helpSearchServer": {
    "platformVersion": "8.3.24.1548",
    "platformBinPath": "C:/Program Files/1cv8/8.3.24.1548/bin"
  },
  "sslSearchServer": {
    "bspVersion": "3.1.10"
  }
}
```

Ключевые поля:

- `hostId`: уникальное имя выделенной машины в registry.
- `baseUrl`: HTTP base URL, который видят рабочие станции разработчиков.
- `distributionRepo`: приватный repo с `vibecoding1c` MCP distribution.
- `registryRepo`: repo, куда будет записан `registry.json`.
- `stateRoot`: постоянный локальный каталог для checkout, runtime state и generated files.
- `pythonPath`: путь к реальному Python 3 executable для `norkins/metadata`; можно оставить `python`, если PATH точно указывает на рабочий Python.
- `secrets.ONEC_AI_TOKEN`: локальный ключ 1C Напарника для `1CCodeChecker`; рабочий `host.config.json` не коммитится.
- Для `codechecker` setup собирает локальный overlay поверх закреплённого upstream image digest. Overlay
  применяет общий ограниченный retry временных сетевых обрывов к безопасным prompt/direct операциям:
  каждая обычная попытка использует новую сессию, а продолжение `ask_1c_ai` сохраняет reused session.
  Direct mode, формат upstream-вызовов и `assistant_uuid` не изменяются; постоянные ошибки не повторяются.
  Существующий `check_1c_code` сохраняет прежний контракт и комбинированную проверку. Отдельный
  `check_1c_logic(code)` выполняет только prompt-анализ логики, потенциальных ошибок и
  производительности: он не вызывает Syntax MCP, не проверяет стиль и не принимает подтверждение
  результата внешней синтаксической проверки.
  Overlay пишет content-safe JSON-телеметрию `itl.codechecker.telemetry.v1`: начало и итог
  `check_1c_code` / `check_1c_logic` / `review_1c_code`, direct/prompt этапы и каждую upstream-попытку. В лог не попадают
  текст кода, prompt или ответ — только размеры, SHA-256 точного UTF-8 snapshot, режим,
  outcome, attempt и `elapsedMs`. Hash позволяет увидеть повторную проверку неизменившегося
  кода, но не раскрывает его содержимое.
- `helpSearchServer.platformVersion`: версия платформы 1C для `HelpSearchServer`.
- `helpSearchServer.platformBinPath`: локальный каталог `bin` платформы 1C для `HelpSearchServer`.
- `sslSearchServer.bspVersion`: версия БСП для `SSLSearchServer`.
- `embedding`: endpoint и модель embedding-сервиса, которые увидят Docker containers.
- `portRanges.globalStart`: первый порт для global MCP servers.
- `portRanges.projectStart`: первый порт для config-specific MCP servers.
- `enabledServers.global`: global servers, обычно `docs`, `templates`, `syntax`, `codechecker`, `ssl`, `bookstack`, `mantis`.
- `enabledServers.project`: project/config servers, обычно `code`, `graph`.
- `toolsListProxy`: прозрачное сокращение `tools/list` для всех постоянно размещённых MCP;
  branch-local on-demand MCP в список не входят. Proxy заменяет только утверждённые верхнеуровневые
  routing-card при совпадении хеша исходного описания. Вложенные описания JSON Schema, а также
  неутверждённые или изменившиеся описания передаются без изменений. `tools/call`, сессии, имена,
  annotations и ограничения JSON Schema не меняются.
  `GET /health` проверяет только процесс proxy, а `GET /ready` выполняет ограниченный MCP probe,
  проверяет upstream tool contract и закрывает созданную диагностическую stateful-сессию.
  Proxy начинает слушать до готовности upstream, а установщик повторяет `/ready` во время прогрева.
  Успешный probe сохраняет канонический upstream URL после redirect для последующих вызовов.
  Первый обычный MCP-запрос сам выполняет такую же single-flight readiness-проверку, поэтому
  агенту не нужно знать о `/ready` или вызывать его. Redirect upstream обрабатывается внутри
  proxy и не выдаётся внешнему клиенту. После transport-сбоя proxy может один раз повторить только
  `initialize` или `tools/list` после повторной квалификации; `tools/call` не повторяется.
  Readiness-проверка ограничена 30 секундами, а обычная пересылка запросов имеет отдельный
  300-секундный таймаут. Клиентские конфиги получают тот же предел для tool-вызовов, поэтому
  долгий штатный поиск или review не превращается в ложную недоступность MCP.
  Публикация выполняется только после успешной MCP-квалификации.
  После первоначального setup используйте `-Action proxy`: действие работает по сохранённому
  host-state, не обновляет конфигурации, не перезапускает прямые MCP и не запускает индексацию.
  До сборки и замены proxy оно проверяет чистоту и актуальность host checkout, а также выполняет
  неинтерактивный `git push --dry-run` registry. Ошибка source drift или credentials останавливает
  действие до начала контейнерной транзакции.
  Все цели сначала квалифицируются; при любой ошибке контейнеры и host-state откатываются,
  а новые proxy URL не публикуются.
  Создаваемые installer прямые и proxy-контейнеры получают Docker policy
  `restart=unless-stopped`; при `start` и `reconcile` она также назначается существующим
  отслеживаемым контейнерам.
- `configurations`: список конфигураций 1C, для которых нужно поднять `code`/`graph`.

### Диагностика задержек Code Checker

На выделенной машине смотрите только структурированные записи нужного контейнера:

```powershell
docker logs --timestamps --since 2h itl-1c-codechecker 2>&1 |
    Select-String 'itl.codechecker.telemetry.v1'
```

Один `requestId` связывает `tool_start`, `stage_start` / `stage_end`,
`upstream_attempt_end` и `tool_end`. Поле `elapsedMs` в `tool_end` — полное время MCP-инструмента;
в `stage_end` — время direct syntax или prompt-анализа; повторные `upstream_attempt_end` показывают,
что задержка выросла из-за транспортного retry. `tool_start` без соответствующего `tool_end` позволяет
увидеть запрос без зафиксированного завершения; это само по себе не доказывает отмену. Для корреляции с задачей агента сравнивайте Docker
timestamp с `mcp_tool_call_end.duration` в локальном журнале Codex.

Modern overlay (включая stable с `manifestPath`) использует тот же общий модуль телеметрии.
`check_1c_logic` сохраняет обязательное прежнее строковое поле `result` в
structured output, равное `answer`, вместе с `truncation` и `sources`; это
аддитивное расширение прежней схемы, включая ответы об ошибке. Typed capacity
refusal сохраняет MCP `isError` и не превращается в обычный ответ.
Modern `check_1c_logic` выполняет один prompt-анализ через штатный `_send_prompt`.
Полный первый prompt из `05327cf7` сохранён без сокращений и переписывания:
SHA-256 `_itl_logic_prompt("")` — `d4185cc2429c75633005da9f9dfa7978a9e5b49e6d26c418d88fd8bfa868d98a`.
Он требует единого разбора достижимых путей, корректной семантики `Свойство`, его
отрицания и выходного параметра, короткого замыкания `И/Или`, остановки на первом
возврате/исключении, доказанного последствия и основания требования. Недостижимость,
константа, лишний guard, обычные чтения полей и неизвестные бизнес-правила сами по
себе не являются доказанными дефектами; performance требует механизма масштабируемых
затрат или замера. Запрет непроверенных исправляющих BSL/SQL и рекомендаций сохранён.

Код после `plugin_runtime.begin` ограничивается штатным InputBounder до сборки
prompt. Сохраняются `truncation`, `sources=[]`, обязательные `answer` и строковый
alias `result=answer`, включая возвращаемые ошибки. Typed capacity refusal, ошибки,
отмена, свежая дискуссия, OperationBudget, штатные transport retry и hooks не меняются.
`on_upstream_call` применяется к отправляемому анализу, итоговый answer hook — один раз
к полученному тексту. Один логический AI-проход не запрещает штатные транспортные
повторы: attempts телеметрии отражает фактические обращения к collector.

Обязательный reviewer, JSON rows renderer, проверка имён/свидетельств и понижение
статуса по буквальному совпадению requirement_quote/required_value удалены. Ответ
провайдера проходит только существующий штатный answer hook; overlay не дописывает
вердикт, не пересчитывает найденные ошибки и не превращает текст/JSON/пустой witness
в локальный отказ. `returned` не означает clean или доказанную корректность анализа.
Неизменный prompt по-прежнему просит доказательства у модели, но сервер не подменяет
семантическую проверку поиском строк.

Основание изменения — изолированное сравнение на 14 одинаковых примерах: целевой
вывод совпал у полного первого prompt в 13/14, у e50 с reviewer/квалификацией в 12/14.
Это один прогон, не статистическая гарантия. На R05 reviewer испортил правильный
собственный первый ответ; в независимом контракте неотрицательности оба AI-прохода
нашли 0 -> -1, а renderer снял ошибку из-за «неотрицательное»/«неотрицательным».
В 053 пустой witness функции без параметров также мог скрыть реальный дефект.
`single_pass_cases.json` сохраняет исходники и фактические provider ответы этих
регрессий; тесты проверяют их сохранность и отсутствие второго вызова. Они не
удостоверяют смысл каждого утверждения модели и не выдают ответ за проверенный.

Корпуса `logic_review_cases.json`, `predicate_polarity_cases.json` и
`unreachable_findings_cases.json` остаются offline-контролями единого prompt,
точных исходников и отсутствия подгонки по именам/ожиданиям. Oracle не отправляется
провайдеру. Регрессии renderer/reviewer заменены проверками нового согласованного
контракта; обрезка, ошибки/refusal, cancellation, retry/fallback и корреляция сохранены.
При отдельной live-приёмке нужны оба исходных варианта R05 и независимые контроли,
оценка всего текста и рекомендаций. Offline не доказывает качество модели; точная
модель/temperature/seed за Напарником в доступном API не раскрываются.
Нет новых настроек, migration, runtime authority или always-on контекста;
первый prompt занимает прежние 6607 символов без кода. Второй prompt и локальные
семантические барьеры отсутствуют; бюджет/capacity не расширяются.

Каждый MCP tool получает `requestId`, `tool_start` и один `tool_end` при штатном возврате,
ошибке или отмене. `inputSha256` — SHA-256 канонического JSON аргументов с defaults
(`ensure_ascii=False`, сортировка ключей, разделители `,`/`:`); `snapshotSha256` — точный
UTF-8 `code` или `question` до plugin/input policy. При `code` с `files` snapshot отсутствует:
hash аргументов с путями не удостоверяет прочитанные байты файлов. `upstreamInputSha256`
хеширует фактически переданный collector prompt или direct arguments после ограничений.
Сами аргументы, пути, код, prompt, ответы и сообщения исключений не логируются.

Modern `upstream_attempt_start/end` обрамляют существующие `collect_prompt` и
`call_capability`, включая штатный retry/fallback, с общим `requestId` и последовательным
`attempt`. `tool_end.attempts` считает эти вызовы, а не внутренние HTTP/poll запросы;
отказ до collector даёт ноль. Фактический путь указан в `stage` попытки; телеметрия
не читает конфигурацию для определения режима и не меняет retry, session или budget.
Terminal `outcome` принимает `returned`, `error`, `refused`, `cancelled`;
`returned` означает возврат результата инструмента, а не положительную оценку кода.
Отсутствующий `tool_end` при остановке процесса остаётся неизвестным исходом.

Modern Docker build использует контекст `vibecoding1c-mcp-host` и
`-f codechecker-beta-overlay/Dockerfile`. Корневой `.dockerignore` разрешает только
Dockerfile, patcher, проверяемые адаптеры с их тестами и общий
`codechecker-overlay/observability.py`; локальные конфиги
и runtime в контекст не входят. Legacy build сохраняет свой прежний контекст.

В закреплённом FastMCP 3.4.7 обработчик `LowLevelServer.run` не отменяет свою
группу обработчиков при завершении входного потока сессии. Build-time patch
`patch_fastmcp_lifecycle.py` восстанавливает `finally: tg.cancel_scope.cancel()`
из базового MCP SDK. Проверка AST и точной версии останавливает сборку при
изменившемся владельце; новая версия зависимости требует повторной квалификации.
При закрытии сессии отменяются только её вызовы, освобождаются upstream HTTP-поток
и guard дискуссии. Явная `notifications/cancelled` продолжает работать. Native-тесты
используют настоящий binary API client с in-memory upstream, включая независимую
сессию. Изменение не задаёт новый таймаут, retry или fallback.

Штатный [контракт CodeChecker](https://docs.onerpa.ru/mcp-servery-1c/servery/code-checker/konfiguraciya)
уже определяет единый `ONEC_AI_OPERATION_TIMEOUT` для SSE, повторов и fallback
и рекомендует укладывать его в таймаут MCP-клиента. `ONEC_AI_TIMEOUT` не
ограничивает SSE. Согласование этих настроек не заменяет отмену обработчика
после закрытия MCP-сессии. Наличие возможности в документации проверяется
отдельно от её наличия в выбранном digest образа.

Приёмка отмены должна наблюдать сигнал клиента: один лишь возврат timeout в
Codex не доказывает остановку сервера. В изолированном вызове через app-server
Codex Desktop 0.163.0-alpha.10.2 (`mcpServer/tool/call`, лимит 120 с, серверный
бюджет 300 с) клиент вернул timeout за 120012 мс без `notifications/cancelled`
или `DELETE`; upstream-вызов оставался активным. После завершения проверочного
клиента `DELETE` отменил его за 137156 мс от начала. Это подтверждает исправление
закрытия сессии, но не гарантированную отмену по timeout Codex. Следующий владелец
этой границы — MCP-клиент Codex: он должен передавать отмену конкретного запроса
при истечении своего лимита. Серверный deadline нельзя выводить из отсутствующего
сигнала или заменять новым фиксированным лимитом без изменения контракта.

`snapshotSha256` связывает проверки точного неизменившегося кода. Доступные FastMCP request/session/
client/task значения и `user-agent` записываются только как SHA-256; поля отсутствуют, если транспорт
их не предоставил. `mcpTaskSha256` означает MCP background task, а не задачу или thread Codex:
Codex task/thread id текущий MCP transport не передаёт. Proxy добавляет фиксированный безопасный
маркер `x-itl-mcp-proxy`, поэтому `transportPath=tools-list-proxy` доказан; значение
`direct-or-unmarked` не исключает другой немаркированный proxy. Top-level `fetch_its` создаёт
context-local `requestId`, связывающий его `mcp__knowledge-hub__Fetch_ITS` stage без global mutable
state. Автономные upstream-вызовы внутри 1C.ai за границей процесса этим способом не наблюдаются.

Для закреплённого CodeChecker `d598f990` общий direct/fallback budget уже принадлежит
поставщику: совместимый overlay проверяет точный текст функций владельца и сохраняет его политику.
На старом `7ce11d25` остаётся прежний перенос общего budget. Завершение ИТС наблюдает
только ACK подтверждённого `its.fetch`, передавая исходные байты native reader; он
сохраняет тайм-ауты, разбор потока и закрытие ресурсов. Docker build проверяет native
регрессии, включая разрыв UTF-8/CRLF по границам chunks. Публикация или переключение
рабочего сервера по-прежнему требует обычной отдельной квалификации владельца.

`errorClass` классифицирует direct-сбои без текста диагностики. Единственный специальный recovery —
одна повторная попытка с новой upstream-сессией для подтверждённого временного
`direct_missing_assistant_uuid`; после неё сохраняется прежний fallback. Остальные protocol/match
ошибки не получают нового retry и не меняют direct/standard mode.
- `mantisTicketServer.baseUrl`: URL Mantis, доступный выделенной машине.
- `mantisTicketServer.attachmentCachePath`: локальный cache оригиналов вложений Mantis.
- `mantisTicketServer.ocr`: включение OCR и языки, по умолчанию `rus` и `eng`.

Пример конфигурации из Git:

```json
{
  "configId": "trade",
  "title": "Trade configuration",
  "sourceRepo": "http://gitlabserv01.itland.local/team/trade-config-dump.git",
  "sourceBranch": "master",
  "mainConfigPath": "src/cf",
  "extensionPath": "",
  "reportFileName": "Report.txt"
}
```

Пример конфигурации из локальной XML-выгрузки:

```json
{
  "configId": "trade-local",
  "title": "Trade configuration from local dump",
  "sourcePath": "D:/ITL/MCP/vibecoding1c/sources/trade-local",
  "sourceLabel": "trade local dump",
  "mainConfigPath": "src/cf",
  "extensionPath": "",
  "reportFileName": "Report.txt"
}
```

Для `sourcePath` путь указывает на корень XML-выгрузки. Если файлы конфигурации лежат прямо в этой папке, задайте `"mainConfigPath": "."`; если в подпапке, например `src/cf`, укажите эту подпапку.

Для ручного обновления `sourcePath` из 1C-хранилища добавьте к конфигурации блок `dump`:

```json
"dump": {
  "platformPath": "C:/Program Files/1cv8/8.3.24.1548/bin/1cv8.exe",
  "infoBaseKind": "file",
  "sourceInfoBasePath": "D:/1C/Bases/trade-source",
  "sourceServerName": "",
  "sourceInfoBaseName": "",
  "ibUser": "",
  "ibPassword": "",
  "repositoryPath": "tcp://1c-repository/trade",
  "repositoryUser": "repository-user",
  "repositoryPassword": ""
}
```

Для server infobase задайте `"infoBaseKind": "server"`, `sourceServerName` и `sourceInfoBaseName`; `sourceInfoBasePath` можно оставить пустым.

`configId` потом выбирает разработчик при подключении remote `code`/`graph` MCP. Даже если конфигурация одна, выбор должен быть явным.

## Секреты

Рабочий `vibecoding1c-mcp-host/host.config.json` добавлен в `.gitignore`, потому что может содержать локальные пути, пароли ИБ/хранилища, `ONEC_AI_TOKEN`, BookStack tokens и `MANTIS_API_TOKEN`. Не коммитьте этот файл и не публикуйте его содержимое в registry repo.

Лицензионные ключи и другие секреты держите только на выделенной машине:

- в `config.env` внутри checkout приватного `MCP-vibecoding1c` distribution;
- в локальном `vibecoding1c-mcp-host/host.config.json`;
- или в локальном окружении пользователя/службы, которая запускает Docker.

`registry.json` должен содержать только URL endpoints, scope/config metadata, health и freshness hashes.

## Первый запуск

Для проверки сгенерированных путей и payload можно выполнить dry run:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action setup -ConfigPath .\host.config.json -DryRun
```

Для реального запуска:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action setup -ConfigPath .\host.config.json
```

Чтобы настроить, запустить и опубликовать только BookStack MCP, не трогая остальные серверы:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action setup -ConfigPath .\host.config.json -ServerId bookstack
```

Чтобы настроить, запустить и опубликовать только Mantis ticket MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action setup -ConfigPath .\host.config.json -ServerId mantis
```

Для локального CPU semantic search достаточно оставить общий embedding model:

```json
"embedding": {
  "model": "intfloat/multilingual-e5-base"
}
```

BookStack MCP получит `EMBEDDING_MODEL`, использует общий cache `<stateRoot>\model-cache`,
смонтированный в контейнер как `/app/model_cache`, и загрузит модель локально через
`sentence-transformers`. Если в `embedding` задан `apiKey`, BookStack MCP вместо этого
использует OpenAI-compatible `/embeddings` endpoint.

BookStack и Mantis MCP работают в stateless HTTP mode. После пересоздания их контейнеров
существующий клиент может продолжить вызовы без `/reload`; proxy при этом остаётся прозрачным.

`setup` делает полный цикл:

1. Проверяет `git`, `docker`, `python`.
2. Обновляет `distributionRepo`.
3. Читает `vibecoding1c-mcp.manifest.json` из distribution checkout.
4. Обновляет XML dump repositories из `sourceRepo` или читает готовые локальные XML dump folders из `sourcePath`.
5. Генерирует `Report.txt` и fingerprints.
6. Запускает Docker containers.
7. Записывает host state под `stateRoot`.
8. Клонирует или обновляет `registryRepo`.
9. Записывает `registry.json`.
10. Делает commit `publish vibecoding1c MCP registry` и `git push`, если registry изменился.

`setup` не запускает выгрузку из 1C. Если `sourcePath` должен обновляться из базы, сначала выполните ручной `dump-config`.

### Последовательный переход на beta MCP

Дистрибутив `MCP-vibecoding1c` хранит beta в каталоге `beta/`; корневой `config.env`
содержит ключи обоих каналов. Публичные имена и URL остаются прежними. Основной
контейнер beta получает суффикс `-beta`; одновременно со старым основным контейнером
он не работает. Существующий proxy остаётся на публичном порту во время замены.
Для CodeChecker host собирает локальный beta overlay поверх закреплённого digest
поставщика: он сохраняет инструмент `check_1c_logic`, отсутствующий в новом образе.
Logic overlay ограничивает поле `code` через существующий `InputBounder` до сборки
prompt и возвращает `AnswerResult` с `truncation` и `sources`, как другие modern
инструменты. Собранный prompt не проходит повторно через лимит `ask_1c_ai`;
закрывающий fence сохраняется, а обрезка кода остаётся явно видимой клиенту.
Публичный proxy CodeChecker сохраняет прежние текстовые ответы и поле
`structuredContent.result`, оставляя доступными новые типизированные поля beta.
Публичный proxy Docs сохраняет прежнюю `outputSchema` с обязательным строковым
`result` для `docsearch` и `docinfo` и заполняет `structuredContent.result` из
текстового ответа beta. Перед публикацией registry cutover проверяет реальный
вызов `docsearch`; несовместимый ответ запускает автоматический откат.

Для beta Templates инструменты `add_template` и `plugin_reload` выключены по
умолчанию. Если оператор разрешил прежние пишущие вызовы, задайте
`templatesSearchServer.enableWriteTools: true` и локальный
`secrets.MCP_OPERATOR_TOKEN` (не менее 32 символов и 8 разных) в игнорируемом
`host.config.json`. Host передаёт beta `MCP_ENABLE_WRITE_TOOLS=true`, а proxy
читает производный файл токена из `stateRoot/beta-proxy-secrets` только для
этих двух вызовов. Явный `Authorization` клиента проходит без замены; при его
отсутствии proxy добавляет сохранённый токен. Неверный явный токен не заменяется
и отклоняется beta. Токен не попадает в клиентский конфиг и registry.

Для каждого сервера сначала выполните чтение текущего состояния и MCP-контракта:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action beta-preflight -ConfigPath .\host.config.json -ServerId docs
```

Для проектного сервера укажите также `-ConfigId pm5corp` (или другой точный
`configId`). Затем переключайте **по одному серверу**:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action beta-cutover -ConfigPath .\host.config.json -ServerId docs
```

Команда держит `host-maintenance.lock`, заранее проверяет GitLab registry и образ,
останавливает старый контейнер, создаёт отдельную копию данных CodeMetadata,
Templates или Graph, запускает beta на прежнем прямом порту и сверяет все старые
имена инструментов и обязательные аргументы. Help и SSL строят новые индексы;
для них команда ждёт HTTP `/ready`, а не только открытия MCP-порта. Ожидание
MCP-готовности и `/ready` Docs суммарно ограничено тремя часами: при 25 536
документах и измеренном темпе около трёх документов в секунду двух часов
недостаточно. Для Syntax
задан `FULLINDEX=false`. После проверки команда меняет proxy с сохранением старого
экземпляра до публикации registry. При ошибке восстанавливает старые контейнеры,
proxy и запись host-state. Старые контейнеры и старые базы остаются для отката.

Копии больших баз CodeMetadata и Graph не пересчитываются ради отдельного теста.
Для этих серверов preflight требует завершённой текущей индексации; после запуска
beta проверяет, что новая индексация не началась. CodeMetadata также сверяет
число записей в коллекциях до и после переключения.
Если beta не принимает их формат, команда не должна запускать полную индексацию
неявно: устраните несовместимость на копии либо вернитесь к старой версии. После
каждого переключения проверьте `status`, безопасный вызов MCP-инструмента и запись
в GitLab registry. Ночной индексатор и watchdog используют выбранный в host-state
канал; `setup` и `start` не возвращают старый контейнер после успешного перехода.

#### Явное построение новых beta Code/Graph на другой embedding-модели

После согласования переиндексации можно задать отдельный профиль только для
**beta Code/Graph**; stable-серверы и остальные beta-серверы его игнорируют:

```json
"betaProjectIndex": {
  "generation": "qwen3-4096-v1",
  "embedding": {
    "credentialFile": "E:/MCP/secrets/openrouter/credential.json"
  }
}
```

Файл credentials вне Git содержит `apiBase`, `apiKey`, `model`. Для OpenRouter
это `https://openrouter.ai/api/v1` и `qwen/qwen3-embedding-8b`. Ограничьте права
чтения учётной записью оператора и SYSTEM. Preflight передаёт Bearer-ключ и
проверяет `/embeddings/models`; для обычных OpenAI-compatible endpoints остаётся
`/models`. Успех каталога не заменяет отдельный короткий реальный POST
`/embeddings` перед согласованной массовой индексацией.

Этот профиль разрешает построение индекса с нуля вместо копирования старого
формата. `beta-cutover` создаёт отдельные именованные Linux Docker volumes:
`<beta-container>-<generation>-index` для Code, `-neo4j` и `-state` для Graph.
Generation привязана метками к хосту, конфигурации, серверу и модели. Повтор
свою generation сохраняет; чужие метки/модель или bind options блокируют запуск.
Продолжение — восстановить нужный том либо явно выбрать новую generation;
команда не очищает и не удаляет существующие тома. Обычный `start` отказывается
неявно создавать пропавшую базу. `null`/отсутствие профиля сохраняет прежний
переход с копией индексов и запретом смены модели.

Для Graph beta каталог compose/`.env` выбирается по отдельному имени контейнера,
а публичное MCP-имя остаётся прежним. Stable runtime-файлы сохраняются. Файл
beta `.env` получает ACL только для оператора и SYSTEM до записи ключа; отказ
ACL оставляет новый файл пустым и не запускает compose. Устраните права в
принадлежащем оператору beta-каталоге и повторите штатный `beta-cutover`;
не ослабляйте ACL stable и не используйте повышение привилегий.

Linux volumes хранятся в диске данных Docker Desktop. Проверьте его физический
путь и свободное место Windows, а также `df` внутри контейнера: виртуальная
ёмкость WSL не гарантирует место для роста VHDX. Размещение VHDX на `E:` сохраняет
Linux-файловую систему; bind папки `E:` непосредственно в `/app/chroma_db` —
другой способ хранения. Автоматического переноса диска Docker нет.

Сначала выполните canary одной конфигурации: оцените объём/токены, лимит ключа,
место для старой и новой базы и временных файлов; выполните обычные
`beta-preflight`, затем `beta-cutover`. Существующий maintenance lock и правило
«old main остановлен до beta main» сохраняются. До готовности публичный URL может
возвращать 503. MCP и завершение новой индексации суммарно ограничены двумя
часами; после таймаута разберите причину до новой попытки. На ошибке работает
прежний rollback к нетронутым stable-данным; beta volumes сохраняются для анализа.

Code проверяет сохранение покрытия модулей, объектов и форм плюс непустые
коллекции: количество векторных чанков может измениться вместе с токенным
бюджетом модели. При свежем поколении объекты сравниваются по полным именам:
координатор читает SQLite `objects` только для чтения из работающего stable
перед остановкой и из опубликованного beta-поколения после готовности (до 60 секунд
на чтение). Число прочитанных строк должно совпадать со `stats`. Ошибочные строки
старого report-парсера, не являющиеся квалифицированными идентификаторами 1С,
не задают покрытие; в новом поколении такие строки запрещены. Формы сравниваются
по имени объекта, имени формы и пути из `form_index.db`, также с проверкой числа
строк против `stats`. Старый report/index может содержать удалённые исходники:
каждое отсутствующее в beta полное имя проверяется независимо от нового парсера
по текущему XML. Удаление корневого объекта подтверждается отсутствием файла и
объявления в `Configuration.xml`; вложенного — отсутствием элемента в XML родителя.
Старый дубль регистра допустим только при наличии канонического XML-имени в beta.
Для отсутствующей формы требуется явный file-not-found, новые формы должны иметь
существующий source-файл. Потеря существующего объекта или формы блокирует переход
даже при росте общего числа строк. Неизвестная структура, неоднозначный XML,
ошибки доступа/чтения/разбора и изменение проверяемых исходников блокируют переход;
они не считаются удалением. Проверка читает только различия и перепроверяет
использованные XML/пути перед публикацией, не запускает индексатор и не меняет базы.
На сохранённом поколении pm5 проверка 520 различий объектов и 21 различия форм
заняла 5,6 секунды: 10 XML и 157 путей, без повторного обхода объявлений конфигурации
для каждого реквизита (первый диагностический вариант занимал 168 секунд).
При расхождении восстановите согласованный export либо исправьте парсер, затем повторите `beta-preflight` и
`beta-cutover` с сохранённым томом; не снижайте baseline и не очищайте поколение.
Для перехода без смены модели остаётся прежнее сравнение числа
записей. Для beta Code установщик задаёт штатный `MCP_STRUCTURED_CONTENT=true`:
это сохраняет прежние JSON-объекты в `structuredContent` и чтение `stats`
проверкой готовности; beta по умолчанию возвращает только текстовый JSON.
При `true` текст сохраняется и дополнительно передаётся JSON-объект: автоматические
клиенты читают поля напрямую, но сетевой ответ содержит две копии данных. Влияние
на контекст модели зависит от клиента. Параметр не меняет поиск и индекс.
Graph принимает согласованный 28.09.2026 API v2: `execute_metadata_cypher`
заменён инструментом `run_graph_cypher_template` с разрешёнными шаблонами,
`business_search` недоступен при выключенной генерации бизнесописаний. Произвольный
Cypher через новый инструмент не поддерживается; клиентские вызовы этих двух
старых инструментов требуют обновления. Совместимость остальных старых вызовов
проверяется до публикации. Прежняя выходная схема FastMCP с единственным строковым
`result` заменена JSON v2 в TextContent без `outputSchema`; проверка допускает только
эту известную обёртку, остальные выходные схемы сохраняют прежние требования.
Публичный статус перед публикацией проходит тот же разбор ошибок и незавершённых
задач, что и прямой endpoint. Бизнес-LLM этим переходом не включается.
Единый разбор статуса для health и cutover понимает старый ответ и JSON в
TextContent v2 (`data.background_tasks`). Ошибки envelope учитываются даже при
`isError=false`; повреждённый/неизвестный статус не считается готовностью.
При отказе разбора сохраните ответ и исправьте потребителя под закреплённый
контракт, затем повторите штатный переход с готовыми томами, без сброса индекса.
Graph ждёт завершения фоновых задач без ошибок, включая embeddings
процедур; `pending` также означает незавершённую работу. При создании и повторной
записи защищённого `.env` установщик применяет только DACL через .NET: PowerShell
`Set-Acl` на повторной записи может требовать `SeSecurityPrivilege` для SACL.
Права остаются прежними (оператор и SYSTEM); повышение привилегий не требуется.
HTTP-ответы MCP читаются
из исходных UTF-8 байтов, включая серверы без charset в Content-Type.
Автопереход на локальную модель для этого профиля выключен; отдельный
embedding-ключ не используется как ключ LLM-чата. После каждого cutover
проверьте безопасный семантический поиск, схемы инструментов, registry и mounts
перед продолжением к следующему серверу.

После обновления workflow один раз пересоберите и транзакционно замените proxy-контейнеры:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action proxy -ConfigPath .\host.config.json
```

Для штатного восстановления уже развёрнутого host без refresh исходников и индексации:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action reconcile -ConfigPath .\host.config.json
```

`reconcile` работает только по точным `containerName`/портам из host-state: назначает
`restart=unless-stopped`, запускает остановленные контейнеры, проверяет MCP-протокол через
`/ready` и сверяет ожидаемые `serverId` и upstream-порт. Готовность должна подтвердиться дважды
подряд в пределах 60 секунд; это закрывает окно восстановления Docker Desktop, когда опубликованный
порт временно ведёт в чужой контейнер. Reconcile пересоздаёт только отсутствующие, неготовые или
неверно маршрутизированные proxy и публикует registry после квалификации. При первой ошибке
квалификации перезапускается только соответствующий direct runtime и выполняется одна повторная
попытка. Отсутствующий direct container считается
дрейфом установки и требует `setup`.

Автоматический watchdog входит в поставку. Включите его в `host.config.json`:

```json
"watchdog": {
  "enabled": true,
  "intervalMinutes": 5,
  "startupDelaySeconds": 30,
  "taskName": "ITL MCP Host Watchdog",
  "dockerDesktopRecovery": {
    "enabled": true,
    "timeoutSeconds": 120,
    "commandTimeoutSeconds": 90,
    "pollSeconds": 5
  }
}
```

Установите управляемую задачу одной командой:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action watchdog-install -ConfigPath .\host.config.json
```

Installer регистрирует Windows Scheduled Task от текущего пользователя, запускает её при входе
пользователя и с заданным интервалом, запрещает параллельные экземпляры и сразу выполняет первый
`reconcile`. Результат последнего запуска сохраняется в `<stateRoot>\watchdog-state.json`.
Если квалифицированное состояние host не изменилось, watchdog не создаёт новый commit registry
на каждом интервале. Совпадение локального payload не отменяет доставку: если после
ошибки push остались коммиты впереди upstream, следующий цикл повторяет push без
нового commit и изменения `publishedAt`. Повторная ошибка публикации даёт `failed`;
проверьте credentials учётной записи задачи и повторите штатный `watchdog-run`.
Отказ транспорта или непроверенная identity endpoint делает запуск watchdog
неуспешным. Registry обновляется из фактического identity-aware состояния,
а ошибка отдельного инструмента остаётся отдельной функциональной диагностикой.

Проверка direct MCP разделяет бюджеты: протокол и каталог инструментов — 5 секунд
на запрос, безопасный функциональный вызов — 30 секунд. CodeChecker проверяется
по container-bound MCP identity и каталогу: `fetch_its` обращается к внешнему
генеративному сервису и исключён из периодической проверки. Его успешность
требуется только операции, которая действительно вызывает этот инструмент.
В одном locked
цикле watchdog переиспользует proof; перед переиспользованием успешного proof
повторно проверяет immutable container ID и running state. После собственного
restart или восстановления Docker квалификация выполняется заново. Cache не
сохраняется между циклами. Для CodeChecker `functionalStatus=not-probed`
явно означает, что доступность upstream-возможностей не проверялась.
Установка кандидата через `beta-cutover` сохраняет явную функциональную
квалификацию (`IncludeUpstream`): отказ `fetch_its` блокирует именно эту
приёмку, а не доступность уже работающего MCP.
Обычная live-квалификация занимала 4–15 секунд; внешний лимит процесса 180 секунд
покрывает ограниченные внутренние/публичные запросы и закрытие MCP-сессий.

При совпавшей MCP identity таймаут функционального инструмента сохраняет
`status=running`, `health=running`, публикует `functionalStatus=degraded`
и точную безопасную причину в `functionalMessage`. Watchdog показывает warning,
но не объявляет MCP недоступным. Исходная публикация квалифицированного
канонического URL продолжается; это не означает, что инструмент прошёл проверку.
Установленный клиент сохраняет подключение и предупреждает об ограничении.
Зависимая операция обязана выполнить требуемый инструмент и проверить результат.
При непроверенной identity `status=unknown` остаётся непригодным для unattended
init независимо от успеха отдельного инструмента. Последний
`watchdog-state.json` сохраняет endpoint proof с этапом, методом, бюджетом и
длительностью без тел запросов/ответов или credentials. Длительности не входят
в registry payload и не создают commit на каждом неизменившемся цикле.
`unreachable`, `unknown`, `missing`, `stopped`, `unavailable` и `degraded` в
транспортном `status` дают `failed`, а не `succeeded`. Для старых записей без
`status` используется прежний `health`, без предположения об успешной identity.
Таймаут инструмента не разрешает restart: восстановите его функциональность
и повторите исходную зависимую операцию без повторной инициализации проекта.

Watchdog проверяет Windows Docker Engine напрямую через named-pipe `/_ping`, не загружая плагины
Docker CLI. При таймауте native-команды завершается всё дерево дочерних процессов. Если Engine
недоступен, watchdog ограниченно вызывает Docker Desktop CLI: читает `status`, выполняет `start`
для остановленного Desktop или `restart` для недоступного backend и ожидает восстановления Engine.
При таймауте probe и статусе Desktop `running` watchdog даёт Engine 30 секунд на восстановление.
Если Engine по-прежнему недоступен, выполняется ограниченный штатный restart Desktop.
Статус `running` не доказывает работоспособность Engine. Попытка записывается до вызова Desktop
в существующий `watchdog-state.json`; между попытками выдерживается минимум пять минут,
включая неуспешные и прерванные. После паузы следующий плановый запуск повторяет восстановление;
доступный Engine позволяет продолжать reconcile сразу, даже во время паузы. Если Engine
после штатного восстановления остаётся недоступным, тот же владелец может принудительно остановить Desktop,
перезапустить VM WSL и запустить Desktop при единственном работающем дистрибутиве `docker-desktop`.
Список WSL декодируется как UTF-16 и повторно проверяется непосредственно перед `--shutdown`.
Другой работающий дистрибутив или ошибка чтения списка запрещают reset VM: сохраните независимую
работу WSL и повторите `watchdog-run` после её завершения. Восстановление по-прежнему требует
ответа Engine и штатной MCP-квалификации. Этот аварийный путь добавляет ограниченные stop/start,
до 45 секунд на WSL и один настроенный бюджет ожидания Engine; исправный цикл WSL не вызывает.
Если daemon
исчезает уже после начальной проверки во время любой
отслеживаемой Docker-операции, watchdog один раз восстанавливает Docker Desktop и повторяет полный
tracked reconcile. Повтор остаётся ограниченным; следующий плановый запуск снова пытается вернуть
серверы в рабочее состояние. При неуспехе registry публикуется со статусом `unavailable` без долгой
серии `docker inspect`. Этот recovery не вызывает `setup`, refresh конфигураций или `reindex`.

Для graph MCP установщик заменяет ошибочный image healthcheck с отсутствующим `curl` на проверку
`/search` через штатный Python. У уже запущенного старого контейнера watchdog устанавливает
минимальный совместимый `curl`-shim без перезапуска контейнера и без индексации; runtime compose
одновременно исправляется для следующего штатного создания контейнера. Malformed resource keys
нормализуются, а `docker compose config --quiet` выполняется до любого `down`.

Transport status в registry хранится отдельно от ограниченной read-only MCP-квалификации. В том
числе mismatch embedding-модели Graph публикуется как `functionalStatus=degraded`
и показывается watchdog как warning при доступном MCP; автоматический
reset/reindex базы при этом не выполняется.

Проверка, ручной запуск и удаление:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action watchdog-status -ConfigPath .\host.config.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action watchdog-run -ConfigPath .\host.config.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action watchdog-uninstall -ConfigPath .\host.config.json
```

Устанавливайте задачу из учётной записи, у которой работают `docker info` и Git push в registry.
Installer не перезаписывает одноимённую чужую задачу. При `watchdog.enabled=false` штатный
`watchdog-run` ничего не восстанавливает; после этого задачу можно удалить через
`watchdog-uninstall`.

### Stable release поверх принятого beta-индекса

Этот путь использует тот же cutover/maintenance lock/host state/registry.
Он сохраняет текущий публичный proxy и принимает только versioned manifest
`releases/<release>/vibecoding1c-mcp.manifest.json`. Корневой legacy manifest
не заменяется: его выбор по-прежнему не переносит старый layout в новый.
После перехода `manifestPath` хранится в runtime; обычный start/restart выбирает
ту же stable definition, а не прежний корневой manifest.

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action stable-preflight -ConfigPath .\host.config.json -ServerId code -ConfigId pm4corp -ReleaseManifest releases/2026-09-28-stable/vibecoding1c-mcp.manifest.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action stable-cutover -ConfigPath .\host.config.json -ServerId code -ConfigId pm4corp -ReleaseManifest releases/2026-09-28-stable/vibecoding1c-mcp.manifest.json
```

Для Code/Graph с image-specific repair versioned manifest задаёт `ownerRepair`:
точный `image`, SHA `proofSha256` и `fixtureSha256`, hashes всех `files`.

Общая поставка Code с XSD использует `ownerRepair.schemaVersion=2` и
`xsdFixtureSha256`: к прежним двум runtime-файлам добавляется
`xsd_schema_generator.py`. Exact proof обязан подтвердить исходный XSD positive,
четыре unknown/nesting controls, сохранение parser limits и XSD-only invalidation.
Все четыре Code получают один image digest и три SHA из общего
`hosts/dev-karimov-new/code-package.json` дистрибутива. Исторический schema-1
контракт сохраняется для прежних поставок. Новый schema-2 пакет без XSD proof
не принимается; восстановите общий пакет и повторите исходную квалификацию.
Каждый новый pin требует переноса на точные vendor bytes и обеих native fixtures;
публикация/установка пакета и последующий `reindex(force=false)` остаются отдельными
операциями владельцев. Подробности — `releases/2026-10-25-code-xsd/README.md` поставки.

Файлы schema-1 находятся в `<stateRoot>/repairs/owner/<code|graph>/<image-digest>`.
Каждый общий пакет Code schema-2 хранит proof и файлы в собственном подкаталоге
`xsd-vN`, указанном полем `qualification` его `code-package.json` (`xsd-v2`, затем
`xsd-v3` со схемой прав роли и fixture `roleRightsFixtureSha256`); прежние каталоги
не переписываются, а работающий Code остаётся связан со своим каталогом до cutover.
Если рядом с версионным манифестом опубликован `shared-package.json`, владелец
использует его при preflight, запуске и восстановлении этого релиза. Релизы без
этого файла продолжают использовать поставляемый с владельцем `code-package.json`.
Квалифицированная смена runtime-файлов при прежнем image digest является переходом
версии для cutover; неизменный набор сохраняет прежнюю проверку поколения.
Поддержку можно доставить отдельным версионным MCP-пакетом рядом с установленным
workflow, с точными SHA и существующим maintenance/cold rollback, без публикации workflow.
Code содержит `driver.py` и `main.py`; Graph — `run.py`, `score_floor.py`,
`common_forms.py`. Proof schema 1 закрепляет host и исходную изолированную
квалификацию без сети и live indices. Для Code обязательны воспроизведённый
negative control и оба сценария crash/resume/selective repair. Graph требует
все native fulltext (13), commonForms (14), combined (3) tests без ошибок,
падений и skips. SHA fixtures закреплён в manifest вместе с SHA самого proof.
Отсутствующий либо изменённый proof/файл останавливает preflight до остановки
старого сервера. Повторите исходную изолированную квалификацию под штатной
maintenance lease, сохраните результаты и exact files, затем повторите
`stable-preflight`. Resolver добавляет только фиксированные RO file mounts;
start/reconcile проверяет фактические bind/RO/path. Другой image не может
унаследовать repair. Cutover, snapshot и rollback остаются у прежнего owner.

Для глобального сервера `ConfigId` не передаётся. Stable image закрепляется
по digest; CodeChecker сохраняет проверяемый ITL logic overlay от pinned
upstream. Разные main/Compose/env используют разные container identities,
публичное имя и URL остаются прежними. Graph сохраняет отдельный Neo4j pin.

Code/Graph в новом manifest явно задают `indexProfile`. Соответствующая запись
в игнорируемом `host.config.json` независима от channel:

```json
"projectIndexProfiles": {
  "qwen3-4096-v1": {
    "generation": "qwen3-4096-v1",
    "embedding": { "credentialFile": "E:/mcp/secrets/openrouter/credential.json" },
    "volumes": {
      "pm4corp": {
        "code": { "index": "itl-pm4corp-code-beta-qwen3-4096-v1-index" },
        "graph": {
          "neo4j": "itl-pm4corp-graph-beta-qwen3-4096-v1-neo4j",
          "state": "itl-pm4corp-graph-beta-qwen3-4096-v1-state"
        }
      }
    }
  }
}
```

Пути и имена в примере замените фактическими принятыми значениями. Для каждого
проекта нужны собственные bindings. Existing volume labels/model/generation
и actual mounts проверяются до остановки. Отсутствующий профиль/том или иной
binding не создаёт пустой индекс: восстановите точную привязку и повторите
preflight. Без `indexProfile` прежний stable сохраняет общий embedding;
старый `betaProjectIndex` остаётся opt-in только для beta. Новые лицензии
задаются отдельными local secret keys из versioned manifest, без изменения
ключей прежних серверов и без вывода значений в журнал.

По умолчанию переход сохраняет snapshot и прежний контракт отката, описанный ниже.
При смене известного pinned stable Code/Graph image на другой pin владелец ждёт
завершения native background tasks в том же бюджете готовности. HTTP 200 сам по
себе не завершает ожидание; ошибка native lane сразу прерывает переход и запускает
прежнее восстановление snapshot. После ожидания остаются прежние tools/schema,
функциональные, source/coverage и публичные проверки. Новое опубликованное Code
поколение допускается только с тем же project и полными прежними source identities.
Новые объекты при таком переходе проверяются по XML допущенных расширений.
После контрольного перезапуска набор объектов должен совпасть с принятым поколением.
Этот путь не выбирает ForwardOnly и не меняет RAM, модели, reset или таймауты tools.
Если оператор явно выбирает обязательный переход на новую версию без копий
индекса, добавьте `-ForwardOnly` к `stable-cutover`. Он сохраняет точные mount/
model bindings и reset=false, пропускает snapshot и разрешает серверу завершить
необходимую перестройку в том же хранилище. Code сохраняет project identity,
полные множества объектов/форм и coverage; смена поколения сама по себе допустима.
После подтверждённой остановки старых main/Neo4j существующий host state выбирает
новый pinned runtime до его запуска. Watchdog/start/reconcile поэтому продолжают
новую версию. На ошибке старые main и данные не восстанавливаются, кандидат и
его хранилище остаются для исправления. Это отдельное явное согласие с потерей
возможности восстановить прежний индекс, а не неявный режим при нехватке диска.

При неудаче `-ForwardOnly` устраните сообщённую ошибку у её владельца. Если
контейнер не создался, выполните прежний `start -ServerId ... -ConfigId ...`;
для созданного runtime — `reconcile -ServerId ...`, под обычной maintenance lease.
Не повторяйте cutover над тем же контейнером и не запускайте старый образ на
изменённом store. Проверки native ready, tools/schema, source identities,
безопасного поиска и restart persistence из исходного baseline остаются
обязательными: успешный start/reconcile не заменяет приёмку миграции.

Docs HTTP 200 во время обслуживания прежнего поколения не означает завершения
индексации: проверяется native `status=ready`, непустой corpus/generation и MCP
lookup. Для заранее согласованной длительной перестройки можно задать
`-IndexReadyTimeoutSeconds` (до 86400) при запуске stable-cutover; timeout инструмента
Graph и уже работающие операции этот параметр не изменяет. Общий wrapper budget
должен покрывать это ожидание и запуск. Таймаут в ForwardOnly не останавливает
кандидат и не прерывает его индексатор; после естественного завершения выполните
прежнюю полную приёмку через tracked runtime.

Stable Docs после готовности проверяется ограниченным native `docsearch` по HTTP:
JSON 4.1 должен содержать успешный результат, документ, citation, snippets и то же
поколение, что `/ready`. Typed error, пустой результат или несовпадение поколения
не являются успешной квалификацией. Старый beta и публичный proxy сохраняют
проверку строкового `structuredContent.result`; после native-перехода публичный
endpoint проверяется по native-контракту. Если ForwardOnly остановился на прежней
проверке wrapper после завершения индексации, установите исправление, выполните
штатный `reconcile -ServerId docs` и полную приёмку с restart. Не перестраивайте
готовый индекс и не объявляйте первоначальную ошибочную задачу успешной.

Для перехода уже принятого глобального индекса Docs, Templates или SSL на другую
embedding-модель укажите в соответствующей секции `helpSearchServer`,
`templatesSearchServer` или `sslSearchServer` отдельную генерацию и credentials:

```json
"indexGeneration": "qwen3-20260929",
"embedding": { "credentialFile": "E:/mcp/secrets/openrouter/credential.json" }
```

Та же генерация применяется только к выбранному серверу. До cutover работающий
контейнер продолжает использовать прежнюю модель. `stable-preflight` проверяет
отдельный, ещё отсутствующий каталог индекса, точную привязку старого каталога,
доступность модели и MCP. `stable-cutover` создаёт новую базу, сохраняет старую
для отката и переключает тот же публичный MCP. Для Templates копируются только
строки `templates.db`, включая сохранённую память; векторы строятся заново.
При ошибке старый контейнер восстанавливается, а новый каталог остаётся для
диагностики. Перед повтором нужно осмотреть его и выбрать новую генерацию.
Docs и Templates должны подтвердить прежнее покрытие, новую модель и готовность
векторного поиска; SSL должен подтвердить готовность и безопасный MCP-поиск.
Индексация Docs может занять часы: задайте достаточный `-IndexReadyTimeoutSeconds`
и общий timeout вызова. Смена модели на старом каталоге без новой генерации
по-прежнему запрещена.

### Публичный native MCP после приёмки stable

Когда компактный native tools-контракт принят, `stable-preflight -NativeEndpoint`
проверяет отдельное переключение уже принятого образа с proxy на native endpoint.
Применение: `stable-cutover -ForwardOnly -NativeEndpoint` с теми же ServerId,
ConfigId и ReleaseManifest. Обновление образа и удаление proxy квалифицируются
последовательно. Для Templates этот режим также доступен: `templatesearch`,
`list_templates`, `get_template`, `plugin_state`, `remember` и `recall` работают
без операторского токена. Для `add_template` и `plugin_reload` клиент сам передаёт
`Authorization: Bearer …`; native endpoint не подставляет токен автоматически.
Серверные `MCP_ENABLE_WRITE_TOOLS=true` и `MCP_OPERATOR_TOKEN` сохраняются; токен
остаётся в локальном secret store и не переносится автоматически в клиентский
конфиг. При приёмке отдельно проверьте отказ защищённых вызовов без токена и
с неверным токеном, разрешённый вызов с явным токеном и обычную работу памяти.

Существующий cutover под maintenance lease останавливает прежние main/Neo4j и
proxy, отключает их restart policy, затем запускает тот же pinned образ с теми
же индексами на прежнем публичном порту. Имя MCP и URL сохраняются; копия индекса
не создаётся. Единственный владелец выбора endpoint — существующая запись
deployment в host-state (`endpointMode=direct`), отдельно для каждого ConfigId.
Start, reconcile, watchdog и proxy activation сохраняют этот выбор; proxy другой
конфигурации остаётся независимым. Registry проверяет native MCP tools/list;
открытого TCP-порта недостаточно. Старый proxy остаётся stopped до проверки
поиска, source coverage и restart persistence, затем его можно удалить.

При ошибке применяется продолжение ForwardOnly выше: исправить новый runtime,
затем start/reconcile и полная приёмка. Не запускайте старый proxy на уже занятом
публичном порту. Для следующих обновлений сохранены versioned manifest, модель,
тома и публичный адрес принятого native deployment.

Перед каждой операцией оператор подтверждает idle, неизменный source scope,
совместимость layout/fingerprint и достаточные RAM/диск для образа, временных
данных запуска и резерва; без ForwardOnly учитывается и полный несжатый snapshot. Само наличие
readiness-бюджета не разрешает новую полную индексацию. Reset flags запрещены;
Code вне ForwardOnly требует прежнее опубликованное поколение; в обоих режимах — полные metadata/
form identities и source coverage. Проверка Graph vectors/identities и
functional/restart acceptance остаётся частью приёмки конкретного проекта.

Без ForwardOnly после остановки прежнего main (и Neo4j для Graph) согласованный снимок Docs,
Templates, SSL, Code либо Graph создаётся под `stateRoot/snapshots/cutover-*`.
ACL каталога устанавливается до записи: только оператор и SYSTEM. Копирующий
Python процесс запускается в изолированном контейнере без сети, читает один
проверенный mount и сохраняет tar с Linux ownership/modes и SHA256. Исходный
том сохраняет своё имя. `snapshot.json` содержит bindings и контрольные суммы;
снимок не удаляется после успешного переключения или отката.

Относительные символические ссылки кэша модели (включая цепочки
`snapshots/... → ../../blobs/...`) сохраняются без изменения, если разрешение
каждого компонента остаётся внутри индекса. Выход наружу, циклы ссылок и запись
члена архива через каталог-ссылку запрещены; весь архив проверяется до удаления
данных кандидата при восстановлении.

Файл операторского токена Templates proxy получает тот же защищённый DACL,
что и Graph `.env`: только оператор и SYSTEM, до первой записи секрета и при
каждой последующей записи. Отказ ACL сохраняет прежние байты и останавливает
операцию до запуска proxy. Проверьте владельца и доступ оператора к этому
файлу, затем повторите исходную операцию под обычной maintenance lease;
повышение прав и ослабление ACL не используются. Mount токена остаётся read-only,
а явный клиентский Authorization сохраняет приоритет.

При ошибке start/contract/publication кандидат сначала останавливается,
снимок проверяется и данные возвращаются, затем стартуют принятый main,
Neo4j и proxy; прежний host state/registry восстанавливаются при необходимости.
Частично созданный снимок не используется, кандидат до полного снимка не
запускается. При ошибке восстановления данные и proof сохраняются, старый main
не запускается поверх непроверенного store: проверьте конкретную ошибку,
mount bindings и SHA256, завершите восстановление через тот же host owner
под maintenance lease. После отката обязательны public tools/functional/idle
и проверка mount identities. Не очищайте данные и не обходите lease ради retry.

## Ночная инкрементальная индексация конфигураций

Ночная задача поддерживается только для локальных `sourcePath` с заполненным блоком `dump`:

```json
"nightlyIndex": {
  "enabled": true,
  "at": "02:00",
  "taskName": "ITL MCP Host Nightly Index",
  "timeoutMinutes": 480,
  "pollSeconds": 15,
  "configIds": ["pm5corp", "pm4corp"],
  "aiGatewayRestart": false
}
```

Установка, просмотр состояния, ручной запуск и удаление задачи:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action nightly-index-install -ConfigPath .\host.config.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action nightly-index-status -ConfigPath .\host.config.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action nightly-index-run -ConfigPath .\host.config.json
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action nightly-index-uninstall -ConfigPath .\host.config.json
```

Каждый запуск сначала обновляет ИБ из хранилища и выполняет свежую инкрементальную выгрузку
`/DumpConfigToFiles -update -force`, затем заново строит `Report.txt`. Из fingerprint содержимого
исключается служебный `ConfigDumpInfo.xml`. Если содержимое конфигурации и hash нового отчёта
совпали с последним успешно проиндексированным входом, вызовы MCP пропускаются.

При изменениях Code MCP получает `reindex(force=false)` и контролируется через `stats`. Для Graph
перезапускается только compose service `mcp-app`; Neo4j и его данные не останавливаются. Перед
перезапуском runtime обязан подтвердить `RESET_DATABASE=false` и `AUTO_UPDATE_ON_STARTUP=true`,
после чего завершение контролируется через `get_indexing_status`.

Общий `indexedAt` серверов Code и Graph и registry обновляются только после устойчивого успеха
обоих индексов. При ошибке остаётся прежняя опубликованная свежесть. Общий maintenance lock не
позволяет watchdog вмешаться в активную ночную индексацию. Установка задачи не запускает её сразу;
первый контролируемый запуск выполняйте через `nightly-index-run`. Результат сохраняется в
`<stateRoot>\nightly-index-state.json`.

Если хост ходит к ИИ-API через ITLand AI Gateway Client, задайте `aiGatewayRestart: true`. Перед
индексацией `ai-gateway-maintenance.ps1` запрашивает у клиента обновление опубликованной политики,
перезапускает службу, чтобы работающий движок загрузил текущий пул серверов, и до 5 минут ждёт
`AI egress: vpn-auto` со здоровым VPN. Результат пишется в поле `aiGateway` состояния ночной задачи.
Сбой или отсутствие клиента индексацию не останавливают. Linux-native хост использует тот же
помощник через `aiGatewayMaintenance` в Windows nightly config.

## Проверка

Проверьте локальное состояние:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action status -ConfigPath .\host.config.json
```

Проверьте Docker:

```powershell
docker ps
```

Проверьте, что registry попал в GitLab:

```powershell
git -C D:\ITL\MCP\vibecoding1c\registry log --oneline -5
git -C D:\ITL\MCP\vibecoding1c\registry status --short
```

Путь `D:\ITL\MCP\vibecoding1c\registry` соответствует примеру `stateRoot`. Если у вас другой `stateRoot`, registry checkout будет в `<stateRoot>\registry`.

Минимально в `registry.json` должны быть:

```json
{
  "schemaVersion": 1,
  "publishedAt": "...",
  "host": {
    "hostId": "...",
    "baseUrl": "..."
  },
  "configurations": [],
  "servers": []
}
```

В `servers[]` должны быть опубликованы remote endpoints с `provider: "remote"` и `family: "vibecoding1c"`.

## Регулярная эксплуатация

Посмотреть состояние:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action status -ConfigPath .\host.config.json
```

Посмотреть состояние только BookStack MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action status -ConfigPath .\host.config.json -ServerId bookstack
```

Посмотреть состояние только Mantis ticket MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action status -ConfigPath .\host.config.json -ServerId mantis
```

Запустить или обновить containers без публикации registry:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action start -ConfigPath .\host.config.json
```

Запустить или обновить только BookStack MCP без публикации registry:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action start -ConfigPath .\host.config.json -ServerId bookstack
```

Запустить или обновить только Mantis ticket MCP без публикации registry:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action start -ConfigPath .\host.config.json -ServerId mantis
```

Остановить tracked containers:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action stop -ConfigPath .\host.config.json
```

Остановить только BookStack MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action stop -ConfigPath .\host.config.json -ServerId bookstack
```

Остановить только Mantis ticket MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action stop -ConfigPath .\host.config.json -ServerId mantis
```

Обновить локальную XML-выгрузку из ИБ, подключенной к 1C-хранилищу:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action dump-config -ConfigPath .\host.config.json -ConfigId trade-local
```

`dump-config` сначала выполняет `/ConfigurationRepositoryUpdateCfg -force /UpdateDBCfg`, затем `/DumpConfigToFiles`. Если в папке уже есть `ConfigDumpInfo.xml`, используется incremental режим `-update -force`; если папка не пустая и `ConfigDumpInfo.xml` отсутствует, команда останавливается.

Для штатного ночного обновления Code и Graph используйте `nightly-index-run`. Обычный `reindex`
ниже остаётся отдельной ручной операцией полной пересборки с `RESET_DATABASE=true`.

Пересобрать `Report.txt` и fingerprints по всем конфигурациям:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action refresh-config -ConfigPath .\host.config.json
```

Пересобрать только одну конфигурацию:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action refresh-config -ConfigPath .\host.config.json -ConfigId trade
```

Пересобрать `Report.txt`, пересоздать включенные MCP-серверы, которые поддерживают `RESET_DATABASE`, и передать им `RESET_DATABASE=true`:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action reindex -ConfigPath .\host.config.json
```

Переиндексировать только одну конфигурацию:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action reindex -ConfigPath .\host.config.json -ConfigId trade
```

Переиндексировать только BookStack MCP:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action reindex -ConfigPath .\host.config.json -ServerId bookstack
```

Для BookStack MCP tool `index_status` показывает состояние локального cache и покрытие embeddings без обращения к BookStack API. Tool `reindex_docs` запускает обновление индекса.

После reindex для CPU mode в `index_status` ожидаются `embedding_enabled: true`,
`embedding_model: intfloat/multilingual-e5-base` и `embedded_pages > 0`.

После `reindex` выполните `publish`, если клиентам нужно увидеть обновленные `indexedAt`/`reportHash` в registry.

CPU embedding mode всегда передает `RESET_CACHE=false`: общий cache модели смонтирован как `/app/model_cache`, и контейнер не должен удалять эту mount point.

В CPU embedding mode Graph server использует локальную `EMBEDDING_MODEL`. Совместимые OpenAI-переменные направляются на fail-closed loopback endpoint, поэтому значения OpenRouter/OpenAI из distribution defaults не вызывают внешних запросов. Если Graph должен реально вызывать LLM для chat-функций, задайте `CHAT_API_KEY`, `CHAT_API_BASE` и `CHAT_MODEL` в `host.config.json` secrets.

Generated compose для Graph сначала инициализирует обязательный chat-клиент образа, затем до создания `VectorIndexer` очищает только embedding credentials. Поэтому канонический id локальной модели имеет вид `offline:<embedding.model>`, а placeholder chat-клиента не ошибочно трактуется как OpenAI embedding provider.

Если существующая база уже содержит локальные E5-векторы, но `SystemMeta.embedding_model_id` остался в legacy-виде `openai:*`, выполните точечную миграцию перед очисткой restart-loop state и перезапуском Graph:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action graph-cpu-migrate-model -ConfigPath .\host.config.json -ConfigId trade
```

Операция требует один явный `ConfigId`, проверяет известную размерность E5, фактическую размерность всех заполненных векторов и ONLINE vector indexes и меняет только `SystemMeta.embedding_model_id`. `RESET_DATABASE` не включается, векторы не пересчитываются. При неожиданной модели, размерности или структуре операция завершается без изменения данных.

Config-specific vector stores из `PATH_BASES` изолируются как `<stateRoot>/bases/<configId>/<serverId>/...`, чтобы несколько `code` containers не делили один zvec lock.

Опубликовать текущее состояние в GitLab registry repo:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action publish -ConfigPath .\host.config.json
```

Обновить sources, поднять servers и сразу опубликовать registry:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-vibecoding1c-mcp-host.ps1 -Action setup -ConfigPath .\host.config.json
```

## Подключение разработчиков

В 1C workflow проектах разработчики не подключаются напрямую к выделенной машине вручную. Они обновляют registry и выбирают remote endpoints через helper:

```powershell
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action vibecoding1c-mcp-refresh-registry
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action vibecoding1c-mcp-select -McpProvider remote -McpConfigId trade
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action vibecoding1c-mcp-setup
powershell -ExecutionPolicy Bypass -File .\.agents\skills\1c-workflow\scripts\agent-1c.ps1 -Action vibecoding1c-mcp-status
```

В Kilo Code это тот же сценарий через `/itl-vibecoding1c-mcp`.

Developer-side helper пишет только ignored runtime/client config:

- `.agent-1c/mcp/*`;
- `.codex/config.toml`;
- `.kilo/kilo.json` или `.kilo/kilo.jsonc`;
- `%LOCALAPPDATA%\ITL\MCP\vibecoding1c`.

Эти файлы не нужно коммитить в project repo.

## Что публикуется в registry

`registryRepo` хранит `registry.json`. Его пишет только выделенная машина через `publish` или `setup`.

Контракт:

- `schemaVersion`, `publishedAt`;
- `host.hostId`, `host.baseUrl`;
- `configurations[]`: `configId`, title/source, source commit, source/content fingerprints, report hash, времена выгрузки/отчёта, статус ночной индексации и indexed time. Для локального `sourcePath` поле `source` содержит `sourceLabel` или `local:<configId>`, но не абсолютный локальный путь;
- `servers[]`: server id, scope, family, provider, configId, name, URL, health, image, index-input fingerprint и freshness inputs.

Не публикуйте туда:

- license keys;
- API tokens;
- Mantis tokens;
- пароли ИБ или хранилища;
- локальные пути, которые не нужны клиентам;
- developer-specific client config.

## Ограничения

Текущий publisher записывает один `registry.json` по текущему host state. Если нужно несколько выделенных машин, нужен явный процесс владения registry:

- либо публикует одна основная машина;
- либо registry format и publisher дорабатываются под merge нескольких hosts.

Не используйте `vibecoding1c` registry как источник правды по текущей `itldev/*` ветке. Remote `code`/`graph` endpoints индексируют опубликованные XML dumps, а не незакоммиченные локальные изменения разработчика.

## Типовые проблемы

`Required command was not found: docker`

Установите Docker и проверьте, что команда доступна в PowerShell с тем же пользователем.

`Docker is installed but not available to the current user/session`

Проверьте, что Docker service запущен, пользователь имеет права на Docker, и `docker info` работает без elevation issues.

`Docker image '<image>' is not available locally and docker pull failed`

Скрипт перед `docker run` проверяет образ через `docker image inspect`. Если образ отсутствует, он делает `docker pull <image>`. Ошибка из скриншота `read-only file system` означает проблему Docker Desktop/WSL daemon: Docker не может записать metadata DB и не сможет скачать новый image.

Минимальная проверка:

```powershell
docker info
docker pull comol/template-search-mcp:latest
```

Если `docker pull` падает с `read-only file system`, перезапустите Docker Desktop или выполните `wsl --shutdown`, затем снова проверьте `docker info` и `docker pull`. Если доступа к registry нет, загрузите образ вручную через `docker load` или временно уберите ненужный server, например `templates`, из `enabledServers.global`.

`Distribution manifest was not found`

Проверьте `distributionRepo` и наличие `vibecoding1c-mcp.manifest.json` в корне приватного distribution repo.

`norkins/metadata failed for configId <id>`

Проверьте пути, которые пишет ошибка: `Generator config`, `Python log`, `Source root`, `mainConfigPath` и `Resolved main config root`. Чаще всего причина в том, что XML-выгрузка лежит прямо в `sourcePath`, а в `host.config.json` оставлено `"mainConfigPath": "src/cf"`. В этом случае задайте `"mainConfigPath": "."`.

Exit code `1` у `norkins/metadata` означает diagnostics warnings, а не критический сбой. Host setup продолжает работу, если `Report.txt` создан, и печатает путь к `report-diagnostics.json`.

Если exit code равен `9009` или в выводе есть только `Python`, проверьте, что используется реальный Python 3, а не Windows Store App Execution Alias:

```powershell
python --version
where python
```

Установите Python 3 или задайте полный путь в `host.config.json`:

```json
"pythonPath": "C:/Python312/python.exe"
```

Для ручной диагностики запустите тот же generator напрямую:

```powershell
python -B <stateRoot>\tools\norkins-metadata\generate_config_report.py --config <stateRoot>\configs\<configId>\generate-config-report.json
```

`git push` не прошел при публикации registry

Проверьте права на `registryRepo`, Git credentials и `git config user.name/user.email`.

Разработчик не видит remote endpoints

На рабочем проекте нужно выполнить `vibecoding1c-mcp-refresh-registry`, затем выбрать remote `configId` и повторить `vibecoding1c-mcp-setup`.

Endpoint недоступен с рабочей станции

Проверьте DNS для `baseUrl`, firewall выделенной машины, опубликованные порты из `portRanges`, и что containers видны в `docker ps`.
