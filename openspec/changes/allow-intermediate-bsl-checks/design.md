# Design

## Context

The earlier classifier deliberately required prior native proof for equivalent edits. The newly accepted trade-off concerns executable changes on the developer's isolated copy only. Native compilation can find errors missed by a fast compiler. An applied error can need a corrective load. RollbackCfg alone cannot undo a successful update or restore application data.

## Goals / Non-Goals

Minimize repeated CheckModules cost on explicit intermediate iterations. Keep the final gate, scope, test modes, restoration guards, production checks and extension rules. No default opt-in, machine service, automatic backups or execution of the analyzed source by OneScript.

## Decisions

- Keep one lifecycle owner and the existing per-infobase process guard. Use the same normal load transaction and partial list. Check the actual bounded Git delta and unchanged BSL surface. Limit the optional compiler adapter to the local supported installation and recognized contexts. Inability to check falls back to native validation.
- Represent a provisional load in the existing branch fields with a distinct status and noncanonical fingerprint. Neither old readers comparing the exact fingerprint nor the proof reuse owner may mistake it for a verified load. Only the active intermediate check may run the selected tests against that exact provisional source. Report partial, never final. Forbid Fast on repair and production requests.
- A matching provisional candidate must undergo native validation on ordinary verification. Only the ordinary owner can return it to the regular path. A changed or corrected candidate goes through the usual checked load. Retain all standard failures, including failed normalization, failed restoration and repair limits. No change to release or shared topology.

## Risks / Trade-offs

The developer accepts that an intermediate edit can leave the local database with invalid code. Correct it in source and repeat the ordinary check. Existing recovery remains necessary after failed normalization or an interrupted operation. The compiler adapter is optional, with no silent download or remote execution. Rollback of the helper leaves an unmatched fingerprint requiring revalidation.
