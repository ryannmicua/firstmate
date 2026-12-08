#!/usr/bin/env bash
# Behavior tests for bin/fm-fleet-snapshot.sh --local: this home's tasks joined
# to their backlog records, read through the configured backlog adapter, with
# no cross-home collection and no file or cache writes.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SNAPSHOT="$ROOT/bin/fm-fleet-snapshot.sh"
TMP_ROOT=$(fm_test_tmproot fm-fleet-snapshot-local)
TASKS_AXI_BIN=$(command -v tasks-axi || true)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

make_home() {  # <name>
  local home="$TMP_ROOT/$1" fakebin
  mkdir -p "$home/data" "$home/state" "$home/config" "$home/projects"
  fm_test_tasks_toml "$home/.tasks.toml"
  fakebin=$(fm_fakebin "$home")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  printf '%s\n' "$home"
}

run_local() {  # <home>
  PATH="$1/fakebin:$PATH" REAL_TASKS_AXI="$TASKS_AXI_BIN" FM_HOME="$1" "$SNAPSHOT" --local
}

tree_sum() {  # <home>
  (cd "$1" && find . -exec cksum {} + 2>/dev/null; find .) | LC_ALL=C sort
}

test_local_joins_tasks_to_backlog_without_collection() {
  local home out before
  home=$(make_home markdown)
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

- [ ] fix-login - Fix the login form (repo: sample) (kind: ship) (since 2026-07-01)

## Queued

## Done
EOF
  mkdir -p "$home/wt"
  fm_write_meta "$home/state/fix-login.meta" \
    "window=firstmate:fm-fix-login" "worktree=$home/wt" "project=$home/wt" \
    "harness=codex" "kind=ship" "mode=no-mistakes" "yolo=off"
  printf 'needs-decision [key=shape]: choose the form shape\n' > "$home/state/fix-login.status"
  printf -- '- remote - Remote mate (host: sample-host; root: /remote/root; home: /remote/home; scope: fixture; projects: sample; added 2026-09-01)\n' > "$home/data/secondmates.md"
  fm_write_meta "$home/state/remote.meta" 'kind=secondmate' 'mode=secondmate' \
    'harness=codex' 'remote_host=sample-host' 'remote_root=/remote/root' 'home=/remote/home'
  printf '#!/usr/bin/env bash\nexit 99\n' > "$home/fakebin/ssh"
  chmod +x "$home/fakebin/ssh"
  before=$(tree_sum "$home")
  out=$(run_local "$home") || fail "--local failed: $out"
  assert_equals "$before" "$(tree_sum "$home")" "files after a --local read"
  printf '%s' "$out" | jq -e '(keys | sort) == ["backlog", "generated", "tasks"]' >/dev/null \
    || fail "unexpected --local envelope: $out"
  printf '%s' "$out" | jq -e '
    (.tasks[] | select(.id == "fix-login"))
      | .backlog.title == "Fix the login form"
        and (.hints.open_decisions | map(.key)) == ["shape"]' >/dev/null \
    || fail "--local did not join the task to its backlog record and open decision: $out"
  pass "--local joins this home's tasks to their backlog records without collection or writes"
}

test_local_reads_the_configured_adapter() {
  local home out before
  home=$(make_home adapter)
  cat > "$home/adapter.md" <<'EOF'
## In flight

- [ ] adapter-task - Adapter task (repo: sample) (kind: ship) (since 2026-07-01)

## Queued

## Done
EOF
  printf 'backend = "beads"\n[beads]\npath = "graph/.beads"\n' > "$home/.tasks.toml"
  cat > "$home/fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "$1:${2:-}" in --version:*|*:--help) exec "$REAL_TASKS_AXI" "$@" ;; esac
[ -f "$PWD/adapter.md" ] || exit 93
exec "$REAL_TASKS_AXI" "$@" --backend markdown --file "$PWD/adapter.md"
SH
  chmod +x "$home/fakebin/tasks-axi"
  before=$(tree_sum "$home")
  out=$(run_local "$home") || fail "--local adapter read failed: $out"
  assert_equals "$before" "$(tree_sum "$home")" "files after an adapter --local read"
  [ ! -e "$home/data/backlog.md" ] || fail "--local created a Markdown backlog"
  printf '%s' "$out" | jq -e 'any(.backlog.records[]; .id == "adapter-task" and .title == "Adapter task")' >/dev/null \
    || fail "--local did not read the configured adapter: $out"
  pass "--local reads the configured backlog adapter read-only"
}

test_local_joins_tasks_to_backlog_without_collection
test_local_reads_the_configured_adapter
