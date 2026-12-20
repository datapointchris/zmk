#!/usr/bin/env bash
set -euo pipefail

# Overridable so a fork can install itself, and so this script can be exercised
# against the commit under test rather than against whatever is on main.
REPO_URL="${ZMK_REPO_URL:-https://github.com/datapointchris/zmk.git}"
INSTALL_DIR="${ZMK_INSTALL_DIR:-$HOME/.local/share/zmk}"
BIN_DIR="${ZMK_BIN_DIR:-$HOME/.local/bin}"
WORKSPACE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/zmk"
BASHSELFUPDATE_REPO_URL="${BASHSELFUPDATE_REPO_URL:-https://github.com/datapointchris/bashselfupdate.git}"
BASHSELFUPDATE_INSTALL_URL="https://github.com/datapointchris/bashselfupdate"

info() { echo "[info] $*"; }
success() { echo "[ok] $*"; }
error() { echo "[error] $*" >&2; }

# The installer runs before bin/zmk is on disk, so it keeps its own copy of the
# tool's PATH probe, and every probe here goes through it.
tool_installed() {
  command -v "$1" &>/dev/null
}

# Every git call in this script goes through here, so an environment setting or
# a timeout has one place to attach. Each caller decides what a failed git
# means. The bashselfupdate functions sourced below run their own git.
run_git() {
  git "$@"
}

if ! tool_installed git; then
  error "git is required but not installed"
  exit 1
fi

mkdir -p "$BIN_DIR"

# The clone below removes a non-repo directory at the install path, and a
# multi-gigabyte west workspace can sit inside one. Each workspace is a
# rebuildable checkout, so it belongs in cache. Both paths are under $HOME, which
# makes the move a rename rather than a re-download.
#
# A repo whose workspace already sits in the cache keeps that one, as the tool
# itself does: mv cannot replace a non-empty directory, and under set -e its
# failure would stop the install before the clone.
migrate_legacy_workspaces() {
  [[ -d "$INSTALL_DIR" ]] || return 0
  [[ ! -d "$INSTALL_DIR/.git" ]] || return 0

  local workspace name moved=0 kept=0
  for workspace in "$INSTALL_DIR"/*/; do
    [[ -f "$workspace/.west/config" ]] || continue
    name="$(basename "$workspace")"
    if [[ -f "$WORKSPACE_DIR/$name/.west/config" ]]; then
      kept=$((kept + 1))
      continue
    fi
    mkdir -p "$WORKSPACE_DIR"
    mv "$workspace" "$WORKSPACE_DIR/"
    moved=$((moved + 1))
  done

  if [[ "$moved" -gt 0 ]]; then
    success "Moved $moved build workspace(s) to $WORKSPACE_DIR"
  fi
  if [[ "$kept" -gt 0 ]]; then
    info "Kept $kept workspace(s) already in $WORKSPACE_DIR; the copies under $INSTALL_DIR are removed with it"
  fi
}

# Cloned with git rather than piped from its install script over curl, because
# that is the one transport this installer already requires and the two are not
# equally available: a locked-down network can allow github.com over git while
# blocking raw.githubusercontent.com.
install_bashselfupdate() {
  local dir="${XDG_LIB_HOME:-$HOME/.local/lib}/bashselfupdate"

  if [[ ! -d "$dir/.git" ]]; then
    rm -rf "$dir"
    mkdir -p "$(dirname "$dir")"
    run_git clone --quiet "$BASHSELFUPDATE_REPO_URL" "$dir" || return 1
  fi

  source "$dir/lib/version.sh"
  source "$dir/lib/source.sh"
  source "$dir/lib/update.sh"

  bashselfupdate_checkout_latest "$dir" >/dev/null
}

# Not fatal. zmk builds firmware without it. `zmk update` degrades to an
# actionable error, and the newer-release notice is not shown.
info "Installing bashselfupdate..."
if install_bashselfupdate; then
  success "bashselfupdate installed"
else
  error "Could not install bashselfupdate — 'zmk update' will not work until it is"
  error "  Install it separately: $BASHSELFUPDATE_INSTALL_URL"
fi

migrate_legacy_workspaces

if [[ ! -d "$INSTALL_DIR/.git" ]]; then
  info "Installing zmk..."
  if [[ -d "$INSTALL_DIR" ]]; then
    rm -rf "$INSTALL_DIR"
  fi
  if ! run_git clone --quiet "$REPO_URL" "$INSTALL_DIR"; then
    error "Failed to clone zmk repository"
    exit 1
  fi
  success "zmk cloned to $INSTALL_DIR"
fi

# checkout_latest rather than update: a fresh clone lands on main, which between
# releases is ahead of the newest tag, and update declines a checkout that is not
# sitting on one. It leaves the checkout on a branch and is idempotent, which is
# what makes re-running this script mean what everyone assumes it means.
if declare -F bashselfupdate_checkout_latest &>/dev/null; then
  if ! tag=$(bashselfupdate_checkout_latest "$INSTALL_DIR"); then
    error "Failed to move zmk to its latest release"
    exit 1
  fi
  success "zmk at $tag"
else
  # Reachable only when bashselfupdate could not be installed above. Without it,
  # `zmk update` cannot have left a detached HEAD, so pull works here.
  if ! run_git -C "$INSTALL_DIR" pull --quiet; then
    error "Failed to update zmk"
    exit 1
  fi
  success "zmk updated from $(run_git -C "$INSTALL_DIR" rev-parse --abbrev-ref HEAD)"
fi

ln -sf "$INSTALL_DIR/bin/zmk" "$BIN_DIR/zmk"
success "zmk installed: $BIN_DIR/zmk"

# zmk-build is this tool's former name. Its symlink still resolves and its clone
# still answers `zmk-build update`, so a machine keeping them would carry two
# tools that disagree about what the verbs are.
if [[ -L "$BIN_DIR/zmk-build" ]]; then
  rm -f "$BIN_DIR/zmk-build"
  success "Removed the zmk-build symlink"
fi
if [[ -d "$HOME/.local/share/zmk-build/.git" ]]; then
  rm -rf "$HOME/.local/share/zmk-build"
  success "Removed the zmk-build clone"
fi

# The tools zmk needs are declared once, in the ZMK_TOOLS table in bin/zmk,
# each row as tool|what zmk needs it for|how to install it. bin/zmk is on disk
# by now, so its rows are read rather than copied. Running bin/zmk to list them
# would need python3, which is one of the tools being checked.
while IFS='|' read -r tool purpose install; do
  if ! tool_installed "$tool"; then
    error "$tool is not installed — zmk needs it $purpose"
    error "  $install"
  fi
done < <(sed -n '/^ZMK_TOOLS=(/,/^)/p' "$INSTALL_DIR/bin/zmk" | sed -n 's/^  "\(.*\)"$/\1/p')

if tool_installed zmk; then
  info "Run 'zmk --help' to get started"
else
  info "Add $BIN_DIR to your PATH, then run 'zmk --help'"
fi
