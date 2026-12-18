# Test Plan

## Compatibility baseline

Use an existing simple 1С project with one source infobase and one configuration branch.

- init wizard asks the current questions and creates the same project shape;
- new branch gets one branch infobase;
- `/itl-check` uses the same YAxUnit, Vanessa and event-log scope;
- `/itl-result` exports the same CF or CFE paths;
- storage review, auto commit and lock commands keep their current reports;
- update-workflow does not create a component migration commit.

## Component routing

Use a project with one 1С configuration, one JS web component and one Rust native component.

- a 1С-only change does not run Rust or service builds;
- a Rust-only change does not start 1С;
- a cross-component change runs declared dependency and integration checks;
- an ambiguous request stops before mutation;
- a wrong infobase, repository or MCP fails closed.

## Source provider matrix

| Component | Provider | Required proof |
|---|---|---|
| PM5 configuration | Git | exact XML commit, 1С load, `/itl-check`, Git delivery receipt |
| Legacy 1С configuration | onec-storage | lock scope, review or auto decision, storage version |
| Python/Go/Rust service | Git | unit/integration tests, package hash, commit |
| Rust native | Git | Cargo/CMake/MSVC/SDK proof, native tests, package hash |
| Local experiment | local | explicit result receipt before release |

## Standalone

- initialize web-only project without platform or infobase questions;
- initialize Python-only project without 1С runtime;
- run local tests while GitLab, Jenkins and optional MCP are unavailable;
- produce project and component manifests with hashes;
- verify no 1С process is launched.

## PM5 GitLab migration

- project master pins exact PM5 and extension commits;
- new branch uses the pinned XML source and a separate working infobase;
- a separate service repository is pinned by project manifest;
- Git and legacy storage components coexist without sharing a write route;
- a release tag reproduces all component revisions;
- a failed remote fetch leaves local verified work usable and reports the missing evidence.

## Required evidence

- component inventory and resolved context;
- per-component source identity;
- per-component test and build results;
- delivery receipt for Git or storage;
- aggregate project manifest;
- compatibility proof for the unchanged legacy route;
- explicit partial or unverified status for unavailable external systems.

