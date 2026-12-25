# Справочник `.dev.env`

`.dev.env` содержит локальные настройки и секреты, не коммитится и может отличаться между worktree. В обычной работе этот файл не нужно просматривать целиком: используйте `/itl`, `/itl-status` и команды режимов, а сюда обращайтесь для конкретного параметра.

```text
нужно изменить поведение
  ├─ режим проверки или агента ─► «Режимы агента и зависимостей»
  ├─ путь к базе/платформе ─────► «Платформа, исходная база и хранилище»
  ├─ Vanessa/ROCTUP/MCP ────────► соответствующий раздел
  └─ неизвестный параметр ──────► поиск по точному имени ключа
```

В таблицах `user` означает настройку пользователя, `helper` — встроенные скрипты workflow, а `runtime` — автоматически запущенные процессы. Значения с владельцем `helper` или `runtime` не редактируйте вручную без задачи по восстановлению. Пустое значение означает указанное значение по умолчанию либо отсутствие настройки.

Для защиты от `MAX_PATH=260` абсолютный путь начального корня проекта ограничен 35 символами, а путь нового worktree `<родитель>\<проект>-<ветка>` — 50 символами. Допустимая длина имени ветки вычисляется только как остаток от 50 после родительского пути, имени папки проекта, разделителя и дефиса; содержимое исходников не анализируется. Временные транзакции выгрузки конфигурации, расширения и установки Vanessa используют игнорируемую папку `.tx` внутри проекта.

Workflow-managed Vanessa Automation, ROCTUP, Vanessa UI MCP и YAxUnit binaries хранятся вне worktree в immutable-кэше `%LOCALAPPDATA%\ITL\artifacts\<family>\<version>\<sha256>`. `ITL_ARTIFACT_CACHE_ROOT` переопределяет его корень только для maintainer/test сценариев; обычному проекту этот параметр не нужен. `itl-update-workflow` заполняет кэш новых pin-версий, а `itl-refresh`, `itl-refresh-lite` и `itl-refresh-all` проверяют/дозаполняют его и переписывают helper-owned bindings ветки до загрузки 1С. Каждое использование EPF Vanessa Automation отмечает её ревизию; после установки удаляются ревизии, которые ни один проект на машине не использовал 30 дней (текущий пин и занятые процессом ревизии сохраняются), а удалённый пин проект восстанавливает при следующем запуске тестов. Закреплённые GitHub release-ассеты сначала скачиваются через GitHub REST API (без ключей), а при отказе API — по URL из lock; решает SHA256 из lock.

