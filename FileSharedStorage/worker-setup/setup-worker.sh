#!/usr/bin/env bash
# =============================================================================
#  Flamenco Worker Setup — One-shot installer for Mac cluster workers
#
#  Usage (download then run — required for interactive prompts):
#    curl -s http://192.168.1.87:9000/setup-worker.sh -o /tmp/setup-worker.sh && bash /tmp/setup-worker.sh
#
#  Usage (from shared storage):
#    bash /Volumes/FlamencoShared/worker-setup/setup-worker.sh
# =============================================================================

set -euo pipefail

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'

# ── Config ────────────────────────────────────────────────────────────────────
MANAGER_URL="http://192.168.1.87:8080"
FLAMENCO_VERSION="3.8.5"
INSTALL_DIR="$HOME/flamenco-worker"
SHARED_STORAGE="/Volumes/FlamencoShared"
BLENDER_PATH="/Applications/Blender.app/Contents/MacOS/Blender"
LOG_FILE="/tmp/flamenco-worker.log"
DOWNLOAD_ARM64="https://flamenco.blender.org/downloads/flamenco-${FLAMENCO_VERSION}-macos-arm64.tar.gz"
DOWNLOAD_AMD64="https://flamenco.blender.org/downloads/flamenco-${FLAMENCO_VERSION}-macos-amd64.tar.gz"

STEPS_TOTAL=7
CURRENT_STEP=0

# ── Helpers ───────────────────────────────────────────────────────────────────
log()  { echo -e "  ${CYAN}▸${RESET} $*"; }
ok()   { echo -e "  ${GREEN}✔${RESET} $*"; }
warn() { echo -e "  ${YELLOW}⚠${RESET}  $*"; }
fail() { echo -e "\n  ${RED}✖  ERROR:${RESET} $*\n"; exit 1; }

step() {
  CURRENT_STEP=$(( CURRENT_STEP + 1 ))
  local filled=$(( CURRENT_STEP * 20 / STEPS_TOTAL ))
  local empty=$(( 20 - filled ))
  local bar=""
  for _ in $(seq 1 $filled); do bar+="█"; done
  for _ in $(seq 1 $empty);  do bar+="░"; done
  echo ""
  echo -e "  ${BOLD}[$CURRENT_STEP/$STEPS_TOTAL]${RESET} ${BOLD}$*${RESET}"
  echo -e "  ${DIM}${bar} $(( CURRENT_STEP * 100 / STEPS_TOTAL ))%${RESET}"
}

# Spinner — run as background process, killed when task finishes
_SPINNER_PID=""
spinner_start() {
  local msg="$1"
  (
    local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    local i=0
    while true; do
      printf "\r  ${CYAN}%s${RESET}  %s  " "${frames[$i]}" "$msg"
      i=$(( (i + 1) % ${#frames[@]} ))
      sleep 0.1
    done
  ) &
  _SPINNER_PID=$!
  disown "$_SPINNER_PID"
}

spinner_stop() {
  if [ -n "$_SPINNER_PID" ]; then
    kill "$_SPINNER_PID" 2>/dev/null || true
    _SPINNER_PID=""
    printf "\r\033[2K"   # clear the spinner line
  fi
}

# Clean up spinner on any exit
trap 'spinner_stop' EXIT

# Error handler
trap 'spinner_stop; echo -e "\n  ${RED}✖  Failed at step $CURRENT_STEP/$STEPS_TOTAL (line $LINENO).${RESET}"; echo -e "  ${DIM}Run with bash -x /tmp/setup-worker.sh to debug.${RESET}\n"' ERR

# ── Banner ────────────────────────────────────────────────────────────────────
clear 2>/dev/null || true
echo ""
echo -e "${BOLD}${CYAN}  ╔══════════════════════════════════════════════╗${RESET}"
echo -e "${BOLD}${CYAN}  ║     Flamenco Worker Setup — Mac Cluster      ║${RESET}"
echo -e "${BOLD}${CYAN}  ║     Manager › ${MANAGER_URL}           ║${RESET}"
echo -e "${BOLD}${CYAN}  ╚══════════════════════════════════════════════╝${RESET}"
echo ""
echo -e "  ${DIM}This script will install and start the Flamenco render worker${RESET}"
echo -e "  ${DIM}on this machine and connect it to the render farm.${RESET}"
echo ""

# ── Step 1: Detect system ─────────────────────────────────────────────────────
step "Detecting system"

spinner_start "Reading hardware info..."
ARCH=$(uname -m)
case "$ARCH" in
  arm64)  ARCH_LABEL="Apple Silicon (arm64)"; BINARY_NAME="flamenco-worker-arm64" ;;
  x86_64) ARCH_LABEL="Intel (amd64)";         BINARY_NAME="flamenco-worker-amd64" ;;
  *)      spinner_stop; fail "Unknown architecture: $ARCH" ;;
