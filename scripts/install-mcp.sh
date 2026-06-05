#!/usr/bin/env bash
#
# install-mcp.sh -- Register the AniMCP server into your local MCP clients.
#
# Scans this machine for installed MCP clients (Claude Code, Claude Desktop,
# Cursor, Windsurf, VS Code) and writes the AniMCP server entry into each one's
# config, using the correct transport shape per client. Backs up every config
# before editing and is safe to re-run (idempotent upsert).
#
# Usage:
#   ./scripts/install-mcp.sh [--tool <name>] [--url <url>] [--name <id>]
#                            [--remove] [--dry-run] [--no-interactive] [--help]
#
# Clients:
#   claude-code     -- `claude mcp add` CLI, else ~/.claude.json  (native http)
#   claude-desktop  -- claude_desktop_config.json  (http via mcp-remote shim)
#   cursor          -- ~/.cursor/mcp.json  (native url)
#   windsurf        -- ~/.codeium/windsurf/mcp_config.json  (serverUrl)
#   vscode          -- VS Code user mcp.json  (servers + type:http)
#   all             -- every detected client (default)
#
# Flags:
#   --tool <name>     Configure only the named client
#   --url <url>       Server URL (default: ${PUBLIC_URL:-http://localhost:1337}/mcp)
#   --name <id>       Server id written into configs (default: animcp)
#   --remove          Remove the AniMCP entry instead of adding it
#   --dry-run         Show what would change; write nothing
#   --no-interactive  Skip the selector; act on all detected clients
#   --help            Show this help
#
# Requires: jq (for the JSON-editing clients). Claude Code via its CLI does not.
# Platform: macOS, Linux, Windows Git Bash / WSL. bash 3.2+.

set -euo pipefail

# ---------------------------------------------------------------------------
# Colours -- only when stdout supports colour
# ---------------------------------------------------------------------------
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
  C_GREEN=$'\033[0;32m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[0;31m'
  C_CYAN=$'\033[0;36m';  C_BOLD=$'\033[1m';      C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
  C_GREEN=''; C_YELLOW=''; C_RED=''; C_CYAN=''; C_BOLD=''; C_DIM=''; C_RESET=''
fi

ok()     { printf "${C_GREEN}[OK]${C_RESET}  %s\n" "$*"; }
warn()   { printf "${C_YELLOW}[!!]${C_RESET}  %s\n" "$*"; }
err()    { printf "${C_RED}[ERR]${C_RESET} %s\n" "$*" >&2; }
header() { printf "\n${C_BOLD}%s${C_RESET}\n" "$*"; }
dim()    { printf "${C_DIM}%s${C_RESET}\n" "$*"; }

# Action-aware wording (REMOVE is a "true"/"false" string, so branch explicitly).
act_word()  { if $REMOVE; then printf 'entry removed'; else printf 'updated'; fi; }
verb_word() { if $REMOVE; then printf 'removing';      else printf 'registering'; fi; }
done_word() { if $REMOVE; then printf 'Removed from';  else printf 'Registered in'; fi; }

BOX_INNER=52
box_top() { printf "  +"; printf '%0.s-' $(seq 1 $BOX_INNER); printf "+\n"; }
box_bot() { box_top; }
strip_ansi() { awk '{ gsub(/\033\[[0-9;]*m/, ""); print }' <<< "$1"; }
box_row() {
  local raw="$1" visible pad
  visible="$(strip_ansi "$raw")"
  pad=$(( BOX_INNER - 2 - ${#visible} )); (( pad < 0 )) && pad=0
  printf "  | %s%*s |\n" "$raw" "$pad" ''
}

# ---------------------------------------------------------------------------
# Paths / config
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ALL_TOOLS=(claude-code claude-desktop cursor windsurf vscode)

SERVER_NAME="animcp"
SERVER_URL=""          # resolved in main()
REMOVE=false
DRY_RUN=false

# OS-specific application-support root for GUI apps.
app_support_dir() {
  case "$(uname -s)" in
    Darwin) printf '%s' "${HOME}/Library/Application Support" ;;
    *)      printf '%s' "${XDG_CONFIG_HOME:-${HOME}/.config}" ;;
  esac
}

claude_desktop_config() {
  case "$(uname -s)" in
    Darwin) printf '%s' "${HOME}/Library/Application Support/Claude/claude_desktop_config.json" ;;
    MINGW*|MSYS*|CYGWIN*) printf '%s' "${APPDATA:-$HOME/AppData/Roaming}/Claude/claude_desktop_config.json" ;;
    *)      printf '%s' "${XDG_CONFIG_HOME:-${HOME}/.config}/Claude/claude_desktop_config.json" ;;
  esac
}