## Платформа, исходная база и хранилище

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `PLATFORM_PATH` | Путь к `1cv8.exe` | определяется init или задается вручную | init/user |
| `PLATFORM_ARGS` | Дополнительные аргументы запуска платформы для upstream-инструментов метаданных | пусто; строка аргументов | user |
| `EDT_CLI_PATH` | Путь к `1cedtcli.exe` для выгрузки исходников из 1С:EDT | пусто; берётся самая новая установленная EDT | user |
| `IBCMD_ARGS` | Дополнительные аргументы `ibcmd` для upstream-инструментов метаданных | пусто; строка аргументов | user |
| `ONEC_MAX_CONCURRENT_SESSIONS` | Максимум одновременно запущенных процессов 1С на одну точную информационную базу; учитываются также внешние процессы, а TestManager заранее резервирует заявленные TestClient | целое `0..1024`, default `3`; `0` отключает ограничение | user |
| `ONEC_DROPDOWN_PROMPT` | Предупреждение с таймером, паузой и отменой перед выбором из списка в скрытом TestClient. Разовый `-DropdownPrompt on/off` или `dropdownPrompt` в MCP имеет приоритет над тегом сценария, затем применяется настройка проекта. Пока список открыт, клавиатура работает в 1С. | `true`/`false`, default `false` | user |
| `ONEC_WINDOW_MODE` | Окна агентских процессов 1С: `hidden` держит TestClient, TestManager и ROCTUP скрытыми. Для ввода ОС действует таймер согласия, для выбора из списка действует `ONEC_DROPDOWN_PROMPT`; `visible` возвращает видимые окна без помощника; действует со следующего запуска клиента | `hidden`/`visible`, default `hidden` | user |
| `ONEC_UI_LEASE_COUNTDOWN_SECONDS` | Обратный отсчёт окна согласия перед первой арендой управления в сценарии или вызове vanessa-ui; `0` — без окна, только для безлюдных стендов | `0..600`, default `10` | user |
| `ONEC_UI_LEASE_PAUSE_LIMIT_SECONDS` | Предел явной паузы согласия (по умолчанию и максимум `10800`) и ожидания паузы во вводе пользователя (по умолчанию `600`) | `1..86400` | user |
| `DESIGNER_MAX_WORKING_SET_MB` | Лимит памяти автоматического Designer | default `10240`; `0` отключает guard | user |
| `DESIGNER_OPERATION_TIMEOUT_SECONDS` | Максимальное ожидание подтвержденного завершения автоматической операции Designer | default `3600`; `1..86400` | user |
| `ITL_RUNNER_OPERATION_TIMEOUT_SECONDS` | Общий предельный срок monitored lifecycle action; не заменяет проверку живости или результат helper | default `3600`; `1..86400` | user |
| `ITL_RUNNER_INIT_PROJECT_TIMEOUT_SECONDS` | Предельный срок `init-project` в compact/windowed launcher | default `14400`; `1..86400` | user |
| `ITL_RUNNER_SYNC_MASTER_TIMEOUT_SECONDS` | Предельный срок `sync-master` в compact launcher | default `14400`; `1..86400` | user |
| `DESIGNER_COMPLETION_PROBE_TIMEOUT_SECONDS` | Максимальная длительность внутренней пробы завершения Designer или ожидания прогресса при сканировании выгрузки | default `30`; `5..300` | user |
| `DESIGNER_DUMP_ARTIFACT_SCAN_TIMEOUT_SECONDS` | Полный лимит одного рекурсивного сканирования выгрузки, включая сканирование с прогрессом | default `600`; `5..3600` | user |
| `DESIGNER_STALL_WARNING_SECONDS` | Порог предупреждения без роста CPU/log и изменений owned-процессов; не останавливает Designer и не заменяет hard timeout | default `300`; `30..86400` | user |
| `DESIGNER_STALL_TIMEOUT_SECONDS` | Fail-closed порог без роста CPU/log и изменений owned-процессов; helper останавливает только exact owned Designer | default `600`; `60..86400`, больше warning | user |
| `DESIGNER_DUMP_STABILITY_SECONDS` | Интервал стабильности файлов результата или `/Out` перед приемкой операции Designer | default `5`; `0..300` | user |
| `INFOBASE_KIND` | Тип исходной базы | `file`/`server`, default `file` | user |
| `WORK_BASE` | С какой базой работает проект без веток: `direct` — с самой базой, `copy` — с одной отдельной копией (только файловая база) | `direct`/`copy` | init/user |
| `WORK_BASE_PATH` | Где лежит эта копия; пусто — внутри проекта | путь | init/user |
| `SOURCE_USES_REPOSITORY` | Используется ли хранилище 1С | `true`/`false` | init/user |
| `SOURCE_REPOSITORY_UPDATE_MODE` | Кто обновляет исходную базу из хранилища перед фиксацией в `master` | `workflow`/`external`, default `workflow` | `/itl-repository-mode` из `master` |
| `SOURCE_INFOBASE_PATH` | Путь к файловой исходной базе | путь | init/user |
| `SOURCE_SERVER_NAME` | Сервер исходной базы | строка | init/user |
| `SOURCE_INFOBASE_NAME` | Имя серверной исходной базы | строка | init/user |
| `SOURCE_EVENT_LOG_BASELINE_ENABLED` | Включает вспомогательный baseline журнала source для обоих видов баз | bool, default `true` | user |
| `SOURCE_SERVER_EVENT_LOG_LOOKBACK_DAYS` | Глубина source baseline только для server-provider | целое `>=1`, default `7` | user |
| `SOURCE_EVENT_LOG_LOOKBACK_DAYS` | Deprecated fallback: `0` выключает baseline при отсутствии нового флага, положительное число используется только как server lookback; для file source игнорируется | deprecated | user |
| `SOURCE_EVENT_LOG_BOOTSTRAP_TAIL_BYTES` | Максимум байт из хвоста последнего `.lgp` для холодного старта source baseline; дальше читается только append-delta, `0` начинает с EOF | целое `>=0`, default `1048576` | user |
| `BASE_CONFIGURATION_VERSION` | Локальный override семейства конфигурации | `PM4`/`PM5`; пусто = project.json | user |
| `IB_USER` | Пользователь копии базы | пусто = без имени | user/secret |
| `IB_PASSWORD` | Пароль копии базы | пусто = без пароля | user/secret |
| `SOURCE_INFOBASE_UNSAFE_ACTION_PROTECTION_MODE` | Защита исходной базы при init | `manual-confirm`/`defer`/`confirmed`; обязателен для JSON/configured, wizard сохраняет `manual-confirm` | init/user |
| `REPOSITORY_PATH` | Путь к хранилищу 1С | путь/URL | user |
| `REPOSITORY_USER` | Пользователь хранилища | строка | user/secret |
| `REPOSITORY_PASSWORD` | Пароль хранилища | строка | user/secret |

