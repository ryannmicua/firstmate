#!/usr/bin/env bash
# fm-repo-identity.sh - choose, per GitHub repository, whether git and the
# no-mistakes service act as the home's configured identity or as the owner.
#
# Usage:
#   fm-repo-identity.sh which <owner/repo>
#       Print `bot` or `owner`: the identity the no-mistakes service uses for
#       <owner/repo>. Asks the external gh-bot-identity helper when one is
#       installed, otherwise reads config/github-identity-repos.
#   fm-repo-identity.sh install-service [<unit>]
#       Write the git and gh shims under state/repo-identity/bin and put them
#       first on PATH for the systemd user unit of the no-mistakes daemon
#       through a drop-in. <unit> defaults to the one installed
#       no-mistakes-daemon-*.service. Reloads systemd but never restarts the
#       daemon: the change takes effect at its next restart.
#   fm-repo-identity.sh uninstall-service [<unit>]
#       Remove the drop-in and the shims, and reload systemd.
#   fm-repo-identity.sh git <home> [git-args...]
#       The service's git shim. When a push, fetch, pull, or ls-remote names a
#       repository that uses the bot, it sends that repository's ssh URL over
#       https and makes this script's git-credential the only credential
#       helper for that repository's URL; every other command runs unchanged.
#       A push GitHub refuses for touching workflow files runs once more
#       without the helper, so it goes as the owner.
#   fm-repo-identity.sh git-credential <home> <get|store|erase>
#       The helper the git shim sets: answers with the bot's token, or, when
#       no token can be had, warns and answers with the owner's login through
#       `gh auth git-credential`.
#   fm-repo-identity.sh gh <home> [gh-args...]
#       The service's gh shim. Runs gh with GH_TOKEN set to the bot's token
#       when the repository it acts on uses the bot.
#   fm-repo-identity.sh --help
#
# The list format, install steps, and limits are owned by docs/configuration.md
# "Per-repository identity for no-mistakes".
#
# Exit codes: 0 success, 1 failure, 2 usage.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$SCRIPT_DIR/fm-repo-identity.sh"
IDENTITY="$SCRIPT_DIR/fm-gh-identity.sh"

# shellcheck source=bin/fm-gh-api-lib.sh
. "$SCRIPT_DIR/fm-gh-api-lib.sh"

usage() {
  sed -n '2,/^set -u$/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'
}

warn() {
  printf 'fm-repo-identity: %s\n' "$*" >&2
}

die() {
  warn "$*"
  exit 1
}

quote_sq() {
  printf "'"
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
  printf "'"
}

lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

resolve_home() {
  CDPATH='' cd -- "$1" 2>/dev/null && pwd -P
}

# load_list <home>: read the built-in list <home>/config/github-identity-repos
# into BOT_SLUGS (lowercase). An absent file lists nothing. An unreadable or
# malformed file lists nothing and sets LIST_ERROR, so every repository falls
# back to the owner with a warning rather than a partly applied list.
BOT_SLUGS=()
LIST_ERROR=
load_list() {
  local file="$1/config/github-identity-repos" line slug value extra n=0
  local -a slugs
  BOT_SLUGS=()
  LIST_ERROR=
  [ -e "$file" ] || return 0
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    LIST_ERROR="$file is not a readable file"
    return 0
  fi
  slugs=()
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%%#*}
    line=${line//$'\r'/}
    read -r slug value extra <<<"$line"
    [ -n "${slug:-}" ] || continue
    if [ -n "${extra:-}" ] || ! fm_gh_slug_ok "$slug"; then
      LIST_ERROR="$file line $n: expected '<owner/repo> bot' or '<owner/repo> owner'"
      return 0
    fi
    case "${value:-}" in
      bot) slugs+=("$(lower "$slug")") ;;
      owner) ;;
      *) LIST_ERROR="$file line $n: identity must be bot or owner"; return 0 ;;
    esac
  done < "$file"
  BOT_SLUGS=(${slugs[@]+"${slugs[@]}"})
}

