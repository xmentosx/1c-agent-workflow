# Spec Delta

## MODIFIED Requirements

### Requirement: Qualification freezes an installable release

Release qualification SHALL freeze its composition, required dependencies and
artifacts and bind proof to the corresponding installable candidate. Subsequent
registrations MUST remain for the next release without changing the frozen
release or losing their queue entries.

After the frozen `PromoteRelease` candidate is published to `develop`,
promotion SHALL use the exact candidate commit and tree and applicable passed
Develop and full Release evidence. Late registrations MUST NOT block this
promotion or trigger another qualification. Restarting `PromoteRelease` SHALL
resolve the unfinished promotion before starting a new one. Existing checks for
remote movement, protected publication and local-only develop commits MUST
still apply. Standalone `ReleaseMaster` SHALL continue to require an empty queue.

#### Scenario: New task registers during qualification

- **WHEN** a task registers after a release has frozen its composition
- **THEN** the current qualification keeps its candidate and completion preserves the newer task for the next release

#### Scenario: A late registration is present during master promotion

- **WHEN** the frozen candidate has passed Develop and full Release, `origin/develop` is at its exact commit and tree, and another entry is registered before master promotion
- **THEN** `PromoteRelease` publishes the qualified tree through the existing protected process without another gate run
- **AND** the late entry keeps its registered base and head for the next publication

#### Scenario: Promotion resumes with a newer queue after interruption

- **WHEN** a process stops after pushing its qualified candidate to `develop` and later registrations are present when `PromoteRelease` resumes
- **THEN** the saved candidate is promoted before any newer candidate is selected
- **AND** recovery only clears matching published base/head pairs, preserves later entries including a newer head of the same queue ID, and retains the checkpoint until remote completion is confirmed

#### Scenario: Protected master publication already landed

- **WHEN** master already contains the qualified tree from the interrupted promotion
- **THEN** recovery verifies the published tree and completes or confirms the develop reconciliation without another gate run
- **AND** an already reconciled develop is accepted only with the same tree and the exact frozen candidate and published master as its parents

#### Scenario: Frozen promotion cannot prove that it is safe to continue

- **WHEN** the remote refs fail their expected-state checks, master reconciliation would change the candidate, or the exact candidate or applicable proof cannot be validated
- **THEN** frozen promotion stops with the failed check and its recovery path, preserving the queue and checkpoint
- **AND** it does not start a new publication from the later queue as part of that invocation

#### Scenario: Standalone release is requested with pending registrations

- **WHEN** `ReleaseMaster` is invoked independently with a non-empty develop queue
- **THEN** it refuses the release under its existing admission rule and preserves all registrations