vscode_config() { printf '%s' "$(app_support_dir)/Code/User/mcp.json"; }

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
usage() { sed -n '3,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

# ---------------------------------------------------------------------------
# Detection
# ---------------------------------------------------------------------------
detect_claude_code()    { command -v claude >/dev/null 2>&1 || [[ -f "${HOME}/.claude.json" || -d "${HOME}/.claude" ]]; }
detect_claude_desktop() { [[ -d "$(dirname "$(claude_desktop_config)")" ]]; }
detect_cursor()         { command -v cursor  >/dev/null 2>&1 || [[ -d "${HOME}/.cursor" ]]; }
detect_windsurf()       { command -v windsurf >/dev/null 2>&1 || [[ -d "${HOME}/.codeium" ]]; }
detect_vscode()         { command -v code     >/dev/null 2>&1 || [[ -d "$(dirname "$(vscode_config)")" ]]; }

is_detected() {
  case "$1" in
    claude-code)    detect_claude_code ;;
    claude-desktop) detect_claude_desktop ;;
    cursor)         detect_cursor ;;
    windsurf)       detect_windsurf ;;
    vscode)         detect_vscode ;;
    *)              return 1 ;;
  esac
}

tool_label() {
  case "$1" in
    claude-code)    printf "%-16s %s" "Claude Code"    "(~/.claude.json)" ;;
    claude-desktop) printf "%-16s %s" "Claude Desktop" "(mcp-remote shim)" ;;
    cursor)         printf "%-16s %s" "Cursor"         "(~/.cursor/mcp.json)" ;;
    windsurf)       printf "%-16s %s" "Windsurf"       "(~/.codeium/windsurf)" ;;
    vscode)         printf "%-16s %s" "VS Code"        "(User/mcp.json)" ;;
  esac
}

# ---------------------------------------------------------------------------
# jq helpers (shared by the JSON-editing clients)
# ---------------------------------------------------------------------------
require_jq() {
  command -v jq >/dev/null 2>&1 && return 0
  err "jq is required to edit JSON configs. Install it: brew install jq (macOS) / apt install jq."
  return 1
}

backup_file() {
  local path="$1"
  [[ -f "$path" ]] || return 0
  local stamp; stamp="$(date +%Y%m%d-%H%M%S)"
  cp "$path" "${path}.bak-${stamp}"
  dim "  backup: ${path}.bak-${stamp}"
}