Для срока action сначала проверяется его ключ (`.dev.env`, затем переменная процесса), затем общий ключ в том же порядке, затем default по action. В `status.json` записываются выбранные при старте секунды, источник и deadline; ограниченное продление по фазе отмечается в диагностике runner и в итоговой ошибке. Внешний timeout вызывающего агента должен превышать выбранный срок минимум на 300 секунд; штатный четырёхчасовой `init-project` требует `timeout_ms >= 14700000`.
Срок action не заменяет отдельный лимит одной операции Designer (`DESIGNER_OPERATION_TIMEOUT_SECONDS`, default 3600). Увеличивайте его отдельно только при подтверждении, что именно Designer штатно работает дольше часа; диагностика застоя Designer при этом сохраняется.

## Активный контекст ветки

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `INFOBASE_PATH` | Активная копия базы | путь/connection string | helper |
| `EXPORT_PATH` | Активный корень исходников | путь | helper |
| `EXTENSION_NAME` | Активное расширение | имя или пусто | helper |
| `INFOBASE_PUBLISH_URL` | URL публикации активной базы | URL или пусто | helper/user |
| `ITL_ACTIVE_DEV_BRANCH` | Имя активной `itldev/*` ветки | branch name | helper |
| `ITL_ACTIVE_DEV_BRANCH_KIND` | Тип ветки | configuration/extension | helper |
| `ITL_ACTIVE_CONTEXT_UPDATED_AT` | Время активации | ISO timestamp | helper |

