# Document contract

## Scope record

The package records

- `scopeKind`
- `baseline`
- `selectedChanges`
- `excludedChanges`
- `worktreePath`
- `headCommit`
- `workingTreeState`

`scopeKind` is one of `explicit`, `selected-review-groups`, or `all-since-reset`.
The baseline must identify the last valid branch reset or the explicit user-supplied
base. A date or an inferred old commit is not a sufficient baseline.

## Technical document outline

1. Область изменения
2. Исходная проблема и ожидаемый результат
3. Принятые решения
4. Архитектура и границы ответственности
5. Изменённые объекты и точки интеграции
6. Инварианты, состояния и важные последовательности
7. Совместимость, миграция и обратная совместимость
8. Ошибки, восстановление и ограничения
9. Проверки и фактические результаты
10. Непроверенные вопросы и риски
11. Связанные OpenSpec, ADR, commit и Mantis

## Analyst document outline

1. Что изменилось
2. Для кого доступна функциональность
3. Предусловия и подготовка
4. Основной сценарий
5. Варианты и альтернативные пути
6. Ошибки и отрицательные сценарии
7. Граничные случаи
8. Что осталось без изменений
9. Что проверить аналитику
10. Известные ограничения и вопросы
11. Версия реализации и статус проверки

## Manifest minimum

```json
{
  "schemaVersion": 1,
  "scopeKind": "selected-review-groups",
  "baseline": "...",
  "selectedChanges": [],
  "excludedChanges": [],
  "headCommit": "...",
  "workingTreeState": "clean-or-dirty",
  "verification": [],
  "knownGaps": [],
  "files": {
    "implementation.md": { "sha256": "...", "bytes": 0 },
    "user-guide.docx": { "sha256": "...", "bytes": 0 }
  }
}
```

The actual manifest may contain additional provenance fields. It must not contain
secrets or full private logs.
