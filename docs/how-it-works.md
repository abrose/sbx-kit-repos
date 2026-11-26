# How it works

This page describes the internals of `sbx-kit-repos`. For setup, see the [README](../README.md).

## Parts of the kit

| File | Role |
| --- | --- |
| `repos.yaml` | The kit manifest (schema 3, mixin). It declares the `map` arg, the SSH agent capability, the startup command and the agent context. |
| `repos.dockerfile` | Builds the layer that puts `files/` over `/usr` of the sandbox. It sets a fixed mode (`0755`), so the umask of the checkout stays out. |
| `files/usr/local/bin/sbx-repos` | The startup command (a bash script). |

The kit allows no host. The forge kit of each repo (for example `sbx-kit-github`) allows its own host.

## The startup command

It runs as `agent`, in the workspace (the hub), at the create and at each start. The manifest passes the `map` arg as
its one argument and passes `SSH_AUTH_SOCK` through. For each name in `TASK_REPOS`, in order:

1. If `<workspace>/<repo>` is a finished clone, it does nothing. The work of the agent stays as it is.
2. It clones the URL from `map` into `<workspace>/<repo>`.
3. If `TASK_BRANCH` exists on origin, it checks that branch out. If not, it creates the branch from `TASK_BASE`, or
   from the default branch of origin. A new task branch has no upstream. The agent pushes with
   `git push -u origin <branch>`.
4. It copies `<workspace>/files/<repo>/` into the clone and adds each copied path to the clone's
   `.git/info/exclude`.
5. It runs `<workspace>/setup/<repo>.sh` if it exists. Env: `SBX_REPO`, `SBX_REPO_DIR`, `TASK`, `TASK_BRANCH`. A
   setup step adds each path it creates to `"$SBX_REPO_DIR/.git/info/exclude"`, else the clone has an untracked file
   and `sbx-task rm` reports `dirty tree`: `printf '/%s\n' <path> >>"$SBX_REPO_DIR/.git/info/exclude"`.

A failed step is recorded and the command goes on with the next repo. A clone that failed halfway is removed, so the
next start tries again. A name in `TASK_REPOS` with no entry in `map` is a failure.

### Details of each step

- **Names.** The names in `TASK_REPOS` are split at commas and trimmed. An empty name and a repeated name are skipped.
  A name must start with a letter or a digit, use only `A-Z a-z 0-9 . _ -`, and not end in `.git`. Else the failure
  is `name: invalid repo name`, and unsafe characters in the name are replaced with `?` in the status line.
- **Map lookup.** The command splits `map` at commas and compares the part before the first `=`. No entry gives
  `name: not in the repo map`.
- **Path checks.** A name that is a tracked path of the hub gives `path: <repo> is a path of the hub`. An existing
  folder with no `.git` gives `path: <repo> exists and is not a git clone`.
- **Clone in place.** The clone goes first to `<workspace>/.sbx-repos-tmp-<repo>`. The branch is set there. Then the
  folder is moved to `<workspace>/<repo>`. On failure the temporary folder is removed, so no half clone stays.
- **Branch.** The branch step has these cases:
  1. `TASK_BRANCH` empty: failure `TASK_BRANCH is empty`.
  2. The branch exists on origin: switch to it. If a local branch of that name exists, switch to it. Else create a
     tracking branch.
  3. `TASK_BASE` empty: create the branch from `origin/HEAD`, with no upstream.
  4. `TASK_BASE` is a branch on origin: create the branch from `origin/<base>`, with no upstream.
  5. `TASK_BASE` is another ref that resolves to a commit (for example a tag): create the branch from it.
  6. Else the failure is `base <base> not found`.
- **Excludes of the hub.** The command adds `/<repo>/` and `/.sbx-repos-tmp-*/` to the `.git/info/exclude` of the hub.
  So the clones never show as untracked in the hub.