## Режимы агента и зависимостей

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `DEPENDENCY_MODE` | Разрешение зависимостей | `fresh`/`locked`, default `fresh` | user |
| `QUICKFIX_MAX_LINES` | Лимит BSL-строк quick-fix | default `40` | user |
| `DEBUG_FAST_PATH` | Сокращенный цикл отладки | `standard`/`extended`/`off`, default `standard` | user |
| `VERIFICATION_DEPTH` | Глубина статических проверок `ai_rules_1c` | `full`/`standard`/`lite`, default `standard` | user/`/litemode` |
| `UI_TESTING` | Интерактивная проверка UI по правилам `ai_rules_1c`; сохранённые Vanessa-тесты управляются отдельно | `essential`/`auto`/`manual`/`off`, default `essential` | user/`/litemode` |
| `ORCHESTRATION` | Режим оркестрации | `standard`/`economy`, default `standard` | user/`/economymode` |
| `AGENT_MODEL` | Профиль правил для точной модели головного агента | `opus5`/`sonnet5`/`fable5`/`gpt56`; пусто = `auto`, управление через `/rulesmodel` | bootstrap/user |
| `SUPPORT_GUARD` | Реакция upstream-инструментов на изменение заблокированного объекта типовой конфигурации на поддержке | `deny`/`warn`/`off`, default `deny` | user/`support-edit` |
| `SUBAGENT_MODEL_CODING` | Прежнее значение coding tier; при upgrade однократно привязывается к исходному клиенту | model id; после миграции менять `aiRules.modelTiersByClient` | migration |
| `SUBAGENT_MODEL_ANALYSIS` | Прежнее значение analysis tier | model id; после миграции менять `aiRules.modelTiersByClient` | migration |
| `SUBAGENT_MODEL_LIGHT` | Прежнее значение light tier | model id; после миграции менять `aiRules.modelTiersByClient` | migration |
| `ITL_WORKFLOW_FEEDBACK` | Разрешение владельца проекта отправлять отчёты о дефектах ITL в Mantis | `on` — агент отправляет без отдельного вопроса, `off` отключает новые отчёты и повторы, без значения агент спрашивает один раз и сохраняет ответ. В основном checkout настройка действует на клон, в отдельном worktree — на его отчёты. Для отправки требуется разрешение организации | user |
| `ITL_ROUTINE_MODE` | Делегирование `/itl*` в Kilo/OpenCode routine | `off`/`auto`/`on`, default `off`; `auto` и `on` используют явный `modelTiersByClient.<client>.light`; `/itl-result` всегда direct для итоговой композиции текущей задачи | user |
| `OPENCODE_EXPERIMENTAL_WORKSPACES` | Native worktree workspace API OpenCode | workflow идемпотентно задаёт `true` на уровне пользователя после успешного init/update/switch на OpenCode; требуется перезапуск OpenCode | user |
| `CAVEMAN` | Автоактивация краткого стиля | `on`/`auto`/`off`, default `auto` | user/`/caveman` |

Для native workspace OpenCode workflow также готовит игнорируемый project-local runtime `.opencode/node_modules` из записи `opencodePlugin` в `.agent-1c/dependency-lock.json`. Требуются Node.js 22+ и npm; после init/update/switch OpenCode Desktop нужно полностью перезапустить, чтобы зарегистрировать ITL workspace tools.

`SUPPORT_GUARD` не заменяет lifecycle-защиту ITL. `deny` отказывает при заблокированном объекте, нечитаемом состоянии поддержки и удалении объекта на поддержке; `warn` продолжает с предупреждением, `off` отключает только этот upstream-гейт. Нормальный путь — изменение через расширение. `support-edit` применяют только для осознанного изменения `Ext/ParentConfigurations.bin`; ручной обход редактированием XML не предлагается.

### Пустые модели субагентов

При переносе `SUBAGENT_MODEL_*` пустая строка после `=` означает наследование модели клиента. Если в ранее созданной карте `aiRules.modelTiersByClient` вместо модели оказались соседнее присваивание или комментарий, обновление сохранит эту карту как пользовательскую. Через `/economymode models` восстановите выбор затронутого клиента, оставив наследуемые уровни пустыми. Затем выполните штатный `update-ai-rules` из master и начните новый сеанс. Сгенерированные файлы агентов вручную не меняйте.

## UI-инструменты

Workflow фиксирует версии `agent-browser` и Windows-MCP в `.agent-1c/dependency-lock.json`, best-effort готовит их при init/update и регистрирует напрямую как `stdio`. Они не используют on-demand facade, port registry или desktop lock. `agent-browser` получает отдельный `AGENT_BROWSER_SESSION` для каждого worktree и core skill profile; Windows-MCP запускается клиентом через `uvx ... serve` со штатным набором tools, без autostart и без изменения telemetry.

Проверка и восстановление: `agent-1c.ps1 -Action ui-tools-status`, `-Action install-agent-browser`, `-Action install-windows-mcp` или `-Action install-ui-tools`. Статус `configured` означает только наличие MCP-записи, а не доказательство живого процесса. Пользовательская запись с тем же ключом сохраняется и показывается как `external`; отсутствие инструмента даёт WARN и точную команду установки.

