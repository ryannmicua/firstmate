#!/usr/bin/env bash
# Behavior tests for bin/fm-repo-identity.sh: the per-repository choice of
# whether the no-mistakes service's git and gh act as the bot or as the
# owner's own login, with and without the external gh-bot-identity helper.
#
# The built-in identity is a user-token identity with an invented token, the
# external helper is a fake, and gh, systemctl, and (where noted) git are
# recording fakes, so no case reaches GitHub or a real credential.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

SCRIPT="$ROOT/bin/fm-repo-identity.sh"
TMP_ROOT=$(fm_test_tmproot fm-repo-identity)
BOT_TOKEN=ghp_InventedBotToken0001
HELPER_TOKEN=ghs_InventedHelperToken0001
OWNER_SECRET='owner-login-InventedSecret0001'
REAL_GIT=$(command -v git)

CLEAN_PATH=
IFS=: read -r -a _path_dirs <<<"$PATH"
for _d in "${_path_dirs[@]}"; do
  [ -n "$_d" ] && [ ! -e "$_d/gh-bot-identity" ] && CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$_d"
done
unset _d _path_dirs

# make_world <name> [list-lines...]: a home with a token identity and the
# given built-in config/github-identity-repos lines (no file when none given),
# and a fake gh that answers `auth git-credential get` as the owner.
# Sets HOME_DIR, USER_HOME, FAKEBIN, W.
make_world() {
  local name=$1
  shift
  W="$TMP_ROOT/$name"
  HOME_DIR="$W/home"
  USER_HOME="$W/user-home"
  FAKEBIN=$(fm_fakebin "$W")
  mkdir -p "$HOME_DIR/config" "$HOME_DIR/state" "$USER_HOME"
  (umask 077 && printf '%s\n' "$BOT_TOKEN" > "$HOME_DIR/config/github-identity.token")
  chmod 0600 "$HOME_DIR/config/github-identity.token"
  printf '%s\n' kind=token "token_file=$HOME_DIR/config/github-identity.token" > "$HOME_DIR/config/github-identity"
  [ "$#" -eq 0 ] || printf '%s\n' "$@" > "$HOME_DIR/config/github-identity-repos"
  mkdir -p "$W/bodies"
  printf '%s' '{"permissions":{"push":true}}' > "$W/bodies/writable"
  printf '%s' '{"permissions":{"push":false}}' > "$W/bodies/readonly"
  printf '%s\t%s\t%s\t%s\n' GET '/repos/acme/widget' 200 "$W/bodies/writable" > "$W/routes"
  printf '%s\t%s\t%s\t%s\n' GET '/repos/Acme/Widget' 200 "$W/bodies/writable" >> "$W/routes"
  printf '%s\t%s\t%s\t%s\n' GET '/repos/acme/readonly' 200 "$W/bodies/readonly" >> "$W/routes"
  fm_test_fake_github_api "$FAKEBIN" "$W/api-log" "$W/routes"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
    "[ \"\$*\" = 'auth git-credential get' ] && printf 'username=owner\\npassword=$OWNER_SECRET\\n'" > "$FAKEBIN/gh"
  chmod +x "$FAKEBIN/gh"
}

# fake_helper <dir> <bot-repo>: a gh-bot-identity that selects only
# <bot-repo> and prints HELPER_TOKEN for it.
fake_helper() {
  mkdir -p "$1"
  cat > "$1/gh-bot-identity" <<SH
#!/usr/bin/env bash
case "\$1" in
  uses-bot) [ "\$2" = '$2' ] ;;
  token) [ "\$2" = '$2' ] && echo '$HELPER_TOKEN' ;;
  *) exit 9 ;;
esac
SH
  chmod +x "$1/gh-bot-identity"
}

run() {
  env -u GIT_CONFIG_COUNT -u GH_TOKEN -u GH_REPO -u GH_CONFIG_DIR -u XDG_CONFIG_HOME \
    HOME="$USER_HOME" GIT_CONFIG_GLOBAL="$USER_HOME/.gitconfig" FM_HOME="$HOME_DIR" \
    PATH="$W/no-global-bot-helper:$FAKEBIN:$CLEAN_PATH" FM_GH_API_URL=https://api.test.invalid "$@"
}

ask() {  # <path> -> the credential helper's answer
  printf 'protocol=https\nhost=github.com\npath=%s\n\n' "$1" | run env FM_GH_API_URL=https://api.test.invalid "$SCRIPT" git-credential "$HOME_DIR" get
}