# upsert_json <path> <container-key> <entry-jq-object>
#   entry-jq-object is a jq object literal that may reference $u (the URL).
#   e.g. '{type:"http", url:$u}'
upsert_json() {
  local path="$1" container="$2" entry="$3"
  require_jq || return 1

  # Load current content without touching disk; default to an empty object.
  local base='{}'
  if [[ -s "$path" ]]; then
    if ! jq -e . "$path" >/dev/null 2>&1; then
      err "$path is not valid JSON -- leaving it untouched."; return 1
    fi
    base="$(cat "$path")"
  elif $REMOVE; then
    dim "  $path absent -- nothing to remove."; return 0
  fi

  local filter
  if $REMOVE; then
    filter='if has($ck) then .[$ck] |= del(.[$n]) else . end'
  else
    filter="(.[\$ck] // {}) as \$c | .[\$ck] = (\$c + {(\$n): ${entry}})"
  fi

  local result
  result="$(printf '%s' "$base" | jq --arg ck "$container" --arg n "$SERVER_NAME" --arg u "$SERVER_URL" "$filter")" \
    || { err "$path: jq transform failed."; return 1; }

  if $DRY_RUN; then
    dim "  would write: $path"
    printf '%s\n' "$result" | sed 's/^/    /'
    return 0
  fi

  mkdir -p "$(dirname "$path")"
  backup_file "$path"
  printf '%s\n' "$result" > "$path"
}

# ---------------------------------------------------------------------------
# Per-client installers
# ---------------------------------------------------------------------------

install_claude_code() {
  # Prefer the official CLI; it writes user-scope config and validates transport.
  if command -v claude >/dev/null 2>&1; then
    if $DRY_RUN; then
      if $REMOVE; then dim "  would run: claude mcp remove $SERVER_NAME -s user"
      else dim "  would run: claude mcp add --transport http --scope user $SERVER_NAME $SERVER_URL"; fi
      return 0
    fi
    if $REMOVE; then
      claude mcp remove "$SERVER_NAME" -s user >/dev/null 2>&1 || true
      ok "Claude Code: removed '$SERVER_NAME'"
      return 0
    fi
    # Re-add cleanly so URL changes take effect.
    claude mcp remove "$SERVER_NAME" -s user >/dev/null 2>&1 || true
    if claude mcp add --transport http --scope user "$SERVER_NAME" "$SERVER_URL" >/dev/null 2>&1; then
      ok "Claude Code: '$SERVER_NAME' -> $SERVER_URL (via claude CLI)"
    else
      warn "Claude Code: claude CLI add failed; falling back to ~/.claude.json"
      upsert_json "${HOME}/.claude.json" mcpServers '{type:"http", url:$u}' \
        && ok "Claude Code: ~/.claude.json updated"
    fi
    return 0
  fi
  # No CLI: edit the JSON directly.
  upsert_json "${HOME}/.claude.json" mcpServers '{type:"http", url:$u}' \
    && ok "Claude Code: ~/.claude.json $(act_word)"
}

install_claude_desktop() {
  # Claude Desktop's config runs stdio commands; bridge HTTP with mcp-remote.
  local cfg; cfg="$(claude_desktop_config)"
  command -v npx >/dev/null 2>&1 || warn "Claude Desktop: npx not found -- install Node so the mcp-remote shim can run."
  upsert_json "$cfg" mcpServers '{command:"npx", args:["-y","mcp-remote",$u]}' \
    && ok "Claude Desktop: ${cfg/#$HOME/~} $(act_word)$( $REMOVE || printf ' (mcp-remote shim)' )"
  $REMOVE || warn "Claude Desktop: fully quit and reopen the app to load the change."
}

install_cursor() {
  upsert_json "${HOME}/.cursor/mcp.json" mcpServers '{url:$u}' \
    && ok "Cursor: ~/.cursor/mcp.json $(act_word)"
}

install_windsurf() {
  upsert_json "${HOME}/.codeium/windsurf/mcp_config.json" mcpServers '{serverUrl:$u}' \
    && ok "Windsurf: ~/.codeium/windsurf/mcp_config.json $(act_word)"
  $REMOVE || warn "Windsurf: press the refresh button in the MCP panel (Cascade) to reconnect."
}

install_vscode() {
  # VS Code uses a "servers" container and an explicit type field.
  local cfg; cfg="$(vscode_config)"
  upsert_json "$cfg" servers '{type:"http", url:$u}' \
    && ok "VS Code: ${cfg/#$HOME/~} $(act_word)"
}

