# Spec Delta

## MODIFIED Requirements

### Requirement: Preserve user configuration during managed update

Workflow update SHALL add new published default MCPs and update proven unchanged
owned entries in the gateway's source selection, preserving external entries,
overrides, policy/auth, disablement, and selected host/config/provider.
Unproven legacy entries SHALL be preserved. Each migrated client SHALL expose
a single managed ITL gateway. Update MUST replace direct managed contributions
only together with compatible rules, tools, ownership receipts and the capability map.
A conflict that prevents faithful migration MUST leave the affected installation
recoverable with a concrete continuation and no partly activated replacement.

#### Scenario: SPPR appears and a transport override exists
- **WHEN** registry adds SPPR and an existing owned URL differs from its last write
- **THEN** SPPR is added and the override is preserved with a concrete diagnostic

#### Scenario: Registry is unavailable
- **WHEN** registry refresh fails during update
- **THEN** existing connections are retained and freshness is not claimed

#### Scenario: External entry and disabled provider
- **WHEN** a client with a custom external MCP and a deliberately disabled provider migrates successfully
- **THEN** the external entry remains intact, the provider stays disabled and the only managed client entry is the gateway
- **AND** repeated update, refresh and sync do not recreate direct managed endpoints or duplicate a shared config entry

#### Scenario: Disabled reference disappears before its binding changes
- **WHEN** a managed reference is disabled, temporarily absent from a successful catalog sync, and later returns with a different host or binding identity
- **THEN** the historical disabled identity is retained and the returned reference remains disabled
- **AND** only an explicit enablement of the returned reference removes its matching historical denial

#### Scenario: Cursor private MCP switch is available to the read-only observer
- **WHEN** Cursor stores a project MCP switch in its private workspace state and that state can be read without opening user content
- **THEN** the matching managed server identity participates in the disabled-set continuity check
- **AND** if the private state cannot be read, the workflow keeps the existing manual enablement continuation without changing unrelated client settings

#### Scenario: Failure after replacing rules
- **WHEN** update fails after copying the rules and before the gateway configuration is committed
- **THEN** the existing recovery path restores the coherent previous set or resumes the same operation without discarding later user edits
- **AND** an unaffected worktree retains its own completed installation

## ADDED Requirements

### Requirement: Gateway activation evidence

Система SHALL различать установленную версию, подключение реального клиента к шлюзу, доступность внутренней операции и её применимость. Для подтверждения клиентского вызова MUST быть связаны сеанс и запрос клиента, программа, внутренняя операция, проверенная привязка поставщика и соответствующий ответ. Сохраняются отдельные проверки идентичности, готовности и актуальности.

#### Scenario: Работает HTTP, но чат сохранил старое подключение
- **WHEN** новый шлюз отвечает при прямой диагностике, а открытый чат не загрузил его
- **THEN** клиентское подключение не подтверждено и показан поддерживаемый данным клиентом путь перечитывания и повторной проверки

#### Scenario: Чужой индекс
- **WHEN** шлюз подключён и ответ получен от индекса соседнего компонента
- **THEN** ответ не подтверждает привязку или проверку выбранного компонента, а независимые операции остаются доступны