# uses_bot <home> <slug>: 0 when <slug> uses the bot. The external helper
# decides when installed; otherwise the built-in list does. Any doubt warns
# and answers owner, today's behaviour.
uses_bot() {
  local home=$1 slug=$2 helper rc=0 want s
  helper=$(fm_gh_bot_helper "$home/config") || rc=$?
  if [ "$rc" -eq 0 ]; then
    rc=0
    "$helper" uses-bot "$slug" >/dev/null || rc=$?
    case "$rc" in
      0) return 0 ;;
      1) return 1 ;;
      *) warn "$helper uses-bot $slug failed (exit $rc); using the owner's login"; return 1 ;;
    esac
  fi
  [ "$rc" -eq 1 ] || { warn "using the owner's login for $slug"; return 1; }
  load_list "$home"
  [ -z "$LIST_ERROR" ] || { warn "$LIST_ERROR; using the owner's login for every repository"; return 1; }
  want=$(lower "$slug")
  for s in ${BOT_SLUGS[@]+"${BOT_SLUGS[@]}"}; do
    [ "$s" = "$want" ] && return 0
  done
  return 1
}

# bot_token <home> <slug>: print the bot's token for <slug>, from the external
# helper when installed, otherwise from fm-gh-identity.sh; or warn and return
# 1 so the caller falls back to the owner.
bot_token() {
  local home=$1 slug=$2 helper rc=0 token credential
  helper=$(fm_gh_bot_helper "$home/config") || rc=$?
  case "$rc" in
    0) token=$("$helper" token "$slug") || token= ;;
    1)
      credential=$(FM_HOME="$home" "$IDENTITY" repo-credential "$slug" 2>/dev/null) || return 1
      token=$(printf '%s\n' "$credential" | sed -n 's/^password=//p')
      ;;
    *) token= ;;
  esac
  if ! fm_gh_credential_ok "$token"; then
    warn "cannot get the bot's token for $slug; using the owner's login"
    return 1
  fi
  printf '%s' "$token"
}

action_which() {
  local slug=$1 home rc=0
  fm_gh_slug_ok "$slug" || die "expected owner/repo, got: $slug"
  home=$(resolve_home "${FM_HOME:-$SCRIPT_DIR/..}") || die "cannot resolve FM_HOME"
  fm_gh_bot_helper "$home/config" >/dev/null || rc=$?
  [ "$rc" -ne 1 ] || warn "notice: gh-bot-identity is not installed; using the built-in list $home/config/github-identity-repos"
  if uses_bot "$home" "$slug"; then echo bot; else echo owner; fi
}

action_git_credential() {
  local home=$1 op=${2:-} input line protocol='' host='' path='' slug gh token
  [ "$op" = get ] || { cat >/dev/null; exit 0; }
  input=$(cat)
  while IFS= read -r line && [ -n "$line" ]; do
    case "$line" in
      protocol=*) protocol=${line#protocol=} ;;
      host=*) host=${line#host=} ;;
      path=*) path=${line#path=} ;;
    esac
  done <<<"$input"
  [ "$protocol" = https ] && [ "$host" = github.com ] || exit 0
  slug=${path%/}
  slug=${slug%.git}
  if [ -n "$slug" ] && uses_bot "$home" "$slug" && token=$(bot_token "$home" "$slug"); then
    printf 'username=x-access-token\npassword=%s\n' "$token"
    exit 0
  fi
  # The shim cleared the owner's helpers for this URL, so answer as the owner.
  gh=$(real_bin gh "$(shim_dir "$home")") || die "gh is not installed on PATH, so the owner's login cannot answer"
  printf '%s\n\n' "$input" | exec "$gh" auth git-credential get
}

# real_bin <name> <skip-dir>: the first <name> on PATH outside <skip-dir>.
real_bin() {
  local name=$1 skip=$2 entry
  local IFS=:
  for entry in $PATH; do
    [ -n "$entry" ] || continue
    [ "$entry" = "$skip" ] && continue
    if [ -x "$entry/$name" ] && [ ! -d "$entry/$name" ]; then
      printf '%s' "$entry/$name"
      return 0
    fi
  done
  return 1
}

shim_dir() {
  printf '%s' "$1/state/repo-identity/bin"
}

# git_subcommand <args...>: print git's subcommand after its global options.
git_subcommand() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -C|-c|--git-dir|--work-tree|--namespace|--config-env|--exec-path) shift 2 ;;
      -*) shift ;;
      *) printf '%s' "$1"; return 0 ;;
    esac
  done
}

