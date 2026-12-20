# r68 — профиль маршрутизации моделей

Локальная ревизия controlled fork

- tag `itl-main-4469d29f-r68`
- commit `1bbb1ec1a3b393febfdb962b538c35f5d3154e9e`
- parent `2a5539c`
- upstream pin `4469d29f430fe8cbf75079d2b64dbed0650e310a`

## Изменения

- routine agents render `reasoningEffort=medium`;
- architecture and review agents render `reasoningEffort=high`;
- Codex/Omega `/economymode on` has an evidence-backed default map
  `coding=gpt-6.3-astra`, `analysis=chatgpt/gpt-6.2-sol`,
  `light=chatgpt/gpt-6.1-terra`;
- explicit non-empty maps and other clients remain unchanged;
- unknown client, route or model falls back to direct execution.

## Qualification

`tools/validate-rules.ps1` passed with 73 rules, 14 agents, 43 commands and 31
skills. `scripts/check.ps1 -Mode Full -UpstreamCommit
4469d29f430fe8cbf75079d2b64dbed0650e310a` passed all 193 Pester tests with no
skips. The focused model-tier test passed 3/3 after the new effort fields.

The r68 fork is locally qualified. It has not been published to develop or
installed into a working project in this evidence.
