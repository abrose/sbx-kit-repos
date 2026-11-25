#!/usr/bin/env bash
# shellcheck disable=SC2016  # the setup scripts expand their variables when they run, not here
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
hook=$root/files/usr/local/bin/sbx-repos

fail() {
  printf '  %s\n' "$*" >&2
  return 1
}

assert_eq() {
  [ "$1" = "$2" ] || fail "expected [$1], got [$2]"
}

assert_status() {
  assert_eq "$1" "$(cat "$HOME/.sbx-repos/status")"
}

assert_missing() {
  [ ! -e "$1" ] || fail "$1 exists"
}

assert_exists() {
  [ -e "$1" ] || fail "$1 is missing"
}

# mk_origin <name>: a bare origin with one commit (README.md) on main.
mk_origin() {
  local seed=$tmp/seed-$1
  git init -q --bare -b main "$origins/$1.git"
  git init -q -b main "$seed"
  printf '%s\n' "$1" >"$seed/README.md"
  git -C "$seed" add README.md
  git -C "$seed" commit -q -m init
  git -C "$seed" push -q "$origins/$1.git" main
}

# add_commit <origin> <branch> <start-ref>: one empty commit on <branch>, started from <start-ref>.
add_commit() {
  local work=$tmp/work-$1
  rm -rf "$work"
  git clone -q "$origins/$1.git" "$work"
  git -C "$work" checkout -q -B "$2" "$3"
  git -C "$work" commit -q --allow-empty -m "commit on $2"
  git -C "$work" push -q origin "HEAD:refs/heads/$2"
}

# run_hook: the hook in the workspace; it must exit 0 whatever happens.
run_hook() {
  (cd "$ws" && "$hook" "$map") || fail "hook exited $?"
}

# setup_script <repo> <line>...: the hub's setup/<repo>.sh.
setup_script() {
  local repo=$1
  shift
  printf '%s\n' "$@" >"$ws/setup/$repo.sh"
}

setup() {
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  export HOME=$tmp/home GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1 OUT=$tmp/out
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  export TASK=t1 TASK_BRANCH=t1 TASK_BASE='' TASK_REPOS=alpha
  origins=$tmp/origins
  ws=$tmp/ws
  mkdir -p "$HOME" "$origins" "$ws/files" "$ws/setup"
  git init -q -b main "$ws"
  printf 'keep\n' >"$ws/files/keep"
  printf 'keep\n' >"$ws/setup/keep"
  git -C "$ws" add files setup
  git -C "$ws" commit -q -m hub
  mk_origin alpha
  map=alpha=file://$origins/alpha.git
}

test_empty_set_ok() {
  TASK_REPOS=
  map=
  run_hook
  assert_status ok
  assert_eq "" "$(find "$ws" -mindepth 1 -maxdepth 1 ! -name .git ! -name files ! -name setup)"
}

test_clone_and_new_branch_from_default() {
  run_hook
  assert_exists "$ws/alpha/.git"
  assert_eq t1 "$(git -C "$ws/alpha" branch --show-current)"
  assert_eq "$(git -C "$ws/alpha" rev-parse origin/HEAD)" "$(git -C "$ws/alpha" rev-parse HEAD)"
  assert_eq "" "$(git -C "$ws/alpha" config "branch.t1.remote" || true)"
  assert_status ok
  grep -q ' alpha clone' "$HOME/.sbx-repos/log" || fail "log lacks the clone step"
}

test_existing_remote_branch_checked_out() {
  add_commit alpha t1 origin/main
  run_hook
  assert_eq t1 "$(git -C "$ws/alpha" branch --show-current)"
  assert_eq "$(git -C "$origins/alpha.git" rev-parse t1)" "$(git -C "$ws/alpha" rev-parse HEAD)"
  assert_eq origin "$(git -C "$ws/alpha" config branch.t1.remote)"
  assert_eq refs/heads/t1 "$(git -C "$ws/alpha" config branch.t1.merge)"
  assert_status ok
}