# git_remote_urls <git> <subcommand> <args...>: print target URLs for a git
# transport command, resolving a remote name or Git's default remote.
git_remote_urls() {
  local git=$1 sub=$2 seen=0 target= explicit_target= remote= branch
  local -a global
  shift 2
  global=()
  while [ "$#" -gt 0 ]; do
    if [ "$seen" -eq 0 ]; then
      case "$1" in
        -C|-c|--git-dir|--work-tree|--namespace|--config-env|--exec-path) global+=("$1" "${2:-}"); shift 2; continue ;;
        -*) global+=("$1"); shift; continue ;;
        *) seen=1; shift; continue ;;
      esac
    fi
    case "$1" in
      --repo) explicit_target=${2:-}; shift 2; continue ;;
      --repo=*) explicit_target=${1#--repo=}; shift; continue ;;
      -o|--push-option|--receive-pack|--upload-pack|--exec|--depth|--server-option|--refmap|--recurse-submodules-default) shift 2; continue ;;
      --) shift; [ -n "$target" ] || target=${1:-}; break ;;
      -*) shift; continue ;;
      *) [ -n "$target" ] || target=$1; shift ;;
    esac
  done
  [ -n "$explicit_target" ] && target=$explicit_target
  if [ -n "$explicit_target" ] && fm_gh_slug_ok "$explicit_target"; then
    printf 'https://github.com/%s\n' "$explicit_target"
    return 0
  fi
  case "$target" in
    *://*|*@*:* ) "$git" ${global[@]+"${global[@]}"} ls-remote --get-url "$target" 2>/dev/null; return ;;
  esac
  if [ -n "$target" ] && "$git" ${global[@]+"${global[@]}"} remote 2>/dev/null | grep -Fxq -- "$target"; then
    remote=$target
  else
    branch=$($git ${global[@]+"${global[@]}"} symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=
    if [ "$sub" = push ]; then
      remote=$($git ${global[@]+"${global[@]}"} config --get "branch.$branch.pushRemote" 2>/dev/null) || remote=
      [ -n "$remote" ] || remote=$($git ${global[@]+"${global[@]}"} config --get remote.pushDefault 2>/dev/null) || remote=
    fi
    [ -n "$remote" ] || remote=$($git ${global[@]+"${global[@]}"} config --get "branch.$branch.remote" 2>/dev/null) || remote=
    [ -n "$remote" ] || remote=origin
  fi
  if [ "$sub" = push ]; then
    "$git" ${global[@]+"${global[@]}"} remote get-url --push --all "$remote" 2>/dev/null
  else
    "$git" ${global[@]+"${global[@]}"} remote get-url --all "$remote" 2>/dev/null
  fi
}

action_git() {
  local home=$1 git sub urls url slug u tmp rc helper candidate
  local -a rewrite creds
  shift
  git=$(real_bin git "$(shim_dir "$home")") || die "git is not installed on PATH"
  sub=$(git_subcommand "$@")
  case "$sub" in
    push|fetch|pull|ls-remote) ;;
    *) exec "$git" "$@" ;;
  esac
  urls=$(git_remote_urls "$git" "$sub" "$@") || urls=
  slug=
  while IFS= read -r url; do
    [ -n "$url" ] || continue
    candidate=$(fm_gh_slug_from_url "$url" 2>/dev/null) || candidate=
    if [ -z "$candidate" ] || { [ -n "$slug" ] && [ "$candidate" != "$slug" ]; }; then
      warn "$sub destinations for ${url:-remote} differ or are not GitHub URLs; using the owner's login"
      slug=
      break
    fi
    slug=$candidate
  done <<<"$urls"
  if [ -z "$slug" ] || ! uses_bot "$home" "$slug"; then
    exec "$git" "$@"
  fi
  helper="!$(quote_sq "$SELF") git-credential $(quote_sq "$home")"
  rewrite=(-c "url.https://github.com/$slug.git.insteadOf=git@github.com:$slug.git"
    -c "url.https://github.com/$slug.git.insteadOf=ssh://git@github.com/$slug.git"
    -c "url.https://github.com/$slug.insteadOf=git@github.com:$slug"
    -c "url.https://github.com/$slug.insteadOf=ssh://git@github.com/$slug")
  creds=()
  for u in "https://github.com/$slug" "https://github.com/$slug.git"; do
    # The empty helper clears the owner's helpers for this URL only.
    creds+=(-c "credential.$u.helper=" -c "credential.$u.helper=$helper" -c "credential.$u.useHttpPath=true")
  done
  [ "$sub" = push ] || exec "$git" "${rewrite[@]}" "${creds[@]}" "$@"
  tmp=$(mktemp) || exit 1
  { "$git" "${rewrite[@]}" "${creds[@]}" "$@" 2>&1 1>&3 | tee "$tmp" >&2; rc=${PIPESTATUS[0]}; } 3>&1
  if [ "$rc" -ne 0 ] && grep -q 'refusing to allow .* to create or update workflow' "$tmp"; then
    rm -f -- "$tmp"
    warn "the bot may not change workflow files in $slug; pushing again as the owner's login"
    exec "$git" "${rewrite[@]}" "$@"
  fi
  rm -f -- "$tmp"
  exit "$rc"
}

