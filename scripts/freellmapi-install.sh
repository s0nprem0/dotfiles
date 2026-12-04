#!/usr/bin/env bash
# Install, update, or repair the FreeLLMAPI gateway.
#
# Usage:
#   scripts/freellmapi-install.sh             # install if missing, then ensure service/key
#   scripts/freellmapi-install.sh --update    # pull upstream, reinstall deps, rebuild
#   scripts/freellmapi-install.sh --dry-run   # print the plan, change nothing
#
# Environment:
#   FREELLMAPI_DIR   install directory (default: ${XDG_DATA_HOME:-$HOME/.local/share}/freellmapi)
#   FREELLMAPI_REPO  git remote (default: https://github.com/tashfeenahmed/freellmapi.git)
#   FREELLMAPI_PORT  port written to .env on first install (default: 3001)
#   FREELLMAPI_KEY_FILE  unified key path (default: ~/.secrets/freellmapi-key)
#
# The upstream checkout, node_modules, build output, SQLite database and .env
# stay outside the dotfiles repo. Only the systemd unit and this script are
# tracked. The unified key is written to ~/.secrets (mode 0600), never printed.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

DIR="${FREELLMAPI_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/freellmapi}"
REPO="${FREELLMAPI_REPO:-https://github.com/tashfeenahmed/freellmapi.git}"
PORT="${FREELLMAPI_PORT:-3001}"
KEY_FILE="${FREELLMAPI_KEY_FILE:-$HOME/.secrets/freellmapi-key}"
UNIT="freellmapi.service"
UNIT_SRC="$REPO_ROOT/.config/systemd/user/$UNIT"
UNIT_DST="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$UNIT"

UPDATE=false
DRY_RUN=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --update) UPDATE=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