test_base_branch_and_base_ref() {
  add_commit alpha dev origin/main
  add_commit alpha main origin/main
  git -C "$origins/alpha.git" tag v1 main~1
  TASK_BASE=dev
  run_hook
  assert_eq "$(git -C "$origins/alpha.git" rev-parse dev)" "$(git -C "$ws/alpha" rev-parse HEAD)"
  assert_eq "" "$(git -C "$ws/alpha" config "branch.t1.remote" || true)"
  rm -rf "$ws/alpha"
  TASK_BASE=v1
  run_hook
  assert_eq "$(git -C "$origins/alpha.git" rev-parse "v1^{commit}")" "$(git -C "$ws/alpha" rev-parse HEAD)"
  assert_status ok
  rm -rf "$ws/alpha"
  TASK_BASE=nope
  run_hook
  assert_status "failed
alpha: branch: base nope not found"
  assert_missing "$ws/alpha"
  assert_missing "$ws/.sbx-repos-tmp-alpha"
}

test_task_branch_is_default_branch() {
  TASK_BRANCH=main
  run_hook
  assert_eq main "$(git -C "$ws/alpha" branch --show-current)"
  assert_eq origin "$(git -C "$ws/alpha" config branch.main.remote)"
  assert_status ok
}

test_home_unset_exits_zero() {
  (cd "$ws" && env -u HOME "$hook" "$map" 2>/dev/null) || fail "hook exited $?"
}

test_names_trimmed_and_status_safe() {
  TASK_REPOS='alpha, alpha ,bad: name'
  run_hook
  assert_status "failed
bad??name: name: invalid repo name"
  assert_exists "$ws/alpha/.git"
}

test_existing_clone_untouched() {
  run_hook
  git -C "$ws/alpha" commit -q --allow-empty -m local
  local head before
  head=$(git -C "$ws/alpha" rev-parse HEAD)
  before=$(git -C "$ws/alpha" rev-parse origin/HEAD)
  add_commit alpha main origin/main
  run_hook
  assert_eq "$head" "$(git -C "$ws/alpha" rev-parse HEAD)"
  assert_eq "$before" "$(git -C "$ws/alpha" rev-parse origin/HEAD)"
  assert_status ok
}

test_files_copied_and_excluded() {
  mkdir -p "$ws/files/alpha/conf"
  printf 'A=1\n' >"$ws/files/alpha/.env"
  printf 'k: v\n' >"$ws/files/alpha/conf/x.yml"
  printf 'x\n' >"$ws/files/alpha/a[1].txt"
  run_hook
  assert_exists "$ws/alpha/.env"
  assert_exists "$ws/alpha/conf/x.yml"
  assert_exists "$ws/alpha/a[1].txt"
  grep -qxF '/.env' "$ws/alpha/.git/info/exclude" || fail "no /.env in exclude"
  grep -qxF '/conf/x.yml' "$ws/alpha/.git/info/exclude" || fail "no /conf/x.yml in exclude"
  grep -qxF '/a\[1\].txt' "$ws/alpha/.git/info/exclude" || fail "no escaped /a[1].txt in exclude"
  assert_eq "" "$(git -C "$ws/alpha" status --porcelain)"
  assert_status ok
}

test_files_never_overwrite_tracked() {
  mkdir -p "$ws/files/alpha"
  printf 'hub\n' >"$ws/files/alpha/README.md"
  run_hook
  assert_status "failed
alpha: files: README.md is tracked in alpha"
  assert_eq alpha "$(cat "$ws/alpha/README.md")"
  assert_missing "$ws/alpha/.git/sbx-repos-done"
}

