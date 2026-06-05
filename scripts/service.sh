#!/usr/bin/env bash
#
# service.sh -- Run AniMCP as a persistent background service via launchd.
#
# Installs a per-user LaunchAgent that starts AniMCP at login, restarts it if it
# crashes, and brings it back after a reboot (once you log in). No sudo needed.
#
# Usage:
#   ./scripts/service.sh <command> [--port N] [--public-url URL]
#
# Commands:
#   install     Build if needed, write the LaunchAgent, and start it
#   uninstall   Stop the service and remove the LaunchAgent
#   restart     Reload the service (pick up a new build or config)
#   status      Show launchd state + hit /health
#   logs        Tail the service log
#
# Notes:
#   - A LaunchAgent starts at *login*. For a truly headless box that must serve
#     before anyone logs in, use a LaunchDaemon in /Library/LaunchDaemons (root,
#     sudo) -- same plist, different directory. See the README.
#   - macOS only. On Linux use a systemd --user unit; on Windows, nssm/Task
#     Scheduler.

set -euo pipefail

if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
  C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[0;31m'; C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
  C_GREEN=''; C_YELLOW=''; C_RED=''; C_DIM=''; C_RESET=''
fi
ok()   { printf "${C_GREEN}[OK]${C_RESET}  %s\n" "$*"; }
warn() { printf "${C_YELLOW}[!!]${C_RESET}  %s\n" "$*"; }
err()  { printf "${C_RED}[ERR]${C_RESET} %s\n" "$*" >&2; }
dim()  { printf "${C_DIM}%s${C_RESET}\n" "$*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

LABEL="com.animcp.server"
PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
LOG="${REPO_ROOT}/animcp.log"
ENTRY="${REPO_ROOT}/dist/index.js"

PORT_ARG=""
PUBLIC_URL_ARG=""

usage() { sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

require_macos() {
  [[ "$(uname -s)" == "Darwin" ]] && return 0
  err "launchd is macOS-only. On Linux use a systemd --user service; see the README."
  exit 1
}

resolve_port() {
  [[ -n "$PORT_ARG" ]] && { printf '%s' "$PORT_ARG"; return; }
  if [[ -f "$REPO_ROOT/.env" ]]; then
    local p; p="$(grep -E '^PORT=' "$REPO_ROOT/.env" | tail -1 | cut -d= -f2- | tr -d '"')"
    [[ -n "$p" ]] && { printf '%s' "$p"; return; }
  fi
  printf '1337'
}

resolve_public_url() {
  [[ -n "$PUBLIC_URL_ARG" ]] && { printf '%s' "$PUBLIC_URL_ARG"; return; }
  if [[ -f "$REPO_ROOT/.env" ]]; then
    local u; u="$(grep -E '^PUBLIC_URL=' "$REPO_ROOT/.env" | tail -1 | cut -d= -f2- | tr -d '"')"
    [[ -n "$u" ]] && { printf '%s' "$u"; return; }
  fi
  printf 'http://localhost:%s' "$(resolve_port)"
}

ensure_build() {
  if [[ ! -f "$ENTRY" ]]; then
    warn "dist/index.js missing -- building first."
    ( cd "$REPO_ROOT" && npm run build )
  fi
}

node_path() {
  command -v node >/dev/null 2>&1 || { err "node not found on PATH."; exit 1; }
  command -v node
}

write_plist() {
  local node port public_url
  node="$(node_path)"
  port="$(resolve_port)"
  public_url="$(resolve_public_url)"
  mkdir -p "$(dirname "$PLIST")"
  cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${node}</string>
    <string>${ENTRY}</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${REPO_ROOT}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PORT</key>
    <string>${port}</string>
    <key>PUBLIC_URL</key>
    <string>${public_url}</string>
    <key>FEED_STORE_PATH</key>
    <string>${REPO_ROOT}/feeds.json</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${LOG}</string>
  <key>StandardErrorPath</key>
  <string>${LOG}</string>
</dict>
</plist>
PLIST_EOF
  dim "  wrote $PLIST"
  dim "  node=$node port=$port public_url=$public_url"
}

cmd_install() {
  require_macos
  ensure_build
  write_plist
  launchctl unload "$PLIST" >/dev/null 2>&1 || true
  launchctl load -w "$PLIST"
  ok "AniMCP service loaded ($LABEL). Starts at login, restarts on crash."
  sleep 1
  cmd_status || true
}

cmd_uninstall() {
  require_macos
  if [[ -f "$PLIST" ]]; then
    launchctl unload -w "$PLIST" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    ok "AniMCP service removed."
  else
    warn "No LaunchAgent at $PLIST -- nothing to remove."
  fi
}

cmd_restart() {
  require_macos
  [[ -f "$PLIST" ]] || { err "Not installed. Run: ./scripts/service.sh install"; exit 1; }
  ensure_build
  launchctl unload "$PLIST" >/dev/null 2>&1 || true
  launchctl load -w "$PLIST"
  ok "AniMCP service reloaded."
  sleep 1
  cmd_status || true
}

cmd_status() {
  require_macos
  local port; port="$(resolve_port)"
  if launchctl list | grep -q "$LABEL"; then
    local line; line="$(launchctl list | grep "$LABEL")"
    ok "launchd: $line"
    dim "  (columns: PID  status  label -- PID '-' means stopped, status 0 means last exit clean)"
  else
    warn "launchd: $LABEL not loaded."
  fi
  if curl -fsS "http://localhost:${port}/health" >/dev/null 2>&1; then
    ok "health: http://localhost:${port}/health responding"
  else
    warn "health: not responding on :${port} (still starting, crashed, or wrong port)."
  fi
}

cmd_logs() {
  [[ -f "$LOG" ]] || { warn "No log yet at $LOG"; exit 0; }
  dim "tail -f $LOG  (Ctrl-C to stop)"
  tail -n 40 -f "$LOG"
}

main() {
  [[ $# -gt 0 ]] || usage
  local command="$1"; shift || true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --port)        PORT_ARG="${2:?--port requires a value}"; shift 2 ;;
      --public-url)  PUBLIC_URL_ARG="${2:?--public-url requires a value}"; shift 2 ;;
      *)             err "Unknown option: $1"; usage ;;
    esac
  done
  case "$command" in
    install)   cmd_install ;;
    uninstall) cmd_uninstall ;;
    restart)   cmd_restart ;;
    status)    cmd_status ;;
    logs)      cmd_logs ;;
    --help|-h|help) usage ;;
    *)         err "Unknown command: $command"; usage ;;
  esac
}

main "$@"
