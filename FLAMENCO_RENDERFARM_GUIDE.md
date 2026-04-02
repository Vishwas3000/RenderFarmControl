# Flamenco Render Farm — Mac Cluster Setup Guide

> Reference doc for setting up Flamenco on a macOS render farm cluster.
> Project: FlamencoRenderingTest | Last updated: 2026-04-02

---

## Table of Contents

1. [What is Flamenco](#1-what-is-flamenco)
2. [Architecture Overview](#2-architecture-overview)
3. [Installation on macOS](#3-installation-on-macos)
4. [Configuring a Mac Cluster](#4-configuring-a-mac-cluster)
5. [Networking Requirements](#5-networking-requirements)
6. [Storage & Shared Filesystem](#6-storage--shared-filesystem)
7. [Configuration Files Reference](#7-configuration-files-reference)
8. [Submitting Jobs from Blender](#8-submitting-jobs-from-blender)
9. [Supported Job Types](#9-supported-job-types)
10. [Monitoring via Web Dashboard](#10-monitoring-via-web-dashboard)
11. [macOS-Specific Gotchas](#11-macos-specific-gotchas)
12. [Quick Command Reference](#12-quick-command-reference)
13. [Official Resources](#13-official-resources)

---

## 1. What is Flamenco

Flamenco is a **free, open-source render farm manager** developed by the Blender Foundation and maintained by Blender Studio. Version 3 (released 2022) is a complete rewrite focused on:

- **Simplicity** — minimal setup steps, no cloud dependency, works fully offline
- **Flexibility** — custom job types via JavaScript compilers
- **Transparency** — easy visibility into job state, worker status, and task output
- **Independence** — files used by each job are locked at submission time (Shaman deduplication)

It is built in Go with a SQLite embedded database, exposed via an OpenAPI 3.0 REST API.

---

## 2. Architecture Overview

```
┌─────────────────────────────────────────────────┐
│                  Artist Machine                 │
│  Blender + Flamenco Add-on                      │
│  Submits jobs → Manager via REST API            │
└────────────────────┬────────────────────────────┘
                     │ HTTP / REST
         ┌───────────▼───────────┐
         │   Flamenco Manager    │
         │  - Job queue (SQLite) │
         │  - Web dashboard :8080│
         │  - Shaman dedup store │
         └───┬───────────┬───────┘
             │           │  Task distribution
     ┌───────▼──┐   ┌────▼──────┐
     │ Worker 1 │   │ Worker N  │
     │ Blender  │   │ Blender   │
     │ macOS    │   │ macOS     │
     └──────────┘   └───────────┘
             │           │
     ┌───────▼───────────▼───────┐
     │     Shared Storage        │
     │  SMB / NFS — same path    │
     │  on every machine         │
     └───────────────────────────┘
```

### Core Components

| Component | Role |
|-----------|------|
| **Manager** | Central coordinator. Holds job queue, distributes tasks, serves web dashboard, manages Shaman file store. |
| **Worker** | Render node. Connects to Manager, pulls tasks, executes Blender, reports back. |
| **Blender Add-on** | Installed on artist machines. Authenticates with Manager, submits jobs, monitors progress from within Blender. |
| **Shaman** | Built-in content-addressed file store. Deduplicates assets across jobs by SHA256 hash. |

---

## 3. Installation on macOS

### System Requirements

- macOS 10.10 or later
- Network connectivity between all machines
- Shared storage accessible to all machines (same mount path)
- Blender installed on each Worker machine (or in shared storage)

### Download

Single package contains Manager + Worker + Blender add-on.

| Architecture | Filename |
|---|---|
| Intel Mac | `flamenco-3.x.x-macos-amd64.tar.gz` |
| Apple Silicon (M1/M2/M3+) | `flamenco-3.x.x-macos-arm64.tar.gz` |

Download from: **https://flamenco.blender.org/download/**

### Manager Setup

```bash
# Extract and enter directory
tar -xzf flamenco-3.x.x-macos-arm64.tar.gz
cd flamenco-3.x.x

# Run initial setup wizard
./flamenco-manager -setup
```

The wizard will print available URLs (e.g. `http://192.168.1.100:8080`). Open in browser and follow the Setup Assistant:

1. Set **Storage Path** (your shared storage mount point)
2. Set **Blender Path** (path to Blender executable)
3. Set **Render Output Path** (within shared storage)
4. Save → Restart → Download the Blender add-on from the top-right corner of the dashboard

### Worker Setup

```bash
# On each worker machine — same download package
tar -xzf flamenco-3.x.x-macos-arm64.tar.gz
cd flamenco-3.x.x

# Optionally create flamenco-worker.yaml (see section 7)
# Then run
./flamenco-worker
```

Worker registers itself with Manager automatically. It will appear in the web dashboard.

### Optional Dependencies

| Dependency | Purpose | Install |
|---|---|---|
| **ImageMagick** | Rendered frame thumbnails in dashboard | `brew install imagemagick` |
| **FFmpeg** | Video encoding from frames (Intel only — see gotchas) | `brew install ffmpeg` |

---

## 4. Configuring a Mac Cluster

### Cluster Layout Example

```
Manager Machine (Mac)
  ├─ flamenco-manager (port 8080)
  ├─ Web dashboard
  └─ Shared storage host (SMB share or NAS)

Worker Mac 1
  ├─ Blender
  └─ flamenco-worker → connects to manager.local:8080

Worker Mac 2
  ├─ Blender
  └─ flamenco-worker → connects to manager.local:8080

Worker Mac N
  ...

All machines mount shared storage at identical path:
  /Volumes/flamenco-storage
```

### Step-by-Step Cluster Setup

**Step 1 — Configure shared storage (one-time)**

```bash
# Create mount point — must be IDENTICAL on every machine
sudo mkdir -p /Volumes/flamenco-storage

# Mount SMB share (replace with your NAS/server details)
mount_smbfs //user:password@nas.local/flamenco /Volumes/flamenco-storage

# Verify it's writable
touch /Volumes/flamenco-storage/.test && rm /Volumes/flamenco-storage/.test
```

For persistent auto-mount, add to `/etc/fstab`:
```
//user:password@nas.local/flamenco /Volumes/flamenco-storage smbfs rw,auto
```

**Step 2 — Set up Manager**

```bash
./flamenco-manager -setup
# Follow wizard, set storage path to /Volumes/flamenco-storage
```

**Step 3 — Configure GPU on each Worker (before running the worker)**

Open Blender on each worker machine manually:
1. Blender → Preferences → System → Cycles Render Devices
2. Enable GPU(s) as desired
3. Quit Blender (preferences auto-save to `~/Library/Application Support/Blender/`)

> Do NOT use `--factory-startup` in Blender args — it resets GPU settings.

**Step 4 — Start workers**

```bash
# On each worker machine
cd /path/to/flamenco
./flamenco-worker
```

Worker appears in Manager dashboard. No additional registration needed.

**Step 5 — Install Blender add-on on artist machines**

1. Open Manager dashboard → top-right corner → Download Add-on
2. Blender → Edit → Preferences → Add-ons → Install from Disk
3. Select downloaded `.zip`
4. Enable the add-on
5. Enter Manager URL in add-on preferences and test connection

---

## 5. Networking Requirements

### Default Ports

| Service | Port |
|---|---|
| Manager web dashboard + API | `8080` (configurable) |
| Worker → Manager | HTTP to port 8080 |
| Auto-discovery broadcast | LAN broadcast (same subnet) |

### Worker Discovery Modes

**Auto-discovery (default)**
Workers broadcast on LAN. Manager responds. Works on same subnet automatically.

**Manual (explicit URL)**
Set `manager_url` in `flamenco-worker.yaml` if auto-discovery fails (different subnets, VLANs):
```yaml
manager_url: "http://192.168.1.100:8080/"
```

### macOS Firewall

```bash
# Allow Manager port through macOS firewall
# System Settings → Network → Firewall → Options
# Add flamenco-manager to allowed apps
# OR open port manually:
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /path/to/flamenco-manager
```

Test connectivity from a worker:
```bash
curl http://manager.local:8080/api/v1/ping
```

### Network Recommendations

- **Ethernet** strongly preferred over WiFi (especially for large blend files)
- Static IP or DHCP reservation for Manager machine
- Use `.local` hostnames (Bonjour) for reliable LAN resolution

---

## 6. Storage & Shared Filesystem

### Critical Rule

> The shared storage **must mount to the exact same absolute path** on every machine (Manager + all Workers).

```
Manager:  /Volumes/flamenco-storage   ✓
Worker 1: /Volumes/flamenco-storage   ✓
Worker 2: /Volumes/flamenco-storage   ✓

Manager:  /Volumes/flamenco-storage   ✗
Worker 1: /mnt/farm                   ✗  ← different path = broken
```

### Supported Protocols

| Protocol | Use Case | Notes |
|---|---|---|
| **SMB/CIFS** | Mac clusters, NAS | Native macOS support; mount via Finder or CLI |
| **NFS** | Performance-sensitive | Better latency; requires NFS server config |
| **Local folder shared via SMB** | Small clusters | One Mac hosts the share |

### SMB Mount with Symlink Support

Shaman uses symlinks. Ensure your SMB mount supports them:

```bash
mount_smbfs -o mfsymlinks //user:password@nas.local/flamenco /Volumes/flamenco-storage
```

For Samba server config, add to `smb.conf`:
```ini
[global]
follow symlinks = yes
wide links = yes
unix extensions = no
```

### Shaman Deduplication System

Shaman stores files by SHA256 hash, creating per-job symlinks. This means:

- Unchanged files are never re-uploaded (fast re-submissions)
- Each job is independent — files are frozen at submission time
- Blend file changes mid-farm don't corrupt in-flight jobs

Storage structure:
```
/Volumes/flamenco-storage/
├── file-store/          # Content-addressed (SHA256)
│   ├── ab/cd/abcdef...  # Actual file bytes
│   └── xy/z0/xyz000...
├── jobs/
│   ├── job-001/         # Per-job symlinks
│   │   ├── scene.blend -> ../../file-store/ab/cd/abcdef...
│   │   └── texture.exr -> ../../file-store/xy/z0/xyz000...
│   └── job-002/
└── render/              # Output frames saved here
```

### Storage Sizing Estimate

```
(blend file size + textures) × concurrent jobs  = job storage
output resolution × bytes per frame × frame count = render output

Example:
  50MB blend + 200MB textures = 250MB per job
  5 concurrent jobs            = 1.25GB minimum job storage
  + render output space
```

---

## 7. Configuration Files Reference

### Manager: `flamenco-manager.yaml`

Located next to the `flamenco-manager` executable. Generated by setup wizard; edit manually for advanced config.

```yaml
# Network
listen_address: "0.0.0.0:8080"

# Storage
storage_location: "/Volumes/flamenco-storage"

# Shaman deduplication
shaman:
  enabled: true
  checkout_location: "/Volumes/flamenco-storage/jobs"

# Task timeout (seconds)
task_timeout: 7200  # 2 hours

# Auto-discovery
autodiscovery_enabled: true

# SQLite database path (relative to manager executable)
database_path: "flamenco-manager.sqlite"

# Platform-specific variables
variables:
  blender:
    label: "Blender executable"
    values:
      - platform: "darwin"
        value: "/Applications/Blender.app/Contents/MacOS/blender"
      - platform: "linux"
        value: "/opt/blender/blender"
      - platform: "windows"
        value: "C:\\Blender\\blender.exe"

  blender_args:
    label: "Blender CLI arguments"
    default_value: "-b -y"

  render:
    label: "Render output root"
    default_value: "/Volumes/flamenco-storage/render"

  job_storage:
    label: "Shaman checkout path"
    default_value: "/Volumes/flamenco-storage/jobs"
```

### Worker: `flamenco-worker.yaml`

Located in the worker's working directory.

```yaml
# Manager URL (leave blank for auto-discovery)
manager_url: "http://manager.local:8080/"

# Task types this worker accepts
task_types: [blender, ffmpeg, file-management, misc]

# Exit code that triggers worker restart (0 = disabled)
restart_exit_code: 47
```

### Worker Credentials: `flamenco-worker-credentials.yaml`

Auto-generated on first run. Contains UUID and auth token. **Do not edit manually.**

### Path Variables for Mixed-Platform Clusters

```yaml
variables:
  # Blender path per OS
  blender:
    values:
      - platform: "darwin"
        value: "/Applications/Blender.app/Contents/MacOS/blender"
      - platform: "windows"
        value: "C:\\Blender\\blender.exe"
      - platform: "linux"
        value: "/opt/blender/blender"

  # Shared storage path per OS
  storage:
    values:
      - platform: "darwin"
        value: "/Volumes/flamenco-storage"
      - platform: "windows"
        value: "Z:\\"
      - platform: "linux"
        value: "/mnt/flamenco"
```

---

## 8. Submitting Jobs from Blender

### Prerequisites

- `.blend` file **must be saved to shared storage** (e.g. `/Volumes/flamenco-storage/projects/myfilm/`)
- Flamenco add-on installed and connected to Manager
- Manager is running

### Submission Workflow

1. **Save scene** to shared storage path
2. **Output Properties** panel → scroll to Flamenco section
3. **Fetch job types** — pulls current job types from Manager
4. **Select job type** (Simple Blender Render or Single Image Render)
5. **Configure settings** (frames, chunk size, output path, priority)
6. **Submit to Flamenco** → job appears in web dashboard immediately

### Key Settings

| Setting | Description | Tips |
|---|---|---|
| **Frames** | Frame range string | `"1-100"`, `"1,5-10,47"`, `"47"` |
| **Chunk Size** | Frames per task | 5–10 is usually optimal |
| **Render Output Root** | Base path for frames | Must be within shared storage |
| **Priority** | Higher = renders first | Default is usually fine |

---

## 9. Supported Job Types

### Built-in Job Types

#### Simple Blender Render (Sequence)

For rendering animation sequences. Each task = one chunk of frames.

```
Job: frames 1-250
  Task 1: frames 1-5    → Worker 1
  Task 2: frames 6-10   → Worker 2
  Task 3: frames 11-15  → Worker 3
  ...
```

- Supports Cycles, EEVEE, Workbench
- Optional FFmpeg video creation (Intel Macs only — see gotchas)
- Fully configurable chunk size

#### Single Image Render (Tiled)

For rendering one image using multiple workers in parallel. Each worker renders a tile.

```
1920×1080 image, 64px tiles:
  Task 1: tile 0,0    → Worker 1
  Task 2: tile 64,0   → Worker 2
  ...
  Final task: compose tiles → Worker N
```

Limitations:
- Does **NOT** support Denoising nodes
- Only one Render Layers node (if using compositing)

### Custom Job Types (JavaScript)

Create `scripts/my_job.js` next to the manager executable:

```javascript
const JOB_TYPE = {
  label: "My Custom Render",
  settings: [
    { name: "frames", type: "string", label: "Frames", required: true, default: "1-100" },
    { name: "samples", type: "number", label: "Samples", default: 128 }
  ]
};

function compileJob(job) {
  const tasks = [];
  // Build tasks array from job.settings
  // Each task = { name, type, commands: [{name, parameters}] }
  return tasks;
}
```

Job type appears automatically in the Blender add-on after saving the file.

### Task Types Available to Workers

| Type | Purpose |
|---|---|
| `blender` | Blender rendering |
| `ffmpeg` | Video encoding/processing |
| `file-management` | Copy, move, cleanup files |
| `misc` | Custom shell commands |

---

## 10. Monitoring via Web Dashboard

Access: `http://manager.local:8080`

### Dashboard Sections

**Jobs Overview**
- All jobs with status badges (Active, Failed, Completed)
- Live progress bars — hover for frame count detail
- Batch operations: requeue failed tasks, cancel jobs
- Filter by status, sort by time/priority

**Workers Page**
- Connected workers with status (Idle, Active, Disabled, Asleep)
- Tag assignment, sleep schedule configuration
- Last seen timestamp for idle workers

**Task Details**
- Which worker processed each task
- Full task log output
- Re-queue individual failed tasks

### Real-Time Updates

Dashboard uses WebSocket (Socket.IO) — live updates with no refresh needed.

### Rendered Thumbnails

Requires ImageMagick `convert` on PATH. Shows latest rendered frame preview per job.

### API Access

Full REST API at `http://manager.local:8080/api/`

Use it to:
- Submit jobs programmatically
- Query job status from pipeline scripts
- Build custom monitoring tools
- Integrate with production tracking software

---

## 11. macOS-Specific Gotchas

### Apple Silicon: No FFmpeg in Official Builds

ARM64 (M1/M2/M3) Flamenco builds ship **without FFmpeg** — no trusted upstream ARM64 binary.

**Impact:** Cannot auto-create preview videos from frames on Apple Silicon.

**Workaround:**
```bash
brew install ffmpeg
# Then reference system FFmpeg in your custom job type scripts
```

### GPU Rendering Setup — Do This Before Starting Worker

```bash
# On each worker machine, BEFORE running flamenco-worker:
# 1. Open Blender interactively
open /Applications/Blender.app

# 2. Blender → Preferences → System → Cycles Render Devices
# 3. Enable Metal GPU
# 4. Quit Blender (prefs auto-save)

# 5. THEN start the worker
./flamenco-worker
```

**Never** add `--factory-startup` to `blender_args` — it resets GPU preferences.

Blender preferences live at:
```
~/Library/Application Support/Blender/<version>/config/userpref.blend
```

### SMB Mount Symlink Issues

Shaman requires symlink support on the share.

```bash
# Use mfsymlinks option
mount_smbfs -o mfsymlinks //user:pass@nas.local/share /Volumes/flamenco-storage
```

If using Samba server, add to `smb.conf`:
```ini
follow symlinks = yes
wide links = yes
unix extensions = no
```

### SMB Disconnects

SMB mounts can drop on macOS. Mitigations:
- Use Ethernet, not WiFi
- Configure NAS to send keepalives
- Use a dedicated Mac or NAS for storage (avoid desktop Macs as file servers)
- Consider NFS for better stability

### Blender Won't Quit After Render

Some add-ons prevent Blender from exiting cleanly. Flamenco marks the task as hanging and eventually times it out.

Debug:
```bash
# Test Blender exits cleanly on a worker
/Applications/Blender.app/Contents/MacOS/blender -b /path/to/scene.blend -f 1
# Should exit with code 0
```

If it hangs: disable add-ons one-by-one to find the culprit.

### Worker Can't Find Manager

1. Confirm Manager is running: `curl http://manager.local:8080/api/v1/ping`
2. Check firewall: System Settings → Network → Firewall
3. Disable auto-discovery and use explicit URL:
   ```yaml
   manager_url: "http://192.168.1.100:8080/"
   ```

### Chunk Size Tuning

| Chunk Size | Effect |
|---|---|
| 1 | Max parallelism, high task overhead |
| 5–10 | Good balance for most farms |
| 25–50 | Low overhead, less parallelism |

Start at chunk size 5 and tune based on render time per frame.

### Large Blend Files

Shaman deduplicates at the byte level, so unchanged assets won't re-upload. But first submission always uploads everything. Tips:
- Use external linked libraries where possible
- Store textures in a separate path on shared storage
- Use Blender's asset library system for large texture collections

---

## 12. Quick Command Reference

### Manager

```bash
# First-time setup wizard
./flamenco-manager -setup

# Run normally
./flamenco-manager

# Custom config path
./flamenco-manager -config /path/to/flamenco-manager.yaml

# Check version
./flamenco-manager -version
```

### Worker

```bash
# Run with auto-discovery
./flamenco-worker

# Run with custom config
./flamenco-worker -config /path/to/flamenco-worker.yaml

# Show help
./flamenco-worker -help
```

### Shared Storage

```bash
# Temporary mount
sudo mkdir -p /Volumes/flamenco-storage
mount_smbfs -o mfsymlinks //user:password@nas.local/flamenco /Volumes/flamenco-storage

# Unmount
umount /Volumes/flamenco-storage

# Test connectivity to Manager API
curl http://manager.local:8080/api/v1/ping

# Check Blender path works
/Applications/Blender.app/Contents/MacOS/blender --version
```

### Blender Add-on Connection Test

```bash
curl http://manager.local:8080/api/v1/jobs
```

Should return JSON job list (empty array `[]` if no jobs yet).

---

## 13. Official Resources

| Resource | URL |
|---|---|
| Official website | https://flamenco.blender.org/ |
| Downloads | https://flamenco.blender.org/download/ |
| Quickstart guide | https://flamenco.blender.org/usage/quickstart/ |
| Manager config docs | https://flamenco.blender.org/usage/manager-configuration/ |
| Worker config docs | https://flamenco.blender.org/usage/worker-configuration/ |
| Shared storage docs | https://flamenco.blender.org/usage/shared-storage/ |
| Shaman docs | https://flamenco.blender.org/usage/shared-storage/shaman/ |
| Job types docs | https://flamenco.blender.org/usage/job-types/ |
| Variables docs | https://flamenco.blender.org/usage/variables/ |
| FAQ | https://flamenco.blender.org/faq/ |
| GitHub repo | https://github.com/armadillica/flamenco |
| Blender Studio TD guide | https://studio.blender.org/tools/td-guide/flamenco_setup |
| REST API (local) | http://your-manager:8080/api/ |
| Blender Artists forum | https://blenderartists.org/ |

---

*Generated from research on 2026-04-02. Verify against official docs for latest Flamenco version changes.*
