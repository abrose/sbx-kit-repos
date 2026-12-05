# sbx-kit-repos

A [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) kit (schema 3, mixin). Use it to run several tasks in
parallel. Each task gets its own sandbox, and each sandbox gets its own set of repos, cloned from their origin. Work
returns to the origin by push and merge request. The kit is for people who run coding agents in `sbx` on a task that
spans more than one repo.

## What you get

- A clone of each repo of the task in the sandbox, each on the task branch.
- One map of `name=URL` pairs for the whole project. Each sandbox picks the names it needs.
- Optional files and a setup script for each repo, from a small "hub" repo that is the workspace.
- A status file that tells you, and the agent, whether the clones worked.
- A restart keeps the work. An existing clone is never changed.

## Quick start

1. Install `sbx` v0.54.0 or newer (the version the tests ran on), and have the repos of your project on a forge such as GitHub.
2. Add the kit to the project file, with the `map` of your repos. See "Use".
3. Add the forge kit for each forge. For GitHub, add [sbx-kit-github](https://github.com/abrose/sbx-kit-github). For GitLab, see "GitLab and SSH URLs".
4. Make a small git repo as the hub (the workspace). Set `workspace.path` to it and `clone: true`.
5. Pass the names of the repos of this task as `repos`, and the task branch as `branch`.
6. Create the sandbox. Use `--env-arg` for each value:

   ```bash
   sbx env create --name <sandbox> --env-arg repos=<repo>,<repo2> --env-arg branch=<branch> <project file>
   ```

7. Check the result in the sandbox:

   ```bash
   sbx exec <sandbox> sh -c 'cat ~/.sbx-repos/status'
   ```

   The first line is `ok` when all repos are cloned. Each repo is in `<workspace>/<repo>`, on the task branch.

## Use

```yaml
schemaVersion: "1"
agent: sbx-kit-claude
args:
  task: {default: ""}
  branch: {default: ""}
  base: {default: ""}
  repos: {default: ""}
kits:
  - docker.io/docker/sbx-kit-claude:latest
  - source: git+https://github.com/abrose/sbx-kit-repos.git   # newest commit of main; add #ref=<sha> to keep one
    args:
      map: "<repo>=https://github.com/<owner>/<repo>.git,<repo2>=https://github.com/<owner>/<repo2>.git"
  - source: git+https://github.com/abrose/sbx-kit-github.git
    args: {owner: <owner>}
workspace:
  path: <hub>
  clone: true
env:
  TASK: ${{ env.args.task }}
  TASK_BRANCH: ${{ env.args.branch }}
  TASK_BASE: ${{ env.args.base }}
  TASK_REPOS: ${{ env.args.repos }}
```

`tests/sbxenv.yaml` is a working example. The kit allows no host. The forge kit of each repo (for example
`sbx-kit-github`) allows its own host.

### Arg

| Arg | Default | Meaning |
| --- | --- | --- |
| `map` | `""` | `name=url` pairs with commas between them. The URL is the origin of the repo. It holds no credential. |

The pattern allows `A-Z a-z 0-9 @ : / . _ ~ % + -` in a URL. A space, a quote, `?`, `#` and `=` are refused.
A name starts with a letter or a digit.

### Env values

The startup command reads these from the sandbox env:

| Variable | Meaning |
| --- | --- |
| `TASK_REPOS` | The names of the repos of this task, with commas between them. Each name needs an entry in `map`. |
| `TASK_BRANCH` | The task branch. Required when `TASK_REPOS` is not empty. |
| `TASK_BASE` | The branch to start the task branch from. Empty: the default branch of origin. |
| `TASK` | The task name. The setup steps read it. |

### The hub

The workspace is a small "hub" repo (`clone: true`). Each repo of the task becomes a clone in `<workspace>/<repo>`.

```text
<hub>/
├── CLAUDE.md               # optional: project context for the agent
├── files/<repo>/...        # optional: copied into each clone of <repo>. Placeholders only, never a secret
└── setup/<repo>.sh         # optional: run in the VM after the copy (links, wiring)
```

Everything in the hub is readable in the VM, its history too. Put no secret in it. The hub should have no untracked
file, no ignored file and no stash. A hub file at the root is shared context, not a place for task work.

A setup step must add each path it creates to `"$SBX_REPO_DIR/.git/info/exclude"`. Else the clone has an untracked
file, and the tree is dirty. A tool such as `sbx-task` (in [sbx-utils](https://github.com/abrose/sbx-utils)) reports
this as `dirty tree`:

```bash
printf '/%s\n' <path> >>"$SBX_REPO_DIR/.git/info/exclude"
```

The setup step gets `SBX_REPO`, `SBX_REPO_DIR`, `TASK` and `TASK_BRANCH` in its env.

### Push the work

A new task branch has no upstream. The agent pushes with `git push -u origin <branch>`. If `TASK_BRANCH` already
exists on origin, the clone checks it out and tracks it.

## GitLab and SSH URLs

A `map` entry can hold an SSH URL, for example `<repo>=git@gitlab.com:<group>/<repo>.git`. The clone signs with the
forwarded SSH agent of your Mac. No key enters the VM. You need two more things:

1. A kit that pins the host keys and opens port 22 for the host. [sbx-kit-gitlab](https://github.com/abrose/sbx-kit-gitlab)
   does this for GitLab. Add it to the project file next to this kit. Without it, the clone fails and the status shows
   `<repo>: clone: ...`.
2. The SSH agent settings of the sbx instance. See
   [The SSH agent](https://github.com/abrose/sbx-kit-gitlab#the-ssh-agent) and
   [The host keys](https://github.com/abrose/sbx-kit-gitlab#the-host-keys) in the README of sbx-kit-gitlab.

A project with HTTPS URLs only needs neither. A start without an agent still works.

`tests/sbxenv-ssh.yaml` is a working example. `<group>` and `<repo>` are placeholders.

## Limits

- One GitHub owner per sandbox: all GitHub repos of the map must belong to the owner of the one `sbx-kit-github` entry.
- GitLab works over SSH URLs only. See "GitLab and SSH URLs".
- An existing clone is never fetched or changed. To start over, remove the sandbox.
- A repo URL holds no credential. The forge kit and the sbx proxy supply the token.
- A failed repo does not stop the start. Read the status file after each create and start.
- The kit filters no URL scheme: see [docs/how-it-works.md](docs/how-it-works.md#security) for the detail.

## More

- [docs/how-it-works.md](docs/how-it-works.md): the startup command step by step, the status file, security.
- [docs/testing.md](docs/testing.md): the tests, what each needs and what it covers.

## License

MIT. See [LICENSE](LICENSE).