## Проверка ITL

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `ITL_YAXUNIT_TESTING` | Запуск YAxUnit для локальных алгоритмических тестов | `auto`/`manual`/`off`, default `auto` | user/`/itl-litemode` |
| `ITL_VANESSA_TESTING` | Запуск Vanessa Automation | `auto`/`manual`/`off`, default `auto` | user/`/itl-litemode` |
| `ITL_CHECK_EVENT_LOG` | Проверка журнала регистрации | `auto`/`manual`/`off`, default `auto` | user/`/itl-litemode` |
| `ITL_VERIFICATION_REPAIR_MAX_ATTEMPTS` | Явный максимум полных прогонов в новой repair-сессии `/itl-verify-fix`; значение фиксируется при старте сессии | целое `1..100`, без настройки общий предел отсутствует | user |
| `ITL_VERIFICATION_MODEL` | Модель оценки: текущая правка или прежние накопленные обязательства; обновление однократно записывает default, явный последующий выбор сохраняется | `change`/`cumulative`, default `change` | user |
| `VERIFICATION_POLICY` | Политика result/close | `warn`/`block`, default `warn` | user |
| `ITL_APPROVAL_DELIVERY` | Кто утверждает изменения перед помещением в хранилище или слиянием: `ask` — вы, `auto` — агент; тесты выполняются в обоих случаях | `ask`/`auto`, default `ask` | user |
| `ITL_APPROVAL_KB` | Кто утверждает новые и изменённые статьи базы знаний вместе с оглавлением: `ask` — вы, `auto` — агент | `ask`/`auto`, default `ask` | user |
| `ITL_APPROVAL_MANTIS` | Кто утверждает тексты ответов в Mantis и перевод в «Решено»: `ask` — вы, `auto` — агент | `ask`/`auto`, default `auto` | user |
| `GITHUB_TOKEN` | Необязательный GitHub API token: поднимает лимит API (60 → 5000 запросов в час), в том числе для загрузки ассетов | строка или пусто; имеет приоритет | user/secret |
| `GH_TOKEN` | Fallback GitHub token | строка или пусто | user/secret |

## Worktree, порты и защита

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `ITL_PORT_REGISTRY_SCOPE` | Область реестра портов | `machine`/`user`, default `machine` | user |
| `ITL_PORT_REGISTRY_HOME` | Общий writable-каталог реестра | путь или пусто | user |
| `DEV_BRANCH_INFOBASE_ROOT` | Корень копий баз | пусто = `.agent-1c/infobases/dev-branches` | user |
| `BRANCH_SEED_ROOT` | Корень единственного latest-only seed; внутри данные разделяются по hash identity source | пусто = `.agent-1c/branch-seed` | user |
| `DEV_BRANCH_WORKTREE_ROOT` | Родительский каталог worktree | пусто = рядом с проектом; папка `<project>-<safe-branch>` | user |
| `ITL_ARTIFACT_CLEANUP_ENABLED` | Автоочистка после успешных операций | `true`/`false`, default `true` | user |
| `ITL_RESULT_ARTIFACT_KEEP_COUNT` | Последние CF/CFE с манифестами на ветку/контур | целое 1–3650, default `3` | user |
| `ITL_RECOVERY_ARCHIVE_KEEP_COUNT` | Последние архивы восстановления на ветку/контур | целое 1–3650, default `2` | user |
| `ITL_RUN_ARTIFACT_KEEP_COUNT` | Минимум завершённых прогонов каждого типа | целое 1–3650, default `3` | user |
| `ITL_RUNTIME_ARTIFACT_RETENTION_DAYS` | Минимальный возраст лишних завершённых прогонов | дни 1–3650, default `7` | user |
| `ITL_DIAGNOSTIC_ARTIFACT_RETENTION_DAYS` | Минимальный возраст расходных файлов завершённых диагностик с manifest производителя; оригиналы и активные файлы сохраняются | дни 1–3650, default `7` | user |
| `DEV_BRANCH_UNSAFE_ACTION_PROTECTION_SETUP` | Fallback-подтверждение для копии при отсутствии master-маркера | `manual-confirm`/`skip`, default `manual-confirm` | user/init |