test_files_never_follow_symlinks() {
  local seed=$tmp/seed-alpha
  mkdir -p "$tmp/outside" "$ws/files/alpha/conf"
  ln -s "$tmp/outside" "$seed/conf"
  git -C "$seed" add conf
  git -C "$seed" commit -q -m link
  git -C "$seed" push -q "$origins/alpha.git" main
  printf 'k: v\n' >"$ws/files/alpha/conf/x.yml"
  run_hook
  assert_status "failed
alpha: files: conf is a symlink in alpha"
  assert_missing "$tmp/outside/x.yml"
}

test_setup_env_and_cwd() {
  setup_script alpha 'printf "%s\n" "$PWD" "$SBX_REPO" "$SBX_REPO_DIR" "$TASK" "$TASK_BRANCH" >"$OUT"'
  run_hook
  assert_eq "$ws/alpha
alpha
$ws/alpha
t1
t1" "$(cat "$OUT")"
  assert_status ok
}

test_setup_rerun_until_done() {
  mkdir -p "$ws/files/alpha"
  printf 'one\n' >"$ws/files/alpha/f.txt"
  setup_script alpha 'exit 1'
  run_hook
  assert_status "failed
alpha: setup: exit 1"
  assert_missing "$ws/alpha/.git/sbx-repos-done"
  : >"$ws/alpha/local-mark"
  printf 'two\n' >"$ws/files/alpha/f.txt"
  setup_script alpha 'echo ran >>"$OUT"'
  run_hook
  assert_status ok
  assert_exists "$ws/alpha/local-mark"
  assert_eq two "$(cat "$ws/alpha/f.txt")"
  assert_exists "$ws/alpha/.git/sbx-repos-done"
  assert_eq 1 "$(wc -l <"$OUT" | tr -d ' ')"
  printf 'three\n' >"$ws/files/alpha/f.txt"
  run_hook
  assert_status ok
  assert_eq two "$(cat "$ws/alpha/f.txt")"
  assert_eq 1 "$(wc -l <"$OUT" | tr -d ' ')"
}

test_partial_clone_retried() {
  local good=$map
  map=alpha=file://$tmp/nope.git
  run_hook
  case $(cat "$HOME/.sbx-repos/status") in
    "failed
alpha: clone: "*) ;;
    *) fail "unexpected status: $(cat "$HOME/.sbx-repos/status")" ;;
  esac
  assert_missing "$ws/alpha"
  assert_missing "$ws/.sbx-repos-tmp-alpha"
  map=$good
  run_hook
  assert_exists "$ws/alpha/.git"
  assert_status ok
}

test_unknown_name() {
  TASK_REPOS=alpha,ghost
  run_hook
  assert_status "failed
ghost: name: not in the repo map"
  assert_exists "$ws/alpha/.git"
}

test_name_taken_by_hub() {
  TASK_REPOS=files
  map=files=file://$origins/alpha.git
  run_hook
  assert_status "failed
files: path: files is a path of the hub"
  assert_missing "$ws/files/.git"
}

test_clones_excluded_in_workspace() {
  run_hook
  assert_eq "" "$(git -C "$ws" status --porcelain)"
  rm "$ws/alpha/.git/sbx-repos-done"
  run_hook
  assert_eq "" "$(git -C "$ws" status --porcelain)"
  assert_eq 1 "$(grep -cxF '/alpha/' "$ws/.git/info/exclude")"
  assert_eq 1 "$(grep -cxF '/.sbx-repos-tmp-*/' "$ws/.git/info/exclude")"
}

test_status_running_then_final() {
  setup_script alpha 'cp "$HOME/.sbx-repos/status" "$OUT"'
  run_hook
  assert_eq running "$(cat "$OUT")"
  assert_status ok
}

out=$(mktemp)
passed=0
total=0
for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  total=$((total + 1))
  set +e
  (
    set -e
    setup
    "$t"
  ) >"$out" 2>&1
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    passed=$((passed + 1))
  else
    echo "FAIL $t"
    sed 's/^/  /' "$out"
  fi
done
rm -f "$out"
echo "$passed/$total passed"
[ "$passed" -eq "$total" ]