info() { printf '  %s\n' "$*"; }
ok()   { printf '  ✓ %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die()  { printf '  ✗ %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

if $DRY_RUN; then
  echo "FreeLLMAPI dry run — nothing will change"
  echo "  install dir: $DIR"
  echo "  repo:        $REPO"
  echo "  port:        $PORT"
  echo "  key file:    $KEY_FILE"
  if [[ -d "$DIR/.git" ]]; then
    if $UPDATE; then
      echo "  would pull upstream, run npm ci, rebuild, then restart $UNIT"
    else
      echo "  already installed (pass --update to pull and rebuild)"
    fi
  else
    echo "  would clone the repo, run npm ci, build, write .env,"
    echo "  link the unit, enable $UNIT and write the unified key"
  fi
  exit 0
fi

have git  || die "git is required"
have node || die "node is required (Node 22+ recommended for the built-in SQLite reader)"
have npm  || die "npm is required"

# ── 1. Checkout ────────────────────────────────────────────────────────────
if [[ -d "$DIR/.git" ]]; then
  if $UPDATE; then
    info "Updating $DIR ..."
    git -C "$DIR" pull --ff-only
  else
    info "Using existing checkout at $DIR (pass --update to pull)"
  fi
else
  [[ -e "$DIR" ]] && die "$DIR exists but is not a git checkout"
  mkdir -p "$(dirname "$DIR")"
  info "Cloning $REPO ..."
  git clone --depth 1 "$REPO" "$DIR"
fi

# ── 2. Runtime env (never overwrite) ───────────────────────────────────────
if [[ ! -f "$DIR/.env" ]]; then
  info "Creating $DIR/.env ..."
  enc="$(node -e 'console.log(require("crypto").randomBytes(32).toString("hex"))')"
  printf 'ENCRYPTION_KEY=%s\nPORT=%s\n' "$enc" "$PORT" > "$DIR/.env"
  chmod 600 "$DIR/.env"
  ok ".env created (encryption key hidden)"
else
  ok ".env already exists — left unchanged"
fi

# ── 3. Dependencies and build ──────────────────────────────────────────────
if $UPDATE || [[ ! -d "$DIR/node_modules" ]]; then
  info "Installing dependencies ..."
  ( cd "$DIR" && npm ci --no-audit --no-fund )
fi

if $UPDATE || [[ ! -f "$DIR/server/dist/index.js" ]]; then
  info "Building server and dashboard ..."
  ( cd "$DIR" && NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=2048}" npm run build )
fi
ok "build present"

# ── 4. User service ────────────────────────────────────────────────────────
if ! have systemctl; then
  warn "systemctl not found — start manually:"
  warn "  (cd \"$DIR\" && node server/dist/index.js)"
  exit 0
fi

# Make the unit available even when deploy.sh has not been run yet. Compare
# resolved paths first so a deployed ~/.config/systemd symlink into this repo
# does not get replaced by a self-referential link.
if [[ -f "$UNIT_SRC" ]] && [[ "$(readlink -f "$UNIT_DST" 2>/dev/null || true)" != "$(readlink -f "$UNIT_SRC")" ]]; then
  mkdir -p "$(dirname -- "$UNIT_DST")"
  ln -sfn "$UNIT_SRC" "$UNIT_DST"
fi

systemctl --user daemon-reload
if systemctl --user enable --now "$UNIT" 2>/dev/null; then
  ok "$UNIT enabled and started"
else
  warn "could not start $UNIT; inspect: systemctl --user status $UNIT"
fi

# ── 5. Unified key (only when absent) ──────────────────────────────────────
if [[ -f "$KEY_FILE" ]]; then
  ok "unified key already present at $KEY_FILE — left unchanged"
else
  db="$DIR/server/data/freeapi.db"
  info "Waiting for the gateway database ..."
  for _ in $(seq 1 60); do
    [[ -f "$db" ]] && break
    sleep 1
  done
  [[ -f "$db" ]] || die "database not created; inspect: journalctl --user -u $UNIT"

  mkdir -p "$(dirname -- "$KEY_FILE")"
  chmod 700 "$(dirname -- "$KEY_FILE")"

  # Read the router's generated key straight from SQLite and write it with
  # mode 0600. No secret is put on a command line or written to output.
  key_ok=false
  for _ in $(seq 1 30); do
    if node --input-type=module -e '
import { DatabaseSync } from "node:sqlite";
import { writeFileSync } from "node:fs";
const [dbPath, keyPath] = process.argv.slice(1);
const db = new DatabaseSync(dbPath, { readOnly: true });
const row = db.prepare("SELECT value FROM settings WHERE key = ?").get("unified_api_key");
if (!row || !row.value) process.exit(1);
writeFileSync(keyPath, String(row.value).trim() + "\n", { mode: 0o600 });
' "$db" "$KEY_FILE" 2>/dev/null; then
      key_ok=true
      break
    fi
    sleep 1
  done

  if $key_ok; then
    ok "unified key written to $KEY_FILE"
  else
    warn "could not read the unified key automatically"
    warn "open http://localhost:$PORT and copy it from the Keys page"
  fi
fi

# ── 6. Smoke test (no secret in argv) ──────────────────────────────────────
if [[ -f "$KEY_FILE" ]]; then
  if node --input-type=module -e '
import { readFileSync } from "node:fs";
const [port, keyPath] = process.argv.slice(1);
const key = readFileSync(keyPath, "utf8").trim();
const r = await fetch(`http://127.0.0.1:${port}/v1/models`, {
  headers: { authorization: `Bearer ${key}` },
  signal: AbortSignal.timeout(5000),
});
process.exit(r.ok ? 0 : 1);
' "$PORT" "$KEY_FILE" 2>/dev/null; then
    ok "gateway responds on port $PORT"
  else
    warn "gateway did not answer yet; inspect: journalctl --user -u $UNIT"
  fi
fi

echo ""
echo "FreeLLMAPI is installed at $DIR"
echo "Dashboard: http://localhost:$PORT"
echo "Logs:      journalctl --user -u $UNIT"