## Веб-публикация

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `WEB_PUBLISH_BY_DEFAULT` | Публиковать новые ветки | `true`/`false`, default `false` | user |
| `WEB_PUBLISH_AUTO` | Автоматическая публикация | `true`/`false`, default `false` | user |
| `WEBINST_PATH` | Путь к `webinst.exe` | пусто = рядом с платформой | user/init |
| `APACHE_KIND` | Вариант Apache | default `apache24` | user |
| `APACHE_HTTPD_CONF_PATH` | Путь к `httpd.conf` | путь или пусто | user |
| `WEB_PUBLICATION_ROOT` | Каталог публикаций | путь или пусто | user |
| `WEB_PUBLICATION_URL_BASE` | Базовый URL | default `http://localhost` | user |

## Vanessa Automation

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `VANESSA_AUTOMATION_ROOT` | Явный пользовательский каталог VA; managed default адресуется через immutable-кэш | default `.agent-1c/tools/va` как логический managed marker | helper/user |
| `YAXUNIT_INSTALL_ROOT`, `YAXUNIT_TESTS_PATH`, `YAXUNIT_REPORTS_PATH` | CFE YAxUnit, исходники тестового расширения и JUnit-отчёты | defaults `.agent-1c/tools/yaxunit`, `tests/yaxunit`, `build/test-results/yaxunit` | helper/user |
| `YAXUNIT_TESTS_EXTENSION_NAME`, `YAXUNIT_TEST_TIMEOUT_SECONDS` | Имя тестового расширения и timeout прогона | defaults `tests`, `1800`; имя движка фиксировано как `YAXUNIT` | helper/user |
| `ITL_VANESSA_AUTOMATION_SOURCE_BUILD_ARCHIVE` | Локальный exact ZIP для maintainer-квалификации до публикации pinned artifact | пусто; путь к квалифицированному ZIP, SHA-256 всегда проверяется по lock | maintainer |
| `VANESSA_AUTOMATION_EPF` | Точный путь к EPF в immutable user-local cache (или явный пользовательский путь) | определяется helper | helper |
| `VANESSA_AUTOMATION_VERSION` | Установленная версия | определяется helper | helper |
| `VANESSA_FEATURES_PATH` | Каталог feature-файлов | default `tests/features` | user |
| `VANESSA_REPORTS_PATH` | Каталог отчетов | default `build/test-results/vanessa` | user |
| `VANESSA_TESTCLIENT_MANIFEST` | Project-defined manifest профилей/топологии TestClient; override для `vanessaAutomation.testClientManifestPath` | JSON schema 1; tracked-файл не содержит паролей, только `passwordEnv` | user |
| `VANESSA_TEST_PORT_RANGE` | Диапазон TestClient | default `48051..48150` | user |
| `VANESSA_TEST_PORT` | Порт текущей ветки | назначается helper | helper |
| `VANESSA_TEST_FOREIGN_WAIT_MODE` | Реакция на чужие процессы | `warn`/`wait`, default `warn` | user |
| `VANESSA_TEST_FOREIGN_QUIET_SECONDS` | Quiet period в `wait` | default `60` | user |
| `VANESSA_TEST_FOREIGN_WAIT_TIMEOUT_SECONDS` | Timeout ожидания | default `600` | user |
| `VANESSA_TEST_TIMEOUT_SECONDS` | Timeout прогона; если не задан — `1800` или оценка по журналу проверок: 120 с + 1,5 × p90 выбранных feature, не больше `7200` | не задан | user |
| `VANESSA_TEST_CLIENT_STARTUP_TIMEOUT_SECONDS` | Timeout TestClient | default `300` | user |
| `VANESSA_TESTCLIENT_CONNECT_TIMEOUT_SECONDS` | Прогон падает `ITL_VANESSA_TESTCLIENT_NOT_STARTED`, если TESTMANAGER за это время не запустил ни одного своего TestClient (например, окно ошибки платформы); `0` отключает | default `300` | user |
| `VANESSA_TEST_WINDOW_SEARCH_TIMEOUT_SECONDS` | Timeout поиска окна | default `60` | user |
| `VANESSA_EVENT_LOG_LEVELS` | Уровни журнала | default `Error` | user |
| `VANESSA_EVENT_LOG_CLOCK_SKEW_SECONDS` | Допуск времени | default `5` | user |
| `VANESSA_EVENT_LOG_READER` | Reader журнала | `auto` или поддержанный reader | user |

