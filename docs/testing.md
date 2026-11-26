# Testing

The kit has three test scripts in `tests/`. Run each from the repo root.

| Script | Needs sbx | Needs network | Needs a GitLab project |
| --- | --- | --- | --- |
| `tests/hook.sh` | no | no | no |
| `tests/check.sh` | yes | yes (public GitHub repos) | no |
| `tests/ssh.sh` | yes | yes | yes |

## tests/hook.sh

Tests the startup command (`files/usr/local/bin/sbx-repos`) alone, on the host. It needs only `bash` and `git`. It
uses local bare repos as origins (`file://` URLs), a temporary `HOME` and a temporary hub. Each test runs in a fresh
setup.

```bash
bash tests/hook.sh
```

It prints `FAIL <test>` with the output of each failed test, then `<passed>/<total> passed`. It exits 1 on a failure.

It covers:

- An empty `TASK_REPOS` gives `ok` and clones nothing.
- A clone starts the task branch from the default branch of origin, with no upstream, and the log holds the step.
- A task branch that exists on origin is checked out and tracks origin.
- `TASK_BASE` as a branch and as a tag. An unknown base gives `branch: base nope not found`, and leaves no clone and
  no temporary folder.
- A task branch that equals the default branch.
- An unset `HOME` still exits 0.
- Names are trimmed. A bad name gives `name: invalid repo name` with unsafe characters shown as `?`. The good name
  is still cloned.
- An existing clone is untouched: a local commit and the remote ref stay as they are.
- Hub files are copied and added to the clone's exclude, with special characters escaped. The clone has a clean
  status.
- Hub files never overwrite a tracked file, and never follow a symlink of the clone.
- The setup step gets its working folder and its env (`SBX_REPO`, `SBX_REPO_DIR`, `TASK`, `TASK_BRANCH`).
- A failed setup step runs again at the next start, until it passes. Then the clone is marked done and is skipped.
- A failed clone is retried at the next start and leaves no temporary folder.
- A name that is not in the map fails and does not stop the other repos.
- A name that is a path of the hub fails.
- The clones and the temporary folders are excluded in the hub, once, also after a second run.
- The status is `running` while the setup step runs, and the final value after.

## tests/check.sh

The end-to-end check in real sandboxes. It needs sbx and the base image: run `build.sh` in [sbx-stack-base](https://github.com/abrose/sbx-stack-base) first.
It needs no token. The repos are two public repos of the owner `docker`, and the kit [sbx-kit-github](https://github.com/abrose/sbx-kit-github) is bound to that
owner. The map and the kits are in `tests/sbxenv.yaml`.

```bash
bash tests/check.sh
```

`KEEP=1` keeps the sandboxes and the hub after the run, for a look after a failure.

```bash
KEEP=1 bash tests/check.sh
```

What it does:

1. It refuses to run when sbx holds a global `github` secret. It binds no token.
2. It validates the kit with `sbx kit validate`.
3. It makes a hub in `tests/hub` with a placeholder `.env` and a setup script for the first repo, and a `CLAUDE.md`.
4. It creates `check-repos` with the two repos, and asserts. Then it stops and starts the sandbox, and asserts again.
5. It creates `check-repos-bad` with one good repo and one that does not exist.
6. It removes the sandboxes and the hub, and checks that they are gone.

It covers:

- The create exits 0, also when a clone fails.
- The sandbox runs on the base image.
- The status is `ok` and has no other line.
- Each repo is a clone on the task branch, with no change.
- The hub file is copied into the first repo only, and the setup step ran there with its env.
- The hub root has no change.
- After a stop and a start: the same assertions. A commit made before the stop is still `HEAD`. The status file is a
  new file (a new inode), which proves that the command ran again at the start.
- `check-repos-bad`: the status is `failed` with a `ghost: clone: ...` line. The repo that exists is cloned anyway.
  The failed clone left no folder and no temporary folder. `sbx exec` still works.

## tests/ssh.sh

The same kind of check for SSH URLs. It needs a GitLab project that the SSH agent of the sbx instance can read. The
project can be private or public. The instance needs `ssh.agentForwardingEnabled` and an agent with one key. See the
README of [sbx-kit-gitlab](https://github.com/abrose/sbx-kit-gitlab#the-ssh-agent) for the setup. Run `build.sh` in
`sbx-stack-base` first.

```bash
bash tests/ssh.sh git@gitlab.com:<group>/<repo>.git
```

Pass the URL on the command line only. No file holds it. `KEEP=1` keeps the sandbox and the hub.

Clone sbx-kit-gitlab next to this repo first. The environment is `tests/sbxenv-ssh.yaml`. It uses the local `sbx-kit-gitlab` (`../../sbx-kit-gitlab`, a sibling
folder) with the published `gitlab.com` host keys, and this kit from `..`. The project of the check holds
`sbx-kit-gitlab` too, so the check proves the SSH clone with that kit only.

What it does: it creates `check-repos-ssh` with that project (`scratch`) and a project that does not exist (`ghost`,
in the same group). It asserts, stops and starts the sandbox, asserts again, and removes the sandbox.

It covers:

- The create exits 0.
- `scratch` is cloned on the task branch.
- The status is `failed`, with a `ghost: clone: ...` line and no line for `scratch`.
- The same after a stop and a start. A commit made in `scratch` before the stop is still `HEAD`.
- The sandbox is gone at the end.
