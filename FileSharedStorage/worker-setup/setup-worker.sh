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
MANAGER_IP="192.168.1.87"
MANAGER_URL="http://${MANAGER_IP}:8080"
FLAMENCO_VERSION="3.8.5"
INSTALL_DIR="$HOME/flamenco-worker"
MOUNT_POINT="$HOME/FlamencoShared"
SHARE_NAME="FlamencoRenderingTest"
SHARED_STORAGE="$MOUNT_POINT"
BLENDER_PATH="/Applications/Blender.app/Contents/MacOS/Blender"
LOG_FILE="/tmp/flamenco-worker.log"
DOWNLOAD_ARM64="https://flamenco.blender.org/downloads/flamenco-${FLAMENCO_VERSION}-macos-arm64.tar.gz"
DOWNLOAD_AMD64="https://flamenco.blender.org/downloads/flamenco-${FLAMENCO_VERSION}-macos-amd64.tar.gz"

STEPS_TOTAL=8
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

# ── Step 1: Mount shared storage ─────────────────────────────────────────────
step "Mounting shared storage"

if mount | grep -q "$MOUNT_POINT"; then
  ok "Already mounted at $MOUNT_POINT"
else
  mkdir -p "$MOUNT_POINT"

  # Check if credentials are saved in Keychain
  KEYCHAIN_USER=$(security find-internet-password -s "$MANAGER_IP" -r "smb " \
    -g 2>/dev/null | grep "acct" | sed 's/.*"acct"<blob>="//' | sed 's/"//' || true)
  KEYCHAIN_PASS=$(security find-internet-password -s "$MANAGER_IP" -r "smb " \
    -w 2>/dev/null || true)

  if [ -n "$KEYCHAIN_USER" ] && [ -n "$KEYCHAIN_PASS" ]; then
    log "Using saved credentials for $KEYCHAIN_USER"
    SHARE_USER="$KEYCHAIN_USER"
    SHARE_PASS="$KEYCHAIN_PASS"
  else
    echo -e "  Enter the ${BOLD}Manager Mac${RESET} login credentials (needed for write access):"
    echo -e "  ${DIM}These will be saved to Keychain so you won't be asked again.${RESET}"
    echo ""
    read -rp  "  Username › " SHARE_USER </dev/tty
    read -rsp "  Password › " SHARE_PASS </dev/tty
    echo ""
    echo ""
  fi

  spinner_start "Mounting as '$SHARE_USER'..."
  # safe='' encodes ALL special chars including @ and : which break URL parsing
  ENCODED_USER=$(python3 -c \
    "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" \
    "$SHARE_USER" 2>/dev/null || echo "$SHARE_USER")
  ENCODED_PASS=$(python3 -c \
    "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" \
    "$SHARE_PASS" 2>/dev/null || echo "$SHARE_PASS")
  if mount_smbfs \
       "//${ENCODED_USER}:${ENCODED_PASS}@${MANAGER_IP}/${SHARE_NAME}" \
       "$MOUNT_POINT" > /tmp/flamenco_mount.log 2>&1; then
    spinner_stop
    ok "Mounted as $SHARE_USER"
    # Save credentials to Keychain for future use
    security add-internet-password -s "$MANAGER_IP" -r "smb " \
      -a "$SHARE_USER" -w "$SHARE_PASS" -U 2>/dev/null || true
    ok "Credentials saved to Keychain"
  else
    spinner_stop
    echo -e "\n  ${RED}✖  Mount failed.${RESET} System error:"
    sed 's/^/      /' /tmp/flamenco_mount.log
    echo ""
    fail "Could not mount //$MANAGER_IP/$SHARE_NAME\n\n  Check on the Manager Mac (192.168.1.87):\n    • System Settings → General → Sharing → File Sharing is ON\n    • '$SHARE_NAME' is in the shared folders list\n    • Username / password are correct\n    • Both Macs are on the same WiFi or network"
  fi

  ok "Share: //$MANAGER_IP/$SHARE_NAME → $MOUNT_POINT"
fi

# Verify the share has the expected structure
spinner_start "Verifying shared storage contents..."
sleep 1
spinner_stop
if [ -d "$MOUNT_POINT/FileSharedStorage" ]; then
  ok "Shared storage verified: $(ls "$MOUNT_POINT/FileSharedStorage/" | tr '\n' '  ')"
else
  fail "Share mounted but 'FileSharedStorage' folder not found inside it.\n  Contents of share: $(ls "$MOUNT_POINT" 2>/dev/null | tr '\n' ' ')\n  Make sure the FlamencoRenderingTest folder is what was shared, not a parent folder."
fi

# Create /opt/flamenco symlink — same path on every Mac regardless of username
if [ -L "/opt/flamenco" ] || [ -d "/opt/flamenco" ]; then
  ok "Path symlink already exists: /opt/flamenco"
else
  sudo mkdir -p /opt
  sudo ln -s "$MOUNT_POINT/FileSharedStorage" /opt/flamenco
  ok "Created path symlink: /opt/flamenco → $MOUNT_POINT/FileSharedStorage"
