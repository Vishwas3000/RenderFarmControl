# Flamenco — Host (Manager) & Workers Setup Guide

> How to set up the Manager machine and connect worker Macs to the cluster.
> For this project: FlamencoRenderingTest | Last updated: 2026-04-02

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [Cluster Roles Explained](#2-cluster-roles-explained)
3. [Host (Manager) Setup](#3-host-manager-setup)
4. [Shared Storage Setup](#4-shared-storage-setup)
5. [Worker Setup (per Mac)](#5-worker-setup-per-mac)
6. [Connecting Workers to the Manager](#6-connecting-workers-to-the-manager)
7. [Worker Tags & Scheduling](#7-worker-tags--scheduling)
8. [Submitting a Job](#8-submitting-a-job)
9. [Adding More Workers to the Cluster](#9-adding-more-workers-to-the-cluster)
10. [Current Cluster State (This Machine)](#10-current-cluster-state-this-machine)
11. [Troubleshooting](#11-troubleshooting)

---

## 1. Prerequisites

### Manager machine (Host)

| Requirement | Details |
|---|---|
| **OS** | macOS 10.14 or later (any Apple Silicon or Intel) |
| **Flamenco Manager binary** | Download from https://flamenco.blender.org/download/ |
| **Blender** | `/Applications/Blender.app` — used to verify worker paths |
| **Port 8080 open** | Must be reachable by all worker Macs on the LAN |
| **Port 9000 open** | Only needed while running `serve.py` for worker onboarding |
| **Shared storage** | A folder accessible to all machines (SMB share, NAS, or local path) |
| **Python 3** | For `serve.py` bootstrap server — built into macOS 12+, or `brew install python` |

Check Python 3 is available:
```bash
python3 --version   # needs 3.6+
```

Check port 8080 is reachable from other machines:
```bash
curl http://YOUR_MANAGER_IP:8080/api/v3/configuration
# Should return JSON
```

---

### Worker machine (Volunteer)

These are checked automatically by `setup-worker.sh` — but confirm them first to avoid surprises.

| Requirement | Checked by script | Notes |
|---|---|---|
| **macOS 10.14+** | — | Apple Silicon (arm64) or Intel (amd64) both supported |
| **Blender at `/Applications/Blender.app`** | ✔ Step 2 | Script warns and asks to confirm if missing |
| **Network access to Manager `:8080`** | ✔ Step 7 | Must be on same LAN or VPN |
| **`curl`** | — | Built into macOS — always present |
| **`python3`** | — | Built into macOS 12.3+; needed for step 7 verification |
| **No sudo / admin required** | — | Everything installs into `$HOME` |
| **~50 MB free disk space** | — | For the worker binary in `~/flamenco-worker/` |
| **Shared storage mounted** | — | Only needed if getting binary from share (`/Volumes/FlamencoShared`) |

> **No internet required** if the binary is available in shared storage (`FileSharedStorage/worker-setup/flamenco-worker-arm64`).
> Internet is only used as a fallback if the shared binary is missing.

Check Python 3 on the worker:
```bash
python3 --version
```

If missing on older macOS:
```bash
brew install python
# or: xcode-select --install  (installs system Python 3)
```

---

### Network requirements summary

```
Manager Mac  ←→  Worker Macs
  port 8080       (Flamenco task distribution)
  port 9000       (bootstrap server, only during onboarding)

All Macs  ←→  Shared Storage
  SMB / NFS       (blend files, render output)
  same mount path on every machine
```

---

## 2. Cluster Roles Explained


| Role | What it does | How many |
|---|---|---|
| **Manager (Host)** | Runs the job queue, web dashboard, Shaman file store. Distributes tasks to workers. | 1 per farm |
| **Worker (Volunteer)** | Receives tasks from Manager, runs Blender to render frames, reports back. | 1 to N |
| **Artist machine** | Has Blender + Flamenco add-on installed. Submits jobs. Can be the same as Manager. | Any |

```
Artist → submits job → Manager → distributes tasks → Workers → renders frames → Shared Storage
```

---

## 3. Host (Manager) Setup

### Installation

```bash
# Extract the downloaded package
cd ~/Downloads
tar -xzf flamenco-3.8.5-macos-arm64.tar.gz   # Apple Silicon
# OR
tar -xzf flamenco-3.8.5-macos-amd64.tar.gz   # Intel Mac

cd flamenco-3.8.5-macos-arm64
```

### First-Time Setup Wizard

```bash
./flamenco-manager -setup
```

Open the printed URL in your browser (e.g. `http://192.168.1.100:8080`).

The Setup Assistant will ask for:
1. **Storage path** — path where the shared storage is mounted (e.g. `/Volumes/flamenco-storage`)
2. **Blender path** — path to Blender executable on worker machines
3. Review and save configuration

After saving, it creates `flamenco-manager.yaml` in the same directory.

### Starting the Manager

```bash
cd ~/Downloads/flamenco-3.8.5-macos-arm64
./flamenco-manager
```

Manager starts on port `8080` by default. Web dashboard is at `http://localhost:8080`.

### Manager Configuration File

`flamenco-manager.yaml` — reference for this project:

```yaml
_meta:
  version: 3
manager_name: Flamenco
database: flamenco-manager.sqlite
listen: :8080
autodiscoverable: true
shared_storage_path: /path/to/shared/storage
shaman:
  enabled: true

variables:
  blender:
    values:
    - platform: darwin
      value: /Applications/Blender.app/Contents/MacOS/Blender
  blenderArgs:
    values:
    - platform: all
      value: -b -y
  render:
    values:
    - platform: all
      value: /path/to/shared/storage/render
  jobs:
    values:
    - platform: all
      value: /path/to/shared/storage/jobs
```

**Key fields:**

| Field | Description |
|---|---|
| `listen` | Port Manager listens on (default `:8080`) |
| `autodiscoverable` | Workers can auto-find Manager on LAN (`true`/`false`) |
| `shared_storage_path` | Root of shared storage (must match path on all machines) |
| `shaman.enabled` | Enable file deduplication (recommended `true`) |
| `variables.blender` | Path to Blender executable on each platform |
| `variables.blenderArgs` | CLI args passed to Blender (`-b -y` = background + auto-confirm) |

### Keep Manager Running (launchd)

To auto-start Manager on boot, create a launchd plist:

```bash
# Create the plist
cat > ~/Library/LaunchAgents/org.flamenco.manager.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>org.flamenco.manager</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Users/YOUR_USER/Downloads/flamenco-3.8.5-macos-arm64/flamenco-manager</string>
    </array>
    <key>WorkingDirectory</key>
    <string>/Users/YOUR_USER/Downloads/flamenco-3.8.5-macos-arm64</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/flamenco-manager.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/flamenco-manager.log</string>
</dict>
</plist>
EOF

# Load it
launchctl load ~/Library/LaunchAgents/org.flamenco.manager.plist
```

---

## 4. Shared Storage Setup

All machines (Manager + every Worker) must mount the **same shared folder at the same path**.

### Option A: Host the share from the Manager Mac (SMB)

On the Manager machine:

1. **System Settings → General → Sharing → File Sharing** → Enable
2. Add the folder (e.g. `/Users/shared/flamenco-storage`) as a shared folder
3. Set permissions (Read & Write for relevant users)
4. Note the SMB address shown (e.g. `smb://192.168.1.100/flamenco-storage`)

### Option B: Use a NAS (Synology, QNAP, etc.)

Configure SMB share on NAS, note the address.

### Mounting on Worker Macs

```bash
# Create mount point — must be same path on every machine
sudo mkdir -p /Volumes/flamenco-storage

# Mount the share (replace with your address)
mount_smbfs -o mfsymlinks //user:password@192.168.1.100/flamenco-storage /Volumes/flamenco-storage

# Verify
ls /Volumes/flamenco-storage
```

> **Critical:** `/Volumes/flamenco-storage` must be identical across ALL machines. The Manager's `shared_storage_path` must point to this same path.

### Auto-mount on worker boot (fstab)

```bash
# Add to /etc/fstab
echo "//user:password@192.168.1.100/flamenco-storage /Volumes/flamenco-storage smbfs rw,auto 0 0" | sudo tee -a /etc/fstab
```

### Create required subdirectories (on Manager machine only)

```bash
mkdir -p /Volumes/flamenco-storage/render
mkdir -p /Volumes/flamenco-storage/jobs
mkdir -p /Volumes/flamenco-storage/file-store
```

---

## 5. Worker Setup (per Mac)

> See [Section 1 — Prerequisites](#1-prerequisites) for the full checklist before running anything here.

### Installation

Each worker uses the **same Flamenco download package** as the Manager — just run the worker binary instead.

```bash
# On each worker machine — extract the same package
tar -xzf flamenco-3.8.5-macos-arm64.tar.gz
cd flamenco-3.8.5-macos-arm64
```

### GPU Setup BEFORE starting the worker

This is critical — Blender's GPU preferences must be saved before the worker starts:

```bash
# Open Blender interactively on the worker machine
open /Applications/Blender.app
```

Inside Blender:
1. **Edit → Preferences → System**
2. Set **Cycles Render Devices** → enable Metal GPU (or CPU if no GPU)
3. Set **Threads** if desired
4. **Quit Blender** (preferences auto-save)

> Do NOT add `--factory-startup` to `blenderArgs` — it resets GPU preferences.

### Worker Configuration File

Create `flamenco-worker.yaml` in the same directory as the `flamenco-worker` binary:

```yaml
# flamenco-worker.yaml

# Manager URL — use explicit address for reliability
# Leave blank for LAN auto-discovery
manager_url: http://MANAGER_IP:8080/

# Task types this worker accepts — must match what jobs need
task_types:
  - blender
  - ffmpeg
  - file-management
  - echo

# Exit code 47 triggers automatic worker restart
restart_exit_code: 47
```

Replace `MANAGER_IP` with the Manager machine's IP or hostname (e.g. `192.168.1.100` or `manager.local`).

### Starting the Worker

```bash
cd ~/Downloads/flamenco-3.8.5-macos-arm64
./flamenco-worker
```

On first run, the worker:
1. Registers itself with the Manager (gets a UUID)
2. Saves credentials to `~/Library/Application Support/Flamenco/flamenco-worker-credentials.yaml`
3. Starts polling for tasks

You'll see it appear in the Manager web dashboard under **Workers** within seconds.

### Keep Worker Running (launchd)

```bash
cat > ~/Library/LaunchAgents/org.flamenco.worker.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>org.flamenco.worker</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Users/YOUR_USER/Downloads/flamenco-3.8.5-macos-arm64/flamenco-worker</string>
    </array>
    <key>WorkingDirectory</key>
    <string>/Users/YOUR_USER/Downloads/flamenco-3.8.5-macos-arm64</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/tmp/flamenco-worker.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/flamenco-worker.log</string>
</dict>
</plist>
EOF

launchctl load ~/Library/LaunchAgents/org.flamenco.worker.plist
```

---

## 6. Connecting Workers to the Manager

### Auto-Discovery (same subnet, no config needed)

If Manager has `autodiscoverable: true` (default) and all machines are on the same LAN subnet, workers will find the Manager automatically. Leave `manager_url` blank in `flamenco-worker.yaml`.

### Manual Connection (explicit URL — more reliable)

Set `manager_url` in `flamenco-worker.yaml`:

```yaml
manager_url: http://192.168.1.100:8080/
```

Test connectivity:
```bash
curl http://192.168.1.100:8080/api/v3/configuration
# Should return JSON, not "Connection refused"
```

### Firewall

On the Manager Mac:
- **System Settings → Network → Firewall → Options**
- Add `flamenco-manager` to allowed apps
- OR allow port 8080 explicitly

### Verify Worker Connected

In the web dashboard (`http://manager-ip:8080`), go to **Workers** tab.
Worker should appear with status **Awake**.

Via API:
```bash
curl http://localhost:8080/api/v3/worker-mgt/workers
```

---

## 7. Worker Tags & Scheduling

### Worker Tags

Tags let you assign specific jobs to specific workers (e.g. GPU-only workers, high-RAM workers).

1. Web dashboard → **Workers** → click a worker
2. Assign tags (create them first under Settings)
3. When submitting a job, specify the tag in the add-on settings

### Sleep Schedules

Workers can be set to sleep (stop accepting tasks) during certain hours:

1. Web dashboard → **Workers** → click a worker → **Sleep Schedule**
2. Set days/hours when worker should sleep (e.g. business hours on a shared machine)
3. Worker wakes automatically when schedule ends

### Worker Status Control

From the web dashboard or API:

| Action | Effect |
|---|---|
| **Awake** | Accept and process tasks |
| **Asleep** | Finish current task, then stop accepting |
| **Offline** | Disconnect from farm (restart to reconnect) |

---

## 8. Submitting a Job

### Via Blender Add-on (recommended)

1. Save `.blend` file to shared storage path
2. **Output Properties** → Flamenco section
3. Click **Fetch job types**
4. Select **Simple Blender Render**
5. Set frame range, chunk size, output root
6. Click **Submit to Flamenco**

> The add-on uses BAT (Blender Asset Tracer) to pack all assets and upload via Shaman before submitting.

### Via REST API (programmatic)

```python
import json, urllib.request, time
from pathlib import Path

MANAGER = "http://localhost:8080"
RENDER_ROOT = "/Volumes/flamenco-storage/render"
BLEND_FILE = "/Volumes/flamenco-storage/projects/myfilm/scene.blend"

timestamp = time.strftime("%Y-%m-%d_%H%M%S")
render_output_path = str(Path(RENDER_ROOT) / "MyJob" / timestamp / "######")

payload = {
    "name": "MyJob",
    "type": "simple-blender-render",
    "priority": 50,
    "submitter_platform": "darwin",
    "settings": {
        "frames": "1-250",
        "chunk_size": 5,
        "render_output_root": RENDER_ROOT,
        "render_output_path": render_output_path,
        "add_path_components": 0,
        "blendfile": BLEND_FILE,
        "fps": 24.0,
        "format": "PNG",
        "image_file_extension": ".png",
        "has_previews": False,
        "scene": "Scene"
    }
}

data = json.dumps(payload).encode()
req = urllib.request.Request(
    f"{MANAGER}/api/v3/jobs",
    data=data,
    headers={"Content-Type": "application/json"},
    method="POST"
)
with urllib.request.urlopen(req) as r:
    resp = json.loads(r.read())
    print(f"Job submitted: {resp['id']} — status: {resp['status']}")
```

---

## 9. Adding More Workers to the Cluster

### Prerequisites checklist before running the script

Confirm on the **worker Mac** before starting:

- [ ] macOS 10.14 or later
- [ ] Blender installed at `/Applications/Blender.app`
- [ ] Connected to the same LAN as the Manager (`192.168.1.87`)
- [ ] Can reach the Manager: `curl http://192.168.1.87:8080/api/v3/configuration`
- [ ] `python3` available: `python3 --version`
- [ ] ~50 MB free disk space in home directory

And on the **Manager machine** before workers connect:

- [ ] `flamenco-manager` is running (port 8080)
- [ ] Bootstrap server is running: `python3 serve.py` (port 9000)
- [ ] Firewall allows ports 8080 and 9000

---

### One-command setup

**Step 1 — Start bootstrap server on Manager** (keep this running while workers join):

```bash
cd /Users/sudeepsharma/Documents/GitHub/FlamencoRenderingTest/FileSharedStorage/worker-setup
python3 serve.py
```

You'll see:
```
  Workers run this ONE command to join the farm:

    curl -s http://192.168.1.87:9000/setup-worker.sh -o /tmp/setup-worker.sh && bash /tmp/setup-worker.sh
```

**Step 2 — Run this on each worker Mac** (download first, then run — required for interactive prompts):

```bash
curl -s http://192.168.1.87:9000/setup-worker.sh -o /tmp/setup-worker.sh && bash /tmp/setup-worker.sh
```

> **Do not** use `curl ... | bash` — the `read` prompts (GPU setup, Blender missing warning) won't work when stdin is piped. Always download to a temp file first.

**Option B — via shared storage** (if share is already mounted):
```bash
bash /Volumes/FlamencoShared/worker-setup/setup-worker.sh
```

---

### What the script does

```
[1/7] Detecting system       — reads arch (arm64/amd64), hostname, macOS version
[2/7] Checking Blender       — verifies /Applications/Blender.app exists
                               asks to confirm if missing before continuing
[3/7] Installing worker      — copies binary from shared storage (no internet)
                               falls back to downloading from flamenco.blender.org
[4/7] Writing config         — creates ~/flamenco-worker/flamenco-worker.yaml
                               bakes in manager URL and task types
[5/7] GPU setup              — opens Blender, waits for you to quit
                               saves Metal GPU / CPU preference for renders
[6/7] Auto-start service     — installs launchd plist at
                               ~/Library/LaunchAgents/org.flamenco.worker.plist
                               worker starts automatically on every login
[7/7] Verifying connection   — checks Manager is reachable (HTTP 200)
                               confirms worker appears in Manager's worker list
```

Progress bar and spinner shown at every step. On failure, the script prints which step failed and how to debug with `bash -x`.

---

### No Manager restart needed

Workers can join or leave while the farm is running. The Manager detects new workers as they connect.

---

### Scaling tips

| Workers | Optimal `chunk_size` | Notes |
|---|---|---|
| 1–2 | 1–3 | Maximise parallelism |
| 3–8 | 3–5 | Good balance |
| 8+ | 5–10 | Reduces task scheduling overhead |

---

## 10. Current Cluster State (This Machine)

This Mac runs both Manager and Worker (single-machine setup):

| Component | Path | Port/Status |
|---|---|---|
| Flamenco Manager | `~/Downloads/flamenco-3.8.5-macos-arm64/flamenco-manager` | `:8080` running |
| Flamenco Worker | `~/Downloads/flamenco-3.8.5-macos-arm64/flamenco-worker` | Background process |
| Shared Storage | `FlamencoRenderingTest/FileSharedStorage/` | Local path |
| Render Output | `FileSharedStorage/render/` | PNG frames saved here |
| Blender | `/Applications/Blender.app` (v3.6.23) | Used by worker |
| Manager config | `flamenco-3.8.5-macos-arm64/flamenco-manager.yaml` | |
| Worker config | `flamenco-3.8.5-macos-arm64/flamenco-worker.yaml` | |

### Worker config (`flamenco-worker.yaml`)

```yaml
manager_url: http://localhost:8080/
task_types:
  - blender
  - ffmpeg
  - file-management
  - echo
restart_exit_code: 47
```

### Manager config key variables

```yaml
variables:
  blender:
    values:
    - platform: darwin
      value: /Applications/Blender.app/Contents/MacOS/Blender
  blenderArgs:
    values:
    - platform: all
      value: -b -y
  render:
    values:
    - platform: all
      value: /Users/sudeepsharma/Documents/GitHub/FlamencoRenderingTest/FileSharedStorage/render
```

### To extend to multiple Macs

When adding more Macs to this farm:
1. Point `shared_storage_path` in `flamenco-manager.yaml` to a **real network share** (e.g. SMB from NAS)
2. Mount that share on each worker Mac at `/Volumes/flamenco-storage`
3. Update `variables.blender` / `variables.render` to use `/Volumes/flamenco-storage/...`
4. Update `manager_url` in each worker's `flamenco-worker.yaml` to this machine's LAN IP

Get this Mac's LAN IP:
```bash
ipconfig getifaddr en0   # Ethernet
ipconfig getifaddr en1   # WiFi
```

---

## 11. Troubleshooting

### Worker won't pick up tasks

- Check task types: job uses `blender`, worker must have `blender` in `task_types`
- Verify with: `curl http://localhost:8080/api/v3/worker-mgt/workers`
- Restart worker after editing `flamenco-worker.yaml`

### Worker registered but status stuck on "awake" with no tasks

- Check job status via dashboard or API
- Verify the job is in `queued` or `active` status (not `failed`)
- Check worker task_types match the job's task_type

### Blender crashes during render

- Check worker log: `tail -f /tmp/flamenco-worker.log`
- Test render manually on the worker machine:
  ```bash
  /Applications/Blender.app/Contents/MacOS/Blender -b /path/to/scene.blend --render-frame 1
  ```

### Shared storage not writable

```bash
# Test from each machine
touch /Volumes/flamenco-storage/.write_test && rm /Volumes/flamenco-storage/.write_test
echo $?   # Should be 0
```

### Manager not reachable from worker

```bash
# From worker machine
curl http://MANAGER_IP:8080/api/v3/configuration
# Should return JSON
```

If fails: check Manager firewall (port 8080), check Manager is running.

### View logs

```bash
# Manager (if started manually)
tail -f /tmp/flamenco-manager.log

# Worker
tail -f /tmp/flamenco-worker.log

# Check running processes
pgrep -la flamenco
```

### Cancel or re-queue a failed job

Via API:
```bash
# Cancel a job
curl -X POST http://localhost:8080/api/v3/jobs/JOB_ID/setstatus \
  -H "Content-Type: application/json" \
  -d '{"status": "canceled", "reason": "manual cancel"}'

# Re-queue failed tasks
curl -X POST http://localhost:8080/api/v3/jobs/JOB_ID/setstatus \
  -H "Content-Type: application/json" \
  -d '{"status": "queued", "reason": "requeue"}'
```

---

*Generated 2026-04-02. Verify paths against your actual installation.*
