#!/usr/bin/env bash
# Makes a hub, creates the sandbox check-repos from tests/sbxenv.yaml with two public repos, asserts with sbx exec,
# asserts again after a stop and a start, and removes the sandbox. A second sandbox, check-repos-bad, has a repo that
# does not exist. It needs no token: the repos are public repos of the owner docker.
# Run build.sh in sbx-stack-base first.
# The single-quoted check commands expand in the sandbox's shell, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
env_file=$repo/tests/sbxenv.yaml
hub=$repo/tests/hub
good=check-repos
bad=check-repos-bad
a=sbx-kits-contrib # the two repos of the map in tests/sbxenv.yaml
b=code-of-conduct
branch=sbx/check
log=$(mktemp)
fails=0

# has_github_secret <scope>: sbx has a github service secret in the scope ("(global)" or a sandbox name)
has_github_secret() {
  sbx secret ls 2>/dev/null | awk -v scope="$1" '$1 == scope && $2 == "service" && $3 == "github" { found = 1 }
    END { exit !found }'
}

remove_all() {
  local n
  for n in "$good" "$bad"; do
    sbx env rm --force --no-input --name "$n" "$env_file" >/dev/null 2>&1 || true
  done
  rm -rf "$hub"
}

cleanup() {
  # KEEP=1 leaves the sandboxes and the hub for a look after a failure.
  [ -n "${KEEP:-}" ] || remove_all
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <sandbox> <what> <sh script>: the script runs in the sandbox, in the workspace
check() {
  if sbx exec "$1" sh -c "export GIT_TERMINAL_PROMPT=0; $3" >>"$log" 2>&1; then
    pass "$2"
  else
    fail "$2"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# create <sandbox> <repos>: the create must exit 0, also when a clone fails
create() {
  if ! sbx env create --force --no-input --name "$1" --env-arg "repos=$2" "$env_file" >>"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $1"
    exit 1
  fi
  pass "the create of $1 exits 0"
}

make_hub() {
  rm -rf "$hub"
  mkdir -p "$hub/files/$a" "$hub/setup"
  git init -q "$hub"
  printf 'API_KEY=placeholder\n' >"$hub/files/$a/.env"
  printf '%s\n' '#!/usr/bin/env bash' \
    'printf "%s %s %s\n" "$SBX_REPO" "$TASK" "$TASK_BRANCH" >"$SBX_REPO_DIR/.git/setup-ran"' >"$hub/setup/$a.sh"
  printf '# a hub for the check\n' >"$hub/CLAUDE.md"
  git -C "$hub" add -A
  git -C "$hub" -c user.name=check -c user.email=check@example.invalid commit -q -m "the hub"
}

assertions() {
  local s=$1 r
  check "$good" "the status is ok$s" '[ "$(head -n1 ~/.sbx-repos/status)" = ok ]'
  check "$good" "the status has no other line$s" '[ "$(wc -l <~/.sbx-repos/status)" -eq 1 ]'
  for r in "$a" "$b"; do
    check "$good" "$r is a clone on the task branch$s" "[ \"\$(git -C $r branch --show-current)\" = $branch ]"
    check "$good" "$r has no change$s" "[ -z \"\$(git -C $r status --porcelain)\" ]"
  done
  check "$good" "the hub file is copied into $a$s" '[ "$(cat '"$a"'/.env)" = "API_KEY=placeholder" ]'
  check "$good" "the setup step ran for $a with its env$s" \
    '[ "$(cat '"$a"'/.git/setup-ran)" = "'"$a"' check '"$branch"'" ]'
  check "$good" "$b has no .env and no setup marker$s" '! test -e '"$b"'/.env && ! test -e '"$b"'/.git/setup-ran'
  check "$good" "the hub root has no change$s" '[ -z "$(git status --porcelain)" ]'
}

if has_github_secret "(global)"; then
  echo "A global github secret is stored in sbx. The check binds no token and must not run with one."
  echo "Remove the global secret, or do not run this check."
  exit 1
fi

mac "the kit is valid" sbx kit validate "$repo"

make_hub
create "$good" "$a,$b"
check "$good" "the sandbox runs on the base image" 'test -f /usr/local/share/sbx-stack/VERSION'
assertions ""

# A commit made before the stop must survive it: the start skips an existing clone.
check "$good" "a commit in $a" "git -C $a -c user.name=check -c user.email=check@example.invalid \
  commit -q --allow-empty -m work && git -C $a rev-parse HEAD >/tmp/head-before"
# The hook replaces the status file with mv at the end of each run, so a new inode proves that it ran at the start.
check "$good" "the inode of the status file is saved" 'stat -c %i ~/.sbx-repos/status >/tmp/inode-before'
sbx stop "$good" >>"$log" 2>&1
sbx exec "$good" true >>"$log" 2>&1
assertions " (after stop and start)"
check "$good" "the commit before the stop is still HEAD" "[ \"\$(git -C $a rev-parse HEAD)\" = \"\$(cat /tmp/head-before)\" ]"
check "$good" "the hook ran at the start: the status file is a new file" \
  '[ "$(stat -c %i ~/.sbx-repos/status)" != "$(cat /tmp/inode-before)" ]'

create "$bad" "$a,ghost"
check "$bad" "the status is failed" '[ "$(head -n1 ~/.sbx-repos/status)" = failed ]'
check "$bad" "the status names the repo and the step" 'grep -q "^ghost: clone: " ~/.sbx-repos/status'
check "$bad" "the repo that exists is cloned anyway" "[ \"\$(git -C $a branch --show-current)\" = $branch ]"
check "$bad" "the failed clone left no folder" '! test -e ghost && ! ls -d .sbx-repos-tmp-* 2>/dev/null'
check "$bad" "sbx exec works" 'true'

if [ -z "${KEEP:-}" ]; then
  remove_all
  mac "the sandbox $good is gone" bash -c "! sbx ls | grep -q '^$good '"
  mac "the sandbox $bad is gone" bash -c "! sbx ls | grep -q '^$bad '"
fi

if [ "$fails" -gt 0 ]; then
  echo "--- the last lines of the log ---"
  tail -30 "$log"
  echo "$fails failed"
  exit 1
fi
echo "all passed"
