#!/usr/bin/env bash
# Usage: bash tests/ssh.sh git@gitlab.com:<group>/<repo>.git
# Creates the sandbox check-repos-ssh from tests/sbxenv-ssh.yaml with one SSH repo (scratch) and one that does not
# exist (ghost), asserts the clone and the status, asserts again after a stop and a start, and removes the sandbox.
# The URL is a private or public GitLab project that the SSH agent of the instance can read. Pass it on the command
# line only: no file holds it. The instance needs ssh.agentForwardingEnabled and an agent with one key.
# Run build.sh in sbx-stack-base first.
# The single-quoted check commands expand in the sandbox's shell, not here.
# shellcheck disable=SC2016
set -euo pipefail

url=${1:?usage: bash tests/ssh.sh git@gitlab.com:<group>/<repo>.git}
repo=$(cd "$(dirname "$0")/.." && pwd)
env_file=$repo/tests/sbxenv-ssh.yaml
hub=$repo/tests/hub # the workspace path of tests/sbxenv-ssh.yaml
name=check-repos-ssh
ghost_url=${url%/*}/sbx-no-such-repo-0.git # the same group, a repo that does not exist
branch=sbx/check
log=$(mktemp)
fails=0

remove_all() {
  sbx env rm --force --no-input --name "$name" "$env_file" >/dev/null 2>&1 || true
  rm -rf "$hub"
}

cleanup() {
  # KEEP=1 leaves the sandbox and the hub for a look after a failure.
  [ -n "${KEEP:-}" ] || remove_all
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <sh script>: the script runs in the sandbox, in the workspace
check() {
  if sbx exec "$name" sh -c "export GIT_TERMINAL_PROMPT=0; $2" >>"$log" 2>&1; then
    pass "$1"
  else
    fail "$1"
  fi
}

make_hub() {
  rm -rf "$hub"
  mkdir -p "$hub"
  git init -q "$hub"
  printf '# a hub for the check\n' >"$hub/CLAUDE.md"
  git -C "$hub" add -A
  git -C "$hub" -c user.name=check -c user.email=check@example.invalid commit -q -m "the hub"
}

assertions() {
  local s=$1
  check "the status is failed$s" '[ "$(head -n1 ~/.sbx-repos/status)" = failed ]'
  check "the status names ghost and the clone step$s" 'grep -q "^ghost: clone: " ~/.sbx-repos/status'
  check "the status has no line for scratch$s" '! grep -q "^scratch" ~/.sbx-repos/status'
  check "scratch is a clone on the task branch$s" "[ \"\$(git -C scratch branch --show-current)\" = $branch ]"
}

sbx kit validate "$repo" >>"$log" 2>&1 || { tail -20 "$log"; echo "FAIL the kit is invalid"; exit 1; }

make_hub
if ! sbx env create --force --no-input --name "$name" --kit-arg "map=scratch=$url,ghost=$ghost_url" \
  --env-arg repos=scratch,ghost "$env_file" >>"$log" 2>&1; then
  tail -20 "$log"
  echo "FAIL create $name"
  exit 1
fi
pass "the create of $name exits 0"
assertions ""

check "a commit in scratch" 'git -C scratch -c user.name=check -c user.email=check@example.invalid \
  commit -q --allow-empty -m work && git -C scratch rev-parse HEAD >/tmp/head-before'
sbx stop "$name" >>"$log" 2>&1
sbx exec "$name" true >>"$log" 2>&1
assertions " (after stop and start)"
check "the commit before the stop is still HEAD" '[ "$(git -C scratch rev-parse HEAD)" = "$(cat /tmp/head-before)" ]'

if [ -z "${KEEP:-}" ]; then
  remove_all
  if sbx ls | grep -q "^$name "; then fail "the sandbox $name is gone"; else pass "the sandbox $name is gone"; fi
fi

if [ "$fails" -gt 0 ]; then
  echo "--- the last lines of the log ---"
  tail -30 "$log"
  echo "$fails failed"
  exit 1
fi
echo "all passed"