- **Files copy.** See "Security" for the checks. Each copied path goes into the clone's `.git/info/exclude`, with
  `[`, `]`, `\` `*` and `?` escaped.
- **Setup step.** It runs with `bash`, in the clone, with stdin closed. A non-zero exit gives `setup: exit <code>`.
- **Done marker.** After the files and the setup step pass, the command creates `.git/sbx-repos-done` in the clone.
  A clone with the marker is skipped at the next start. A clone with no marker (a failed copy or setup step) runs the
  files and setup steps again, but is not cloned again.

## The status file

The command always exits 0, so a failure never stops a start. The result is in the VM:

- `~/.sbx-repos/status`: the first line is `running`, `ok` or `failed`. After `failed`, each line is
  `<repo>: <step>: <message>`. The step is `name`, `path`, `clone`, `branch`, `files` or `setup`.
- `~/.sbx-repos/log`: the output of each step, with times.

The command writes `running` at the start. At the end it writes the final status to a temporary file and moves it over
`status`. So a reader never sees half a file, and the file gets a new inode at each run.

Read the status after a create or a start:

```bash
sbx exec <sandbox> sh -c 'cat ~/.sbx-repos/status'
```

The agent context of the kit tells the agent to read the file first and to report each `failed` line. It also tells
the agent these points:

- The log is `~/.sbx-repos/log`.
- A repo that failed to clone is missing. The agent must not create it by hand.
- Each clone is on the task branch. The agent pushes with `git push -u origin <branch>`.
- The hub files at the workspace root (`files/`, `setup/`, `CLAUDE.md`) are shared context. The agent does not
  change them.
- Files that the hub copied into a clone (for example `.env`) are in that clone's `.git/info/exclude`. The agent does
  not commit them.

## The hub layout

```text
<hub>/
├── CLAUDE.md               # optional: project context for the agent
├── files/<repo>/...        # optional: copied into each clone of <repo>. Placeholders only, never a secret
└── setup/<repo>.sh         # optional: run in the VM after the copy (links, wiring)
```

Everything in the hub is readable in the VM, its history too. Put no secret in it. The hub should have no untracked
file, no ignored file and no stash. A hub file at the root is shared context, not a place for task work.

## SSH agent

The kit asks for the `com.docker.sandbox/ssh-agent@1` capability (`optional: true`, `phase: runtime`) and passes
`SSH_AUTH_SOCK` to the startup command. A clone over an SSH URL then signs with the forwarded SSH agent of the Mac.
No key enters the VM. Without a host-key kit and an open port 22, the clone fails and the status shows
`<repo>: clone: ...`. The capability is optional, so a start without an agent still works.

## Security

- **Credentials.** A URL in `map` holds no credential. The `map` pattern allows `A-Z a-z 0-9 @ : / . _ ~ % + -` in a
  URL, and refuses a space, a quote, `?`, `#` and `=`. The forge kit and the sbx proxy supply the token.
- **URL schemes are not filtered.** The `map` pattern accepts `ext::` and `file://`. `sbx-task` (in sbx-utils)
  checks the map before each create.
- **Names.** A strict pattern limits repo names. This keeps `..`, slashes and `.git` out of the paths the command
  builds. A name is also shown with unsafe characters replaced in the status.
- **Hub paths.** A repo name that is a tracked path of the hub is refused. So a clone cannot replace hub content.
- **Files copy never overwrites.** A path of `files/<repo>/` that is tracked in the clone is refused (`<path> is
  tracked in <repo>`). The check uses literal pathspecs.
- **Files copy never follows symlinks.** If a parent folder of a path is a symlink in the clone, the copy is refused
  (`<dir> is a symlink in <repo>`). A symlink in the clone at a target path is refused unless the source is a symlink
  too. A path in `.git` is refused (`.git is not allowed in files/<repo>`). The checks run before the first copy.
- **Copied files stay out of git.** Each copied path goes into the clone's `.git/info/exclude`, so it is not
  committed by accident.
- **The hub is not secret.** Everything in the hub, its history too, is readable in the VM. Put placeholders only in
  `files/`.
- **Exit code.** The command always exits 0, so a failure never blocks a start. The status file carries the result.
- **No work is lost.** An existing finished clone is never fetched, reset or changed.