fi

# ── Step 2: Detect system ─────────────────────────────────────────────────────
step "Detecting system"   # step 2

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
SHARED_BINARY="${MOUNT_POINT}/FileSharedStorage/worker-setup/${BINARY_NAME}"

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
step "GPU / Render device setup (automated)"

if [ -x "$BLENDER_PATH" ]; then
  # Write a headless Python script — runs inside Blender -b, no window needed
  GPU_SCRIPT=$(mktemp /tmp/flamenco_gpu_XXXX.py)
  cat > "$GPU_SCRIPT" << 'PYEOF'
import bpy

prefs  = bpy.context.preferences
cycles = prefs.addons.get("cycles")
if not cycles:
    print("[gpu-setup] Cycles not found — skipping")
    bpy.ops.wm.quit_blender()

cprefs = cycles.preferences
cprefs.refresh_devices()

enabled_type = None
for device_type in ("METAL", "CUDA", "OPTIX", "HIP", "ONEAPI"):
    try:
        cprefs.compute_device_type = device_type
        cprefs.refresh_devices()
        gpus = [d for d in cprefs.devices if d.type != "CPU"]
        if gpus:
            for d in cprefs.devices:
                d.use = True
            enabled_type = device_type
            print(f"[gpu-setup] Enabled {device_type}: {[d.name for d in gpus]}")
            break
    except Exception as e:
        print(f"[gpu-setup] {device_type} unavailable: {e}")

if not enabled_type:
    try:
        cprefs.compute_device_type = "NONE"
    except Exception:
        pass
    print("[gpu-setup] No GPU found — CPU will be used")

bpy.ops.wm.save_userpref()
print("[gpu-setup] Preferences saved")
bpy.ops.wm.quit_blender()
PYEOF

  spinner_start "Configuring GPU preferences (running Blender headless)..."
  "$BLENDER_PATH" -b --python "$GPU_SCRIPT" > /tmp/flamenco_gpu_setup.log 2>&1
  EXIT_CODE=$?
  spinner_stop
  rm -f "$GPU_SCRIPT"

  if [ $EXIT_CODE -eq 0 ]; then
    GPU_LINE=$(grep "\[gpu-setup\] Enabled" /tmp/flamenco_gpu_setup.log || echo "")
    if [ -n "$GPU_LINE" ]; then
      ok "GPU configured: $(echo "$GPU_LINE" | sed 's/.*\[gpu-setup\] //')"
    else
      ok "No GPU detected — Blender configured to use CPU"
    fi
    ok "Preferences saved (no manual steps needed)"
  else
    warn "Blender exited with code $EXIT_CODE — check: cat /tmp/flamenco_gpu_setup.log"
    warn "Worker will fall back to CPU rendering"
  fi
else
  warn "Blender not found — skipping. Worker will use CPU rendering."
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

# Auto-mount agent — remounts the share on login before the worker starts
MOUNT_PLIST="$HOME/Library/LaunchAgents/org.flamenco.mount.plist"
MOUNT_SCRIPT="$INSTALL_DIR/mount-share.sh"

cat > "$MOUNT_SCRIPT" << MOUNTSCRIPT
#!/usr/bin/env bash
MOUNT_POINT="$MOUNT_POINT"
MANAGER_IP="$MANAGER_IP"
SHARE_NAME="$SHARE_NAME"
if mount | grep -q "\$MOUNT_POINT"; then exit 0; fi
mkdir -p "\$MOUNT_POINT"
SHARE_USER=\$(security find-internet-password -s "\$MANAGER_IP" -r "smb " -g 2>/dev/null | grep "acct" | sed 's/.*"acct"<blob>="//' | sed 's/"//' || true)
SHARE_PASS=\$(security find-internet-password -s "\$MANAGER_IP" -r "smb " -w 2>/dev/null || true)
if [ -n "\$SHARE_USER" ] && [ -n "\$SHARE_PASS" ]; then
  ENCODED_USER=\$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "\$SHARE_USER" 2>/dev/null || echo "\$SHARE_USER")
  ENCODED_PASS=\$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "\$SHARE_PASS" 2>/dev/null || echo "\$SHARE_PASS")
  mount_smbfs "//\${ENCODED_USER}:\${ENCODED_PASS}@\${MANAGER_IP}/\${SHARE_NAME}" "\$MOUNT_POINT" 2>/dev/null || true
fi
MOUNTSCRIPT
chmod +x "$MOUNT_SCRIPT"

cat > "$MOUNT_PLIST" << MOUNTPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>org.flamenco.mount</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>${MOUNT_SCRIPT}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/flamenco-mount.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/flamenco-mount.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>${HOME}</string>
    </dict>
</dict>
</plist>
MOUNTPLIST

launchctl unload "$MOUNT_PLIST" 2>/dev/null || true
launchctl load   "$MOUNT_PLIST" 2>/dev/null || true
ok "Auto-mount registered: share will remount on every login"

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