test_which_selects_by_builtin_list() {
  local out
  make_world which '# owner-editable' 'Acme/Widget bot' 'acme/other owner'
  assert_equals bot "$(run "$SCRIPT" which acme/widget 2>/dev/null)" "a listed repository selects the bot"
  assert_equals owner "$(run "$SCRIPT" which acme/other 2>/dev/null)" "an owner line selects the owner"
  assert_equals owner "$(run "$SCRIPT" which acme/unlisted 2>/dev/null)" "an unlisted repository keeps the owner"
  assert_contains "$(run "$SCRIPT" which acme/widget 2>&1)" 'gh-bot-identity is not installed' \
    "which says the built-in list is in use"
  make_world which-absent
  assert_equals owner "$(run "$SCRIPT" which acme/widget 2>/dev/null)" "no list means the owner"
  make_world which-bad 'acme/widget bot' 'acme/other robot'
  out=$(run "$SCRIPT" which acme/widget 2>&1)
  assert_contains "$out" 'identity must be bot or owner' "a malformed list warns"
  assert_contains "$out" "using the owner's login" "a malformed list says what it falls back to"
  assert_equals owner "$(run "$SCRIPT" which acme/widget 2>/dev/null)" "a malformed list never applies part of itself"
  make_world which-unreadable 'acme/widget bot'
  chmod 000 "$HOME_DIR/config/github-identity-repos"
  if [ ! -r "$HOME_DIR/config/github-identity-repos" ]; then
    out=$(run "$SCRIPT" which acme/widget 2>&1)
    assert_contains "$out" 'not a readable file' "an unreadable list warns"
    assert_contains "$out" owner "an unreadable list falls back to the owner"
  fi
  chmod 600 "$HOME_DIR/config/github-identity-repos"
  pass "without the helper, the built-in list selects the bot and warns on a bad list"
}

test_external_helper_decides_when_installed() {
  local out
  make_world helper-on 'acme/widget bot'
  fake_helper "$W/helperbin" acme/other
  out=$(run env PATH="$W/helperbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" which acme/other 2>&1)
  assert_equals bot "$out" "the helper's uses-bot decides, not the built-in list"
  assert_equals owner "$(run env PATH="$W/helperbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" which acme/widget 2>/dev/null)" \
    "the built-in list is ignored while the helper is installed"
  out=$(printf 'protocol=https\nhost=github.com\npath=acme/other.git\n\n' \
    | run env PATH="$W/helperbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" git-credential "$HOME_DIR" get 2>&1)
  assert_contains "$out" "password=$HELPER_TOKEN" "the credential comes from the helper's token"
  printf '%s\n' "$W/helperbin/gh-bot-identity" > "$HOME_DIR/config/gh-bot-identity-path"
  assert_equals bot "$(run "$SCRIPT" which acme/other 2>/dev/null)" "config/gh-bot-identity-path finds a helper off PATH"
  printf '%s\n' "$W/missing/gh-bot-identity" > "$HOME_DIR/config/gh-bot-identity-path"
  out=$(run "$SCRIPT" which acme/widget 2>&1)
  assert_contains "$out" 'names no executable gh-bot-identity' "a broken helper path is reported"
  assert_contains "$out" owner "a broken helper path never selects the bot"
  pass "an installed helper decides and mints, and a broken helper path warns and keeps the owner"
}

test_credential_helper_answers_bot_or_owner() {
  local out
  make_world helper 'acme/widget bot'
  out=$(ask acme/widget.git 2>&1)
  assert_contains "$out" "password=$BOT_TOKEN" "a listed repository gets the built-in token"
  assert_contains "$out" 'username=x-access-token' "the answer names the token user"
  out=$(ask acme/unlisted.git 2>&1)
  assert_contains "$out" "password=$OWNER_SECRET" "a repository not listed gets the owner's login"
  rm -f "$HOME_DIR/config/github-identity.token"
  out=$(ask acme/widget.git 2>&1)
  assert_contains "$out" "password=$OWNER_SECRET" "an unusable identity answers as the owner"
  assert_not_contains "$out" "$BOT_TOKEN" "an unusable identity does not return a token"
  pass "the credential helper answers as the bot when it can and visibly as the owner otherwise"
}