esac
MAC_MODEL=$(system_profiler SPHardwareDataType 2>/dev/null \
  | awk -F': ' '/Model Name/{print $2}' | xargs || echo "Mac")
MACOS_VER=$(sw_vers -productVersion 2>/dev/null || echo "unknown")
spinner_stop

ok "Model:    $MAC_MODEL"
ok "Chip:     $ARCH_LABEL"
ok "macOS:    $MACOS_VER"
ok "Hostname: $(hostname -s)"

# ── Step 2: Check Blender ─────────────────────────────────────────────────────
step "Checking Blender"

spinner_start "Looking for Blender..."
sleep 0.5   # give spinner a moment to show
spinner_stop

if [ -x "$BLENDER_PATH" ]; then
  BLENDER_VERSION=$("$BLENDER_PATH" --version 2>/dev/null | head -1 || echo "unknown")
  ok "Found: $BLENDER_VERSION"
  ok "Path:  $BLENDER_PATH"
else
  warn "Blender not found at $BLENDER_PATH"
  warn "Download from https://www.blender.org/download/ and install to /Applications"
  echo ""
  echo -e "  ${YELLOW}Worker won't be able to render without Blender.${RESET}"
  echo ""
  read -rp "  Continue anyway? [y/N] " _yn </dev/tty
  [[ "$_yn" =~ ^[Yy]$ ]] || fail "Aborted — install Blender first then re-run this script."
fi

# ── Step 3: Install worker binary ─────────────────────────────────────────────
step "Installing Flamenco Worker v${FLAMENCO_VERSION}"

mkdir -p "$INSTALL_DIR"
WORKER_BIN="$INSTALL_DIR/flamenco-worker"
SHARED_BINARY="${SHARED_STORAGE}/worker-setup/${BINARY_NAME}"

# Check if already installed at the correct version
if [ -x "$WORKER_BIN" ]; then
  EXISTING_VERSION=$("$WORKER_BIN" -version 2>/dev/null | awk '{print $NF}' || echo "")
  if [ "$EXISTING_VERSION" = "$FLAMENCO_VERSION" ]; then
    ok "Already installed (v${EXISTING_VERSION}) — skipping download"
    INSTALLED_VERSION="$EXISTING_VERSION"
  else
    warn "Found v${EXISTING_VERSION}, need v${FLAMENCO_VERSION} — updating"
    _INSTALL_NEEDED=true
  fi
else
  _INSTALL_NEEDED=true
fi

if [ "${_INSTALL_NEEDED:-false}" = "true" ]; then
  if [ -f "$SHARED_BINARY" ]; then
    spinner_start "Copying from shared storage..."
    cp "$SHARED_BINARY" "$WORKER_BIN"
    chmod +x "$WORKER_BIN"
    spinner_stop
    ok "Installed from shared storage (no internet needed)"

  else
    warn "Binary not in shared storage — downloading from internet"
    echo ""

    TMP_DIR=$(mktemp -d)
    trap "rm -rf $TMP_DIR; spinner_stop" EXIT

    if [ "$ARCH" = "arm64" ]; then
      DOWNLOAD_URL="$DOWNLOAD_ARM64"
      TAR_NAME="flamenco-${FLAMENCO_VERSION}-macos-arm64.tar.gz"
    else
      DOWNLOAD_URL="$DOWNLOAD_AMD64"
      TAR_NAME="flamenco-${FLAMENCO_VERSION}-macos-amd64.tar.gz"
    fi

    log "Source: $DOWNLOAD_URL"
    echo ""
    curl -L --progress-bar "$DOWNLOAD_URL" -o "$TMP_DIR/$TAR_NAME" 2>&1 \
      || fail "Download failed — check your internet connection."
    echo ""

    spinner_start "Extracting archive..."
    tar -xzf "$TMP_DIR/$TAR_NAME" -C "$TMP_DIR" \
      || { spinner_stop; fail "Failed to extract archive."; }
    cp "$TMP_DIR/"*/flamenco-worker "$WORKER_BIN"
    chmod +x "$WORKER_BIN"
    spinner_stop
    ok "Downloaded and installed"
  fi

  INSTALLED_VERSION=$("$WORKER_BIN" -version 2>/dev/null | awk '{print $NF}' || echo "?")
fi

ok "Binary: $WORKER_BIN  (v${INSTALLED_VERSION})"

# ── Step 4: Write config ──────────────────────────────────────────────────────
step "Writing worker configuration"

CONFIG_FILE="$INSTALL_DIR/flamenco-worker.yaml"

spinner_start "Writing config..."
cat > "$CONFIG_FILE" << YAML
# Flamenco Worker — auto-generated by setup-worker.sh
# Machine: $(hostname -s) | $(date)

manager_url: "${MANAGER_URL}/"

task_types:
  - blender
  - ffmpeg
  - file-management
  - echo

