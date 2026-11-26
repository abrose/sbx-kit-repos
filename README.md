# sbx-kit-repos

A mixin kit for Docker `sbx`. It clones the repos of one task from their origin into the workspace of the VM.
Use it when a task spans several repos and the sandbox must hold a clone of each.

The workspace is a small "hub" repo (`clone: true`). Each repo of the task becomes a clone in `<workspace>/<repo>`.
The kit allows no host. The forge kit of each repo (for example `sbx-kit-github`) allows its own host.

## Use

```yaml
kits:
  - docker.io/docker/sbx-kit-claude:latest
  - source: git+https://<kit host>/<kit owner>/sbx-kit-repos.git#ref=<sha>
    args:
      map: "<repo>=https://github.com/<owner>/<repo>.git,<repo2>=https://github.com/<owner>/<repo2>.git"
  - source: git+https://<kit host>/<kit owner>/sbx-kit-github.git#ref=<sha>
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

`tests/sbxenv.yaml` is a working example.

## Arg

| Arg | Default | Meaning |
| --- | --- | --- |
| `map` | `""` | `name=url` pairs with commas between them. The URL is the origin of the repo. It holds no credential. |

The pattern allows `A-Z a-z 0-9 @ : / . _ ~ % + -` in a URL. A space, a quote, `?`, `#` and `=` are refused.
A name starts with a letter or a digit.

## Env values

The startup command reads these from the sandbox env:

| Variable | Meaning |
| --- | --- |
| `TASK_REPOS` | The names of the repos of this task, with commas between them. Each name needs an entry in `map`. |
| `TASK_BRANCH` | The task branch. Required when `TASK_REPOS` is not empty. |
| `TASK_BASE` | The branch to start the task branch from. Empty: the default branch of origin. |
| `TASK` | The task name. The setup steps read it. |

## What the startup command does

It runs as `agent`, in the workspace, at the create and at each start. For each name in `TASK_REPOS`, in order:

1. If `<workspace>/<repo>` is a finished clone, it does nothing. The work of the agent stays as it is.
2. It clones the URL from `map` into `<workspace>/<repo>`.
3. If `TASK_BRANCH` exists on origin, it checks that branch out. If not, it creates the branch from `TASK_BASE`, or from
   the default branch of origin. A new task branch has no upstream. The agent pushes with `git push -u origin <branch>`.
4. It copies `<workspace>/files/<repo>/` into the clone and adds each copied path to the clone's `.git/info/exclude`.
5. It runs `<workspace>/setup/<repo>.sh` if it exists. Env: `SBX_REPO`, `SBX_REPO_DIR`, `TASK`, `TASK_BRANCH`. A
   setup step adds each path it creates to `"$SBX_REPO_DIR/.git/info/exclude"`, else the clone has an untracked file
   and `sbx-task rm` reports `dirty tree`: `printf '/%s\n' <path> >>"$SBX_REPO_DIR/.git/info/exclude"`.

A failed step is recorded and the command goes on with the next repo. A clone that failed halfway is removed, so the
next start tries again. A name in `TASK_REPOS` with no entry in `map` is a failure.

## GitLab and SSH URLs

A `map` entry can hold an SSH URL, for example `<repo>=git@gitlab.com:<group>/<repo>.git`. The kit asks for the
`com.docker.sandbox/ssh-agent@1` capability (`optional: true`, `phase: runtime`) and passes `SSH_AUTH_SOCK` to the
startup command. The clone then signs with the forwarded SSH agent of the Mac. No key enters the VM.

An SSH URL needs two more things:

1. A kit that pins the host keys and opens port 22 for the host. `sbx-kit-gitlab` does this for GitLab. Without such
   a kit, the clone fails and the status shows `<repo>: clone: ...`.
2. The SSH agent settings of the sbx instance. See the section "The SSH agent" in the README of the `sbx-kit-gitlab`
   repo.

A project with HTTPS URLs only needs neither. The capability is optional: a start without an agent still works.

`tests/sbxenv-ssh.yaml` is a working example. `<group>` and `<repo>` are placeholders.

## The status file

The command always exits 0, so a failure never stops a start. The result is in the VM:

- `~/.sbx-repos/status`: the first line is `running`, `ok` or `failed`. After `failed`, each line is
  `<repo>: <step>: <message>`. The step is `name`, `path`, `clone`, `branch`, `files` or `setup`.
- `~/.sbx-repos/log`: the output of each step, with times.

Read the status after a create or a start:

```bash
sbx exec <sandbox> sh -c 'cat ~/.sbx-repos/status'
```

The agent context of the kit tells the agent to read the file first and to report each `failed` line.

## The hub layout

```text
<hub>/
├── CLAUDE.md               # optional: project context for the agent
├── files/<repo>/...        # optional: copied into each clone of <repo>. Placeholders only, never a secret
└── setup/<repo>.sh         # optional: run in the VM after the copy (links, wiring)
```

Everything in the hub is readable in the VM, its history too. Put no secret in it. The hub should have no untracked
file, no ignored file and no stash. A hub file at the root is shared context, not a place for task work.

## Limits

- One GitHub owner: `sbx-kit-github` opens the paths of one owner. All GitHub repos of the map must belong to the owner
  of the one `sbx-kit-github` entry.
- GitLab works over SSH URLs only: see "GitLab and SSH URLs".
- An existing clone is never fetched or changed. To start over, remove the sandbox.
- A repo URL holds no credential. The forge kit and the sbx proxy supply the token.
- The kit filters no URL scheme: the `map` pattern accepts `ext::` and `file://`. `sbx-task` (in sbx-utils) checks the
  map before each create.

## Test

Run `build.sh` in `sbx-stack-base` first. Then:

```bash
bash tests/check.sh
```

The check makes a hub in `tests/hub`, creates `check-repos` with two public repos of `docker`, and creates
`check-repos-bad` with a repo that does not exist. It asserts the clones, the branch, the copied files, the setup
step and the status, also after a stop and a start. It binds no token and refuses to run when sbx holds a global
github secret. `KEEP=1` keeps the sandboxes and the hub.

The SSH check needs a GitLab project that the SSH agent of the instance can read:

```bash
bash tests/ssh.sh git@gitlab.com:<group>/<repo>.git
```

It creates `check-repos-ssh` with that project (`scratch`) and a project that does not exist (`ghost`). It asserts that
`scratch` is cloned on the task branch, that the status is `failed` with a `ghost: clone: ...` line only, and the same
after a stop and a start. The project of the check holds `sbx-kit-gitlab` too, so the check proves the SSH clone with
that kit only.