test_repo_credential_checks_write_access() {
  local out status
  make_world repo-access
  out=$(run env FM_GH_API_URL=https://api.test.invalid "$ROOT/bin/fm-gh-identity.sh" repo-credential acme/readonly 2>&1)
  status=$?
  expect_code 3 "$status" "a read-only repository must refuse service credentials: $out"
  assert_not_contains "$out" "$BOT_TOKEN" "a read-only repository received the token"
  out=$(run env FM_GH_API_URL=https://api.test.invalid "$ROOT/bin/fm-gh-identity.sh" repo-credential acme/widget 2>&1)
  assert_contains "$out" "password=$BOT_TOKEN" "a writable repository should receive the token"
  pass "service credentials require write permission and preserve writable use"
}

# fake_git <dir>: a git that writes each call's arguments one per line to
# $GITLOG.<n>, answers origin's URLs from FAKE_ORIGIN and FAKE_PUSH_ORIGIN, and refuses the first
# push with FAIL_PUSH when set.
fake_git() {
  mkdir -p "$1"
  cat > "$1/git" <<'SH'
#!/usr/bin/env bash
case " $* " in
  *" ls-remote --get-url "*) printf '%s\n' "${FAKE_EFFECTIVE_URL:-${*: -1}}"; exit 0 ;;
  *" config --get remote.origin.url "*) echo "${FAKE_ORIGIN:-}"; exit 0 ;;
  *" config --get branch.main.pushRemote "*|*" config --get remote.pushDefault "*|*" config --get branch.main.remote "*) exit 1 ;;
  *" remote get-url --push --all "*) printf '%s\n' "${FAKE_PUSH_URLS:-${FAKE_PUSH_ORIGIN:-${FAKE_ORIGIN:-}}}"; exit 0 ;;
  *" remote get-url --all "*) printf '%s\n' "${FAKE_FETCH_URLS:-${FAKE_ORIGIN:-}}"; exit 0 ;;
  *" remote ") echo origin; exit 0 ;;
  *" symbolic-ref --quiet --short HEAD "*) echo main; exit 0 ;;
esac
n=1
while [ -e "$GITLOG.$n" ]; do n=$((n + 1)); done
printf '%s\n' "$@" > "$GITLOG.$n"
case " $* " in
  *" push "*)
    if [ -n "${FAIL_PUSH:-}" ] && [ ! -e "$GITLOG.failed" ]; then
      : > "$GITLOG.failed"
      echo "remote: $FAIL_PUSH" >&2
      exit 1
    fi
    ;;
esac
echo out
SH
  chmod +x "$1/git"
}

shim_git() {
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" git "$HOME_DIR" "$@" 2>&1
}