install_tool() {
  case "$1" in
    claude-code)    install_claude_code ;;
    claude-desktop) install_claude_desktop ;;
    cursor)         install_cursor ;;
    windsurf)       install_windsurf ;;
    vscode)         install_vscode ;;
  esac
}

# ---------------------------------------------------------------------------
# Interactive selector (detected pre-checked)
# ---------------------------------------------------------------------------
interactive_select() {
  declare -a selected=() detected_map=()
  local t
  for t in "${ALL_TOOLS[@]}"; do
    if is_detected "$t" 2>/dev/null; then selected+=(1); detected_map+=(1); else selected+=(0); detected_map+=(0); fi
  done

  while true; do
    printf "\n"; box_top
    box_row "${C_BOLD}AniMCP -- MCP client installer${C_RESET}"
    box_row "${C_DIM}server: ${SERVER_NAME}$( $REMOVE && printf '  (remove)' || true )${C_RESET}"
    box_bot
    printf "\n  ${C_DIM}[*] = detected on this machine${C_RESET}\n\n"

    local i=0
    for t in "${ALL_TOOLS[@]}"; do
      local num=$(( i + 1 )) dot chk
      [[ "${detected_map[$i]}" == "1" ]] && dot="${C_GREEN}[*]${C_RESET}" || dot="${C_DIM}[ ]${C_RESET}"
      [[ "${selected[$i]}"     == "1" ]] && chk="${C_GREEN}[x]${C_RESET}" || chk="${C_DIM}[ ]${C_RESET}"
      printf "  %s  %s)  %s  %s\n" "$chk" "$num" "$dot" "$(tool_label "$t")"
      (( i++ )) || true
    done

    printf "\n  ------------------------------------------------\n"
    printf "  ${C_CYAN}[1-%s]${C_RESET} toggle  ${C_CYAN}[a]${C_RESET} all  ${C_CYAN}[n]${C_RESET} none  ${C_CYAN}[d]${C_RESET} detected\n" "${#ALL_TOOLS[@]}"
    printf "  ${C_GREEN}[Enter]${C_RESET} apply   ${C_RED}[q]${C_RESET} quit\n\n  >> "
    read -r input </dev/tty || input="q"

    case "$input" in
      q|Q) printf "\n"; ok "Aborted."; exit 0 ;;
      a|A) for (( j=0; j<${#ALL_TOOLS[@]}; j++ )); do selected[$j]=1; done ;;
      n|N) for (( j=0; j<${#ALL_TOOLS[@]}; j++ )); do selected[$j]=0; done ;;
      d|D) for (( j=0; j<${#ALL_TOOLS[@]}; j++ )); do selected[$j]="${detected_map[$j]}"; done ;;
      "")
        local any=false s
        for s in "${selected[@]}"; do [[ "$s" == "1" ]] && any=true && break; done
        $any && break || { printf "  ${C_YELLOW}Nothing selected.${C_RESET}\n"; sleep 1; } ;;
      *)
        local num
        for num in $input; do
          if [[ "$num" =~ ^[0-9]+$ ]]; then
            local idx=$(( num - 1 ))
            if (( idx >= 0 && idx < ${#ALL_TOOLS[@]} )); then
              [[ "${selected[$idx]}" == "1" ]] && selected[$idx]=0 || selected[$idx]=1
            fi
          fi
        done ;;
    esac

    local lines=$(( ${#ALL_TOOLS[@]} + 13 )) l
    for (( l=0; l<lines; l++ )); do printf '\033[1A\033[2K'; done
  done

  SELECTED_TOOLS=()
  local i2=0
  for t in "${ALL_TOOLS[@]}"; do
    [[ "${selected[$i2]}" == "1" ]] && SELECTED_TOOLS+=("$t")
    (( i2++ )) || true
  done
}

# ---------------------------------------------------------------------------
# URL resolution -- honour PUBLIC_URL / .env, ensure a /mcp path.
# ---------------------------------------------------------------------------
resolve_url() {
  [[ -n "$SERVER_URL" ]] && return 0   # explicit --url wins
  local base="${PUBLIC_URL:-}"
  if [[ -z "$base" && -f "$REPO_ROOT/.env" ]]; then
    base="$(grep -E '^PUBLIC_URL=' "$REPO_ROOT/.env" | tail -1 | cut -d= -f2- | tr -d '"' )"
  fi
  base="${base:-http://localhost:1337}"
  base="${base%/}"
  case "$base" in
    */mcp) SERVER_URL="$base" ;;
    *)     SERVER_URL="$base/mcp" ;;
  esac
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
main() {
  local tool="all" interactive_mode="auto"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tool)            tool="${2:?--tool requires a value}"; shift 2; interactive_mode="no" ;;
      --url)             SERVER_URL="${2:?--url requires a value}"; shift 2 ;;
      --name)            SERVER_NAME="${2:?--name requires a value}"; shift 2 ;;
      --remove)          REMOVE=true; shift ;;
      --dry-run)         DRY_RUN=true; shift ;;
      --no-interactive)  interactive_mode="no"; shift ;;
      --interactive)     interactive_mode="yes"; shift ;;
      --help|-h)         usage ;;
      *)                 err "Unknown option: $1"; usage ;;
    esac
  done

  resolve_url

  if [[ "$tool" != "all" ]]; then
    local valid=false t
    for t in "${ALL_TOOLS[@]}"; do [[ "$t" == "$tool" ]] && valid=true && break; done
    $valid || { err "Unknown client '$tool'. Valid: ${ALL_TOOLS[*]}"; exit 1; }
  fi

  local use_interactive=false
  if   [[ "$interactive_mode" == "yes" ]]; then use_interactive=true
  elif [[ "$interactive_mode" == "auto" && -t 0 && -t 1 && "$tool" == "all" ]]; then use_interactive=true
  fi

  SELECTED_TOOLS=()
  if $use_interactive; then
    interactive_select
  elif [[ "$tool" != "all" ]]; then
    SELECTED_TOOLS=("$tool")
  else
    header "AniMCP -- scanning for MCP clients..."
    printf "\n"
    local t
    for t in "${ALL_TOOLS[@]}"; do
      if is_detected "$t" 2>/dev/null; then
        SELECTED_TOOLS+=("$t")
        printf "  ${C_GREEN}[*]${C_RESET}  %s  ${C_DIM}detected${C_RESET}\n" "$(tool_label "$t")"
      else
        printf "  ${C_DIM}[ ]  %s  not found${C_RESET}\n" "$(tool_label "$t")"
      fi
    done
  fi

  if [[ ${#SELECTED_TOOLS[@]} -eq 0 ]]; then
    warn "No MCP clients selected or detected. Nothing to do."
    dim "  Force one with: --tool <name>   (${ALL_TOOLS[*]})"
    exit 0
  fi

  header "AniMCP -- $(verb_word) '${SERVER_NAME}'"
  printf "  URL:     %s\n" "$SERVER_URL"
  printf "  Clients: %s\n" "${SELECTED_TOOLS[*]}"
  $DRY_RUN && warn "dry-run: no files will be written."
  printf "\n"

  local t
  for t in "${SELECTED_TOOLS[@]}"; do
    printf "  ${C_DIM}- %s${C_RESET}\n" "$t"
    install_tool "$t" || warn "$t: step reported a problem (see above)."
  done

  printf "\n"; box_top
  box_row "${C_GREEN}${C_BOLD}Done. $(done_word) ${#SELECTED_TOOLS[@]} client(s).${C_RESET}"
  box_bot
  printf "\n"
  $REMOVE || dim "  Start the server first:  npm run dev   (or: npm run build && npm start)"
  $REMOVE || dim "  Restart each client to pick up the new server."
  printf "\n"
}

main "$@"