## Vanessa UI MCP

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `VANESSA_MCP_INSTALL_ROOT` | Явный пользовательский каталог; managed default адресуется через immutable-кэш | default `.agent-1c/tools/vanessa-mcp` как логический managed marker | helper/user |
| `VANESSA_MCP_CLIENT_CFE_PATH` | Точный путь к client CFE в immutable user-local cache | определяется helper | helper |
| `VANESSA_MCP_CLIENT_CFE_VERSION` | Версия client CFE | определяется helper | helper |
| `VANESSA_MCP_CLIENT_CFE_SHA256` | SHA256 client CFE | определяется helper | helper |
| `VANESSA_MCP_VA_EXTENSION_CFE_PATH` | Точный путь к VA extension CFE в immutable user-local cache | определяется helper | helper |
| `VANESSA_MCP_VA_EXTENSION_CFE_VERSION` | Версия VA extension | определяется helper | helper |
| `VANESSA_MCP_VA_EXTENSION_CFE_SHA256` | SHA256 VA extension | определяется helper | helper |
| `VANESSA_MCP_PORT_RANGE` | Диапазон портов | default `9874..9973` | user |
| `VANESSA_MCP_TESTCLIENT_PORT_RANGE` | Отдельный диапазон TestClient экземпляров on-demand MCP | default `48151..48250` | user |
| `VANESSA_MCP_PORT` | Legacy branch-wide порт; stdio-фасада его не использует | пусто | helper |
| `VANESSA_MCP_URL` | Legacy branch-wide URL; stdio-фасада его не использует | пусто | helper |

## ROCTUP MCP

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `ROCTUP_MCP_ENABLED` | Доступность integration | default `true` | user |
| `ROCTUP_MCP_REQUIRED` | Блокировать без MCP | default `false` | user |
| `ROCTUP_MCP_INSTALL_ROOT` | Явный пользовательский каталог; managed default адресуется через immutable-кэш | default `.agent-1c/tools/roctup-mcp-toolkit` как логический managed marker | helper/user |
| `ROCTUP_MCP_PORT_RANGE` | Диапазон портов | default `6003..6102` | user |
| `ROCTUP_DATA_CHANGES` | Изменение данных через `execute_code` в ИБ ветки: `auto` выполняет `Записать` и привилегированный режим без окна, остальные опасные слова сразу отклоняет; `confirm` спрашивает в окне ROCTUP на каждый вызов | `auto`, `confirm`; default `auto` | user |
| `ROCTUP_MCP_TOOLKIT_EPF` | Точный путь к toolkit EPF в immutable user-local cache (или явный пользовательский путь) | определяется helper | helper |
| `ROCTUP_MCP_VERSION` | Установленная версия | определяется helper | helper |
| `ROCTUP_MCP_SHA256` | SHA256 toolkit | определяется helper | helper |
| `ROCTUP_MCP_PORT` | Порт текущей ветки | назначается helper | helper |
| `ROCTUP_MCP_URL` | URL текущей ветки | назначается helper | helper |
| `ROCTUP_MCP_HEALTH_URL` | Health endpoint | назначается helper | helper |

## vibecoding1c MCP

| Ключ | Назначение | Значения/default | Владелец |
|---|---|---|---|
| `VIBECODING1C_MCP_DISTRIBUTION_REPO` | Репозиторий distribution | configured ITL URL | init/user |
| `VIBECODING1C_MCP_DISTRIBUTION_PATH` | Локальный checkout override | путь или пусто | user |
| `VIBECODING1C_MCP_REGISTRY_REPO` | Репозиторий registry | configured ITL URL | init/user |
| `VIBECODING1C_MCP_REGISTRY_PATH` | Локальный registry override | путь или пусто | user |
| `PATH_METADATA` | Local metadata endpoint path | путь или пусто | helper/user |
| `PATH_CODE` | Local code endpoint path | путь или пусто | helper/user |
| `PATH_BASES` | Local bases endpoint path | путь или пусто | helper/user |
| `USE_GPU` | Использование GPU local provider | `true`/`false`, default `false` | user |
