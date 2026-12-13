# Карта платформенных проверок

Исходники workflow на ревизии 7293922b. Для ветки vatest проверена установленная реализация a338bc95. Имена функций ниже относятся к библиотекам agent-1c.*.ps1.

| Операция | Владелец и фактическое поведение |
|---|---|
| check-dev-branch, verify-dev-branch, обновление базы | Update-DevBranchBase → Load-ConfigFromFiles. Точное совпадение отпечатка пропускает загрузку при Auto. Доказательство нормализации проверяется отдельно. При фактической загрузке проверка модулей идёт до применения. Профиль production дополнительно требует полную проверку даже без загрузки, если нет подходящего доказательства. |
| Полная загрузка, частичная, переход на полную после ошибки | Invoke-ConfigLoadWithFallback → Invoke-ConfigLoadDesignerAttempt. Test-MainConfigurationGate6Required возвращает true. Сбой обязательной проверки не даёт перейти к применению. Предыдущая БД остаётся точкой отката до успешного применения. |
| Refresh, синхронизация исходников | Invoke-RefreshDevBranchCore, Invoke-BranchSourceSyncLoad используют тот же Load-ConfigFromFiles. При наличии внешнего снимка восстановлением занимается владелец охватывающей операции. |
| Создание и загрузка расширений, CFE инструментов | Init-DevBranchExtension, Install-DataMcpExtension, Install-VanessaMcpExtensionCfe, Ensure-YAxUnitExtensions. Для расширений отдельно проверяется применимость. У артефактов поставщика и расширения тестов есть особые правила обработки диагностики. |
| Проектные тесты | Ensure-YAxUnitExtensions использует отдельное назначение project-tests. Для проверки модулей используется -AllExtensions. Assert-ProjectTestsApplicable дополнительно проверяет применимость. Нельзя считать результатом проверки основной конфигурации. |
| Экспорт результата и закрытие | Export-DevBranchResult, Close-DevBranch. Определение цели отдельно от режима загрузки. До и после создания файла вызывается Confirm-DevBranchProductionPreparation, что при совпадении полного доказательства допускает повторное использование. Полнота поведенческих тестов проверяется независимо. |
| Дополнительный контур | Update-AuxiliaryContour загружает конфигурацию и расширения. Export-AuxiliaryContourResult при явной production-цели проверяет компоненты через Confirm-ProductionPlatformCheck. Нельзя переносить доказательства между контурами. |
| Release E2E | Get-PlatformCheckProfile выбирает production для release-e2e-*. Сам запуск этих сценариев в эксперимент не входил. |
| Хранилище | Update-BaseFromRepository и Invoke-RepositoryTransferApply / Complete-RepositoryTransferCommit имеют собственные операции UpdateDBCfg, проверки захвата и сравнения. Они не относятся к эксперименту на базе разработки. |

## Назначение команд

- Get-PlatformCheckProfile определяет режим по назначению результата и этапу выпуска.
- Invoke-DesignerGate6CheckLadder собирает /CheckModules с ThinClient, Server, ExternalConnection, применимость расширений при необходимости и /CheckConfig в production. В /CheckConfig входят ConfigLogIntegrity, IncorrectReferences, те же три режима, HandlersExistence, ExtendedModulesCheck.
- Invoke-PlatformGate6NativeCheck требует завершившегося процесса, корректного DumpResult и журнала Out. В общем случае для успеха нужны два нуля и отсутствие оставшихся диагностик. Категории разделяются в agent-1c.platform-diagnostics.ps1.
- Для применимой проверки прежних структурных замечаний перед редактированием может понадобиться ещё один /CheckConfig. Источник сравнения должен соответствовать исходному состоянию всей дельты. Одного старого журнала или последней загрузки недостаточно.
- Подтверждение production хранит отпечаток квалификации и SHA-256 артефактов. Прежняя development-запись содержит пропуск configuration, а не его успешный результат.
- Ранее итоговый отчёт при not-required-development объяснял стоимость, четыре группы проверок и прямой запуск. Отсутствие результата не является признаком пропуска.