# gh_target_url <args...>: print the URL used as a positional repository target.
gh_target_url() {
  local command=${1:-} action=${2:-} arg option
  shift 2 2>/dev/null || true
  case "$command:$action" in
    pr:view|pr:checkout|pr:merge|pr:close|pr:reopen|pr:edit|pr:comment|pr:diff|pr:checks|pr:ready|pr:review|issue:view|issue:checkout|issue:close|issue:reopen|issue:edit|issue:comment|issue:develop|repo:view|repo:clone) ;;
    *) return 1 ;;
  esac
  while [ "$#" -gt 0 ]; do
    arg=$1
    case "$arg" in
      --repo|-R|--body|--title|--head|--base|--assignee|--label|--milestone|--project|--json|--jq|--template|--limit|--state|--author)
        shift 2; continue ;;
      --*) shift; continue ;;
      -*) shift; continue ;;
      http://*|https://*) printf '%s' "$arg"; return 0 ;;
      *) shift ;;
    esac
  done
  return 1
}

# gh_slug <args...>: print the owner/repo a gh invocation acts on.
gh_url_host() {
  local value=${1#*://} authority
  authority=${value%%[/?#]*}
  [ -n "$authority" ] && [[ "$authority" != *@* ]] && [[ "$authority" != *:* ]] || return 1
  lower "$authority"
}

gh_slug() {
  local arg repo='' url api=0 target_url url_path url_candidate url_host
  local -a args
  args=("$@")
  [ "${1:-}" = api ] && { api=1; shift; }
  while [ "$#" -gt 0 ]; do
    arg=$1
    case "$arg" in
      --repo|-R) repo=${2:-}; shift ;;
      --repo=*) repo=${arg#--repo=} ;;
      -R?*) repo=${arg#-R} ;;
      repos/*/*|/repos/*/*)
        [ "$api" -eq 1 ] || { shift; continue; }
        if [ -z "$repo" ]; then
          repo=${arg#/}
          repo=${repo#repos/}
          repo=${repo%%\?*}
          repo=$(printf '%s' "$repo" | cut -d/ -f1-2)
        fi
        ;;
    esac
    shift
  done
  [ -n "$repo" ] || repo=${GH_REPO:-}
  if [ -n "$repo" ]; then
    case "$repo" in
      https://*|ssh://*|git@*) fm_gh_slug_from_url "$repo"; return ;;
      github.com/*) repo=${repo#github.com/} ;;
    esac
    fm_gh_slug_ok "$repo" && printf '%s' "$repo"
    return
  fi
  target_url=$(gh_target_url "${args[@]}") || target_url=
  if [ -n "$target_url" ]; then
    url_host=$(gh_url_host "$target_url") || return 1
    [ "$url_host" = github.com ] || return 1
    url_path=${target_url#*://}
    url_path=${url_path#*/}
    url_path=${url_path%%\?*}
    url_path=${url_path%%\#*}
    url_candidate=$(printf '%s' "$url_path" | cut -d/ -f1-2)
    fm_gh_slug_ok "$url_candidate" || return 1
    printf '%s' "$url_candidate"
    return 0
  fi
  url=$(git config --get remote.origin.url 2>/dev/null) || return 1
  fm_gh_slug_from_url "$url"
}

gh_uses_github() {
  local host target_url arg
  local -a args
  args=("$@")
  host=$(lower "${GH_HOST:-github.com}")
  [ "$host" = github.com ] || return 1
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --hostname) host=${2:-}; shift ;;
      --hostname=*) host=${1#--hostname=} ;;
    esac
    shift
  done
  [ "$(lower "$host")" = github.com ] || return 1
  target_url=$(gh_target_url "${args[@]}") || return 0
  arg=$(gh_url_host "$target_url") || return 1
  [ "$arg" = github.com ]
}

action_gh() {
  local home=$1 gh slug token
  local -a original_args
  shift
  original_args=("$@")
  gh=$(real_bin gh "$(shim_dir "$home")") || die "gh is not installed on PATH"
  slug=$(gh_slug "${original_args[@]}") || slug=
  if gh_uses_github "${original_args[@]}" && [ -n "$slug" ] && uses_bot "$home" "$slug" && token=$(bot_token "$home" "$slug"); then
    GH_TOKEN=$token exec "$gh" "$@"
  fi
  exec "$gh" "$@"
}

# service_unit [<unit>]: print the no-mistakes daemon unit to change.
service_unit() {
  local units
  if [ -n "${1:-}" ]; then printf '%s' "$1"; return 0; fi
  units=$(systemctl --user list-unit-files --no-legend 'no-mistakes-daemon*.service' 2>/dev/null | awk '{print $1}')
  [ -n "$units" ] && [ "$(printf '%s\n' "$units" | wc -l)" -eq 1 ] \
    || die "expected exactly one no-mistakes-daemon-*.service user unit; name it: install-service <unit>"
  printf '%s' "$units"
}

dropin_file() {
  printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$1.d/fm-repo-identity.conf"
}

unit_path() {
  local unit=$1 environment
  environment=$(systemctl --user show -p Environment --value "$unit" 2>/dev/null) || return 1
  python3 -c '
import shlex, sys
for entry in shlex.split(sys.argv[1]):
    if entry.startswith("PATH="):
        print(entry[5:])
        break
' "$environment"
}

action_install_service() {
  local home unit shims dropin name rc=0 path
  home=$(resolve_home "${FM_HOME:-$SCRIPT_DIR/..}") || die "cannot resolve FM_HOME"
  unit=$(service_unit "${1:-}") || exit 1
  shims=$(shim_dir "$home")
  mkdir -p "$shims" || die "cannot create $shims"
  for name in git gh; do
    printf '%s\n' '#!/usr/bin/env bash' '# Written by fm-repo-identity.sh install-service.' \
      "exec $(quote_sq "$SELF") $name $(quote_sq "$home") \"\$@\"" > "$shims/$name" \
      || die "cannot write $shims/$name"
    chmod 0755 "$shims/$name" || die "cannot make $shims/$name executable"
  done
  path=$(unit_path "$unit") || die "cannot read PATH from $unit"
  [ -n "$path" ] || path=$PATH
  case ":$path:" in *":$shims:"*) ;; *) path="$shims:$path" ;; esac
  dropin=$(dropin_file "$unit")
  mkdir -p "$(dirname "$dropin")" || die "cannot create $(dirname "$dropin")"
  printf '%s\n' '# Written by fm-repo-identity.sh install-service; remove with uninstall-service.' \
    '[Service]' "Environment=\"PATH=$path\"" > "$dropin" || die "cannot write $dropin"
  systemctl --user daemon-reload || die "systemctl --user daemon-reload failed"
  fm_gh_bot_helper "$home/config" >/dev/null || rc=$?
  case "$rc" in
    0) echo "the service will ask gh-bot-identity which repositories use the bot" ;;
    1) echo "notice: gh-bot-identity is not installed; the service will use the built-in list $home/config/github-identity-repos" ;;
  esac
  echo "service drop-in written: $dropin"
  echo "takes effect when $unit next restarts; it was not restarted"
}