restart_exit_code: 47
YAML
spinner_stop

ok "Config: $CONFIG_FILE"
ok "Manager: ${MANAGER_URL}/"

# ── Step 5: GPU setup ─────────────────────────────────────────────────────────
step "GPU / Render device setup (one-time)"

echo ""
echo -e "  ${YELLOW}Action required — takes about 30 seconds:${RESET}"
echo ""
echo    "    1. Blender will open"
echo    "    2. Go to  Edit → Preferences → System → Cycles Render Devices"
echo    "    3. Enable Metal GPU  (or CPU if you prefer)"
echo    "    4. Press  ⌘Q  to quit — preferences save automatically"
echo ""

if [ -x "$BLENDER_PATH" ]; then
  read -rp "  Press Enter to open Blender › " _ </dev/tty
  echo ""
  open "$BLENDER_PATH"
  echo -e "  ${CYAN}▸${RESET}  Blender is opening..."
  echo ""
  echo    "  Once Blender is open:"
  echo    "    1. Edit → Preferences → System → Cycles Render Devices"
  echo    "    2. Enable Metal GPU  (or CPU if preferred)"
  echo    "    3. Quit Blender  ⌘Q  — preferences save automatically"
  echo ""
  read -rp "  Press Enter here once you have quit Blender › " _ </dev/tty
  echo ""
  ok "GPU preferences saved"
else
  warn "Blender not found — skipping. Set GPU preferences manually before first render."
fi

# ── Step 6: Install launchd service ──────────────────────────────────────────
step "Installing auto-start service"

PLIST_PATH="$HOME/Library/LaunchAgents/org.flamenco.worker.plist"

spinner_start "Registering launchd service..."

cat > "$PLIST_PATH" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>org.flamenco.worker</string>
    <key>ProgramArguments</key>
    <array>
        <string>${WORKER_BIN}</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${INSTALL_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_FILE}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_FILE}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>${HOME}</string>
    </dict>
</dict>
</plist>
PLIST

launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load   "$PLIST_PATH" \
  || { spinner_stop; fail "launchctl failed — try running: launchctl load $PLIST_PATH"; }

spinner_stop
ok "Service registered: org.flamenco.worker"
ok "Worker will start automatically on every login"

# ── Step 7: Verify connection ─────────────────────────────────────────────────
step "Verifying connection to Manager"

spinner_start "Waiting for worker to register with Manager..."
sleep 5

WORKER_NAME=$(hostname -s)
HTTP_STATUS=$(curl -o /dev/null -s -w "%{http_code}" "${MANAGER_URL}/api/v3/configuration" || echo "000")
spinner_stop

if [ "$HTTP_STATUS" != "200" ]; then
  warn "Cannot reach Manager at ${MANAGER_URL}  (HTTP $HTTP_STATUS)"
  warn "Check that the Manager is running and port 8080 is open."
  warn "Worker is installed — it will connect automatically once the Manager is reachable."
else
  REGISTERED=$(curl -s "${MANAGER_URL}/api/v3/worker-mgt/workers" 2>/dev/null \
    | python3 -c "
import sys, json
workers = json.load(sys.stdin).get('workers', [])
for w in workers:
    if '${WORKER_NAME}' in w.get('name',''):
        print(w['name'] + '  —  ' + w['status'])
        break
" 2>/dev/null || echo "")

  if [ -n "$REGISTERED" ]; then
    ok "Connected!  $REGISTERED"
  else
    warn "Worker not visible yet — it may still be starting up."
    warn "Check the dashboard: ${MANAGER_URL}"
  fi
fi

# ── Done ──────────────────────────────────────────────────────────────────────
echo ""
echo -e "  ${GREEN}${BOLD}╔══════════════════════════════════════════════╗${RESET}"
echo -e "  ${GREEN}${BOLD}║           Setup complete! 🎉                 ║${RESET}"
echo -e "  ${GREEN}${BOLD}╚══════════════════════════════════════════════╝${RESET}"
echo ""
echo -e "  ${BOLD}Installed to:${RESET}   $INSTALL_DIR"
echo -e "  ${BOLD}Auto-start:${RESET}     on login  (launchd)"
echo -e "  ${BOLD}Dashboard:${RESET}      ${MANAGER_URL}"
echo ""
echo -e "  ${DIM}── Useful commands ─────────────────────────────────────${RESET}"
echo -e "  ${CYAN}Logs:${RESET}      tail -f $LOG_FILE"
echo -e "  ${CYAN}Stop:${RESET}      launchctl unload ~/Library/LaunchAgents/org.flamenco.worker.plist"
echo -e "  ${CYAN}Start:${RESET}     launchctl load   ~/Library/LaunchAgents/org.flamenco.worker.plist"
echo -e "  ${CYAN}Status:${RESET}    curl ${MANAGER_URL}/api/v3/worker-mgt/workers"
echo ""
