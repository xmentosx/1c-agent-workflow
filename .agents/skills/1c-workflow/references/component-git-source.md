# Git components as source

Use this only when `.agent-1c/project.json` declares `components`. Without them, and for `onec-storage` or `local` configurations, `sync-master` and branch creation work as before.

## Git master instead of a 1C dump

Applies when the component that owns `src/cf` has `sourceProvider: "git"` and no `repository`/`repositoryPath`. Optional fields: `remote` (name of a configured Git remote, default `origin`) and `ref` (branch, default the project's master).

- `sync-master` fetches that branch and only fast-forwards the local master. It starts no 1C, exports no infobase and creates no commit. The report names the exact commits separately from the state of the files and of the infobase.
- `init-project` in a clone keeps the committed `src/cf`: the infobase supplies only the data seed, nothing is exported or committed over the source.
- Without a remote, or when it is unavailable, master stays where it is. A warning names its commit and date. `new-dev-branch` still works from that exact commit.
- Diverged histories stop with nothing changed. Follow the printed commands: they keep the local commits on their own branch before master is moved. Never force or merge.
- A new or reset branch infobase takes its data from the seed of the source infobase and its configuration from the exact commit, through a normal checked load. The load is skipped only if the seed is proved to hold the same configuration. An interrupted load continues when the same command is repeated.

## External components at an exact commit

`component-restore [-ComponentId <id>]` checks out the recorded full `commit` of external Git components at `repositoryPath`. It clones from `repository` when the folder is missing. Without `-ComponentId` it restores all of them, continues after a failure and returns JSON. The command fails if any requested component is not restored.

| Status | Meaning |
| --- | --- |
| `current`, `restored` | The recorded commit is checked out |
| `unavailable`, `commit-not-found` | The repository cannot be reached, or it does not contain the commit |
| `unpinned`, `moving-ref` | No full commit id is recorded |
| `blocked` | Uncommitted, unpublished or unreadable local work; nothing was changed |

Follow `nextAction` of each entry. Keep restored folders inside the project in `.gitignore`.

## Changing the provider

`component-provider-transition -ComponentId <id> -ComponentSourceProvider git|onec-storage|local` changes only that field in `project.json`. It first checks that the source is committed, that the new provider can be used and that no storage transfer is unfinished. Commit the file afterwards. Git and 1C storage never write the same component: storage commands refuse a Git component even if `SOURCE_USES_REPOSITORY` or `REPOSITORY_PATH` is set.

If the provider was edited by hand during a transfer, `sync-master` warns. Return to `onec-storage` in the named worktree, finish or cancel the transfer, then repeat the transition. After a return to storage bring it to the committed Git source before the next `sync-master`.