action_uninstall_service() {
  local home unit shims dropin
  home=$(resolve_home "${FM_HOME:-$SCRIPT_DIR/..}") || die "cannot resolve FM_HOME"
  unit=$(service_unit "${1:-}") || exit 1
  dropin=$(dropin_file "$unit")
  rm -f -- "$dropin"
  rmdir -- "$(dirname "$dropin")" 2>/dev/null || true
  shims=$(shim_dir "$home")
  rm -f -- "$shims/git" "$shims/gh"
  rmdir -- "$shims" 2>/dev/null || true
  systemctl --user daemon-reload || die "systemctl --user daemon-reload failed"
  echo "service drop-in removed; takes effect when $unit next restarts"
}

case "${1:-}" in
  which) [ "$#" -eq 2 ] || { usage >&2; exit 2; }; action_which "$2" ;;
  install-service) [ "$#" -le 2 ] || { usage >&2; exit 2; }; action_install_service "${2:-}" ;;
  uninstall-service) [ "$#" -le 2 ] || { usage >&2; exit 2; }; action_uninstall_service "${2:-}" ;;
  git-credential) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; action_git_credential "$2" "${3:-}" ;;
  git) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; home=$2; shift 2; action_git "$home" "$@" ;;
  gh) [ "$#" -ge 2 ] || { usage >&2; exit 2; }; home=$2; shift 2; action_gh "$home" "$@" ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