test_git_shim_targets_only_bot_repositories() {
  local out status
  make_world shim 'acme/widget bot' 'acme/source bot'
  fake_git "$W/realbin"
  export GITLOG="$W/git.log"
  out=$(shim_git -C /tmp status)
  assert_equals out "$out" "the shim passes output through"
  assert_equals "$(printf '%s\n' -C /tmp status)" "$(cat "$GITLOG.1")" "a local command runs unchanged"
  rm -f "$GITLOG".*
  shim_git fetch --no-tags git@github.com:acme/unlisted.git main >/dev/null
  assert_no_grep 'credential.' "$GITLOG.1" "a fetch of an unlisted repository runs unchanged"
  rm -f "$GITLOG".*
  shim_git fetch --no-tags git@github.com:acme/widget.git main >/dev/null
  assert_grep 'url.https://github.com/acme/widget.git.insteadOf=git@github.com:acme/widget.git' "$GITLOG.1" \
    "a fetch of a bot repository goes over https"
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" "a fetch of a bot repository uses the helper"
  rm -f "$GITLOG".*
  # shellcheck disable=SC2016 # GitHub's message quotes with backticks.
  out=$(run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" \
    FAIL_PUSH='refusing to allow a GitHub App to create or update workflow `.github/workflows/ci.yml` without `workflows` permission' \
    "$SCRIPT" git "$HOME_DIR" push git@github.com:acme/widget.git HEAD:refs/heads/x 2>&1)
  status=$?
  expect_code 0 "$status" "a workflow refusal is retried"
  assert_contains "$out" "workflow files in acme/widget; pushing again as the owner's login" "the retry names its repository and account"
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" "the first push uses the bot"
  assert_no_grep 'credential.' "$GITLOG.2" "the retry drops the bot helper, so it runs as the owner"
  assert_grep 'insteadOf' "$GITLOG.2" "the retry keeps the remote rewrite"
  rm -f "$GITLOG".*
  out=$(run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/widget.git \
    FAIL_PUSH='rejected: non-fast-forward' "$SCRIPT" git "$HOME_DIR" push origin HEAD 2>&1)
  status=$?
  expect_code 1 "$status" "any other push failure is returned"
  [ ! -e "$GITLOG.2" ] || fail "any other push failure was retried"
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" "a remote name resolves to its URL"
  assert_contains "$out" non-fast-forward "the failure output reaches the caller"
  rm -f "$GITLOG".*
  out=$(run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/source.git \
    FAKE_PUSH_ORIGIN=git@github.com:acme/widget.git "$SCRIPT" git "$HOME_DIR" push origin HEAD 2>&1)
  assert_contains "$out" out "push output reaches the caller"
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
    "push identity follows pushurl rather than the fetch URL"
  rm -f "$GITLOG".*
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/widget.git \
    "$SCRIPT" git "$HOME_DIR" push origin feature/topic >/dev/null
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
    "a slash in a ref does not replace the named push remote"
  rm -f "$GITLOG".*
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/widget.git \
    "$SCRIPT" git "$HOME_DIR" push HEAD:refs/heads/topic >/dev/null
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
    "a refspec without a remote uses the default push remote"
  rm -f "$GITLOG".*
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/widget.git \
    "$SCRIPT" git "$HOME_DIR" push '*:refs/heads/topic' >/dev/null
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
    "a wildcard refspec uses the default push remote"
  rm -f "$GITLOG".*
  out=$(run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/widget.git \
    FAKE_PUSH_URLS=$'git@github.com:acme/widget.git\ngit@github.com:acme/other.git' \
    "$SCRIPT" git "$HOME_DIR" push origin HEAD 2>&1)
  assert_no_grep 'credential.' "$GITLOG.1" "multiple destination repositories use the owner without bot credentials"
  assert_contains "$out" "push destinations" "the differing push destinations are reported"
  rm -f "$GITLOG".*
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/source.git \
    "$SCRIPT" git "$HOME_DIR" fetch origin >/dev/null
  assert_grep 'credential.https://github.com/acme/source.git.helper=' "$GITLOG.1" \
    "fetch identity continues to follow the fetch URL"
  rm -f "$GITLOG".*
  out=$(run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" \
    FAKE_FETCH_URLS=$'git@github.com:acme/widget.git\ngit@github.com:acme/source.git' \
    "$SCRIPT" git "$HOME_DIR" fetch origin 2>&1)
  assert_no_grep 'credential.' "$GITLOG.1" "different fetch URLs keep owner credentials"
  assert_contains "$out" 'fetch destinations' "the mismatched fetch destinations are reported"
  rm -f "$GITLOG".*
  run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" \
    FAKE_EFFECTIVE_URL=git@github.com:acme/widget.git \
    "$SCRIPT" git "$HOME_DIR" fetch git@github.com:acme/source.git >/dev/null
  assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
    "a direct URL uses Git's rewritten destination for identity"
  rm -f "$GITLOG".*
  for spec in \
    'push --repo git@github.com:acme/widget.git HEAD' \
    'fetch --repo=acme/widget origin' \
    'fetch --repo=git@github.com:acme/widget.git origin' \
    'pull --repo git@github.com:acme/widget.git' \
    'ls-remote --repo=git@github.com:acme/widget.git'; do
    # shellcheck disable=SC2086
    run env PATH="$W/realbin:$FAKEBIN:$CLEAN_PATH" FAKE_ORIGIN=git@github.com:acme/source.git \
      "$SCRIPT" git "$HOME_DIR" $spec >/dev/null
    assert_grep 'credential.https://github.com/acme/widget.git.helper=' "$GITLOG.1" \
      "--repo selects the target identity for $spec"
    rm -f "$GITLOG".*
  done
  pass "the git shim acts only on bot repositories and retries only a workflow refusal as the owner"
}

test_real_git_honors_the_shim_scope() {
  local owner_helper line
  local -a cfg
  make_world scope 'acme/widget bot'
  fake_git "$W/realbin"
  export GITLOG="$W/git.log"
  owner_helper="!f() { cat >/dev/null; echo username=owner; echo password=$OWNER_SECRET; }; f"
  run git config --global --add credential.https://github.com.helper ''
  run git config --global --add credential.https://github.com.helper "$owner_helper"
  shim_git fetch git@github.com:acme/widget.git >/dev/null
  # Replay through real git the -c settings the shim chose, up to `fetch`.
  cfg=()
  while IFS= read -r line; do
    [ "$line" != fetch ] || break
    cfg+=("$line")
  done < "$GITLOG.1"
  [ "${#cfg[@]}" -gt 0 ] || fail "the shim chose no settings to replay"
  fill() { printf 'protocol=https\nhost=github.com\npath=%s\n\n' "$1" | run "$REAL_GIT" "${cfg[@]}" credential fill 2>&1; }
  assert_contains "$(fill acme/widget.git)" "password=$BOT_TOKEN" "real git asks the bot helper for the repository"
  assert_contains "$(fill acme/widget)" "password=$BOT_TOKEN" "real git asks the bot helper without .git"
  assert_contains "$(fill acme/widget-docs.git)" "password=$OWNER_SECRET" "a name sharing a prefix keeps the owner"
  assert_contains "$(fill acme/unlisted.git)" "password=$OWNER_SECRET" "another repository keeps the owner"
  assert_equals "$(printf '\n%s' "$owner_helper")" "$(run git config --global --get-all credential.https://github.com.helper)" \
    "the shim never writes the global git config"
  pass "real git sends only the bot repository's credential request to the bot"
}

test_gh_shim_selects_token_by_repository() {
  local shim origin
  make_world gh 'acme/widget bot'
  printf '%s\n' kind=token "token_file=$HOME_DIR/config/github-identity.token" > "$HOME_DIR/config/github-identity"
  export FM_GH_API_URL=https://api.test.invalid
  assert_equals "$BOT_TOKEN" "$(run "$ROOT/bin/fm-gh-identity.sh" repo-credential acme/widget | sed -n 's/^password=//p')" \
    "the configured identity serves its token to a writable repository"
  shim="$HOME_DIR/state/repo-identity/bin"
  mkdir -p "$shim" "$W/realbin"
  # shellcheck disable=SC2016 # The fake gh expands its own environment.
  printf '%s\n' '#!/usr/bin/env bash' 'printf "token=%s args=%s\n" "${GH_TOKEN:-}" "$*"' > "$W/realbin/gh"
  chmod +x "$W/realbin/gh"
  gh_run() { run env FM_GH_API_URL=https://api.test.invalid PATH="$shim:$W/realbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" gh "$HOME_DIR" "$@" 2>&1; }
  assert_contains "$(gh_run pr view 35 --repo acme/widget --json state)" "token=$BOT_TOKEN" "--repo of a listed repository uses the bot"
  assert_contains "$(gh_run pr create -R Acme/Widget --title t)" "token=$BOT_TOKEN" "-R matches case-insensitively"
  assert_contains "$(gh_run api --hostname github.com repos/acme/widget/actions/runs -f per_page=100)" "token=$BOT_TOKEN" \
    "an api path of a listed repository uses the bot"
  assert_contains "$(gh_run api --hostname ghe.example repos/acme/widget)" 'token= ' \
    "an enterprise API hostname keeps owner credentials"
  assert_contains "$(run env GH_HOST=ghe.example PATH="$shim:$W/realbin:$FAKEBIN:$CLEAN_PATH" "$SCRIPT" gh "$HOME_DIR" api repos/acme/widget 2>&1)" 'token= ' \
    "GH_HOST keeps non-GitHub API credentials with the owner"
  assert_contains "$(gh_run pr view repos/acme/widget)" 'token= ' "a positional repo-looking argument does not select the bot"
  assert_contains "$(gh_run pr view 1 --repo acme/unlisted)" "token= " "an unlisted repository keeps the owner's login"
  assert_contains "$(gh_run pr view https://github.com/acme/widget/pull/1)" "token=$BOT_TOKEN" \
    "a GitHub.com PR URL selects its repository"
  assert_contains "$(gh_run pr view https://GITHUB.COM/acme/widget/pull/1)" "token=$BOT_TOKEN" \
    "GitHub.com URL host matching ignores case"
  assert_contains "$(gh_run pr view https://ghe.example/acme/widget/pull/1)" 'token= ' \
    "an enterprise PR URL keeps owner credentials"
  assert_contains "$(gh_run pr create --repo acme/owner --body https://github.com/acme/widget/pull/1)" 'token= ' \
    "a URL in the body cannot override the explicit repository"
  assert_contains "$(gh_run api repos/acme/unlisted/pulls)" "token= " "an unlisted api path keeps the owner's login"
  origin="$W/clone"
  "$REAL_GIT" init -q "$origin"
  "$REAL_GIT" -C "$origin" remote add origin git@github.com:acme/widget.git
  assert_contains "$(cd "$origin" && gh_run pr list)" "token=$BOT_TOKEN" "the working directory's origin selects the bot"
  fake_helper "$W/helperbin" acme/widget
  assert_contains "$(run env PATH="$shim:$W/helperbin:$W/realbin:$CLEAN_PATH" "$SCRIPT" gh "$HOME_DIR" pr view 1 --repo acme/widget 2>&1)" \
    "token=$HELPER_TOKEN" "an installed helper supplies the token"
  printf 'acme/widget robot\n' > "$HOME_DIR/config/github-identity-repos"
  assert_contains "$(gh_run pr view 1 --repo acme/widget)" "token= " "a malformed list keeps the owner's login"
  assert_contains "$(gh_run pr view 1 --repo acme/widget)" "using the owner's login" "a malformed list warns"
  pass "the gh shim uses the bot token only for repositories that use the bot"
}

test_install_service_writes_dropin_without_restart() {
  local dropin shim out
  make_world service 'acme/widget bot'
  cat > "$FAKEBIN/systemctl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$W/systemctl.log"
case "\$*" in
  *list-unit-files*) echo 'no-mistakes-daemon-abc.service enabled enabled' ;;
  *show*) echo 'PATH="/opt/tool bin:/usr/local/bin:/usr/bin" OTHER=value' ;;
esac
SH
  chmod +x "$FAKEBIN/systemctl"
  out=$(run "$SCRIPT" install-service 2>&1) || fail "install-service failed: $out"
  dropin="$USER_HOME/.config/systemd/user/no-mistakes-daemon-abc.service.d/fm-repo-identity.conf"
  shim="$(cd "$HOME_DIR" && pwd -P)/state/repo-identity/bin"
  python3 - "$dropin" "$shim" <<'PY' || fail "the systemd Environment directive changes the effective unit environment"
import shlex
import sys

dropin, shim = sys.argv[1:]
directives = {}
for line in open(dropin):
    key, separator, value = line.rstrip("\n").partition("=")
    if separator and key in {"Environment", "UnsetEnvironment"}:
        directives.setdefault(key, []).append(value)
environment = {}
for value in directives.get("Environment", []):
    for assignment in shlex.split(value):
        name, separator, item = assignment.partition("=")
        assert separator
        environment[name] = item
assert environment == {"PATH": f"{shim}:/opt/tool bin:/usr/local/bin:/usr/bin"}
assert "PATH" not in directives.get("UnsetEnvironment", [])
effective = {"PATH": "/opt/tool bin:/usr/local/bin:/usr/bin", "OTHER": "value"}
effective.update(environment)
assert effective == {"PATH": f"{shim}:/opt/tool bin:/usr/local/bin:/usr/bin", "OTHER": "value"}
PY
  [ -x "$shim/git" ] && [ -x "$shim/gh" ] || fail "install-service did not write both shims"
  assert_grep 'daemon-reload' "$W/systemctl.log" "install-service reloads systemd"
  grep -q 'restart' "$W/systemctl.log" && fail "install-service restarted the daemon"
  assert_contains "$out" 'was not restarted' "install-service says the daemon still needs a restart"
  assert_contains "$out" 'gh-bot-identity is not installed' "install-service says which list is in use"
  run git config --global --get-all credential.https://github.com.helper >/dev/null \
    && fail "install-service changed the global git config"
  run "$SCRIPT" uninstall-service >/dev/null || fail "uninstall-service failed"
  [ ! -e "$dropin" ] && [ ! -e "$shim/git" ] || fail "uninstall-service left the drop-in or shims"
  pass "install-service writes the drop-in and shims without restarting the daemon"
}

test_which_selects_by_builtin_list
test_external_helper_decides_when_installed
test_credential_helper_answers_bot_or_owner
test_repo_credential_checks_write_access
test_git_shim_targets_only_bot_repositories
test_real_git_honors_the_shim_scope
test_gh_shim_selects_token_by_repository
test_install_service_writes_dropin_without_restart
