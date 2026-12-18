# 🧠 k8s-gitops-platform-project

This project is a **fully self-hosted DevOps environment** running entirely on a **Raspberry Pi cluster**.  
It demonstrates **end-to-end automation** — from code commit to build, deployment, monitoring, and disaster recovery — all managed via **GitHub Actions**, **Argo CD**, **Docker**, **Kubernetes (k3s)**, and **Terraform**.

---

## 🌐 Hosted Services

All services run under the **\*.blainweb.com** domain, routed through a **Cloudflare Tunnel** to the Raspberry Pi.

| Service | Description | Stack |
|----------|--------------|--------|
| **QR Code App** | Users submit URLs to generate QR codes, stored on a persistent volume in the cluster. | Frontend: Next.js / Backend: FastAPI |
| **CV / Portfolio Website** | Personal website showcasing projects and experience. | React / Static Hosting |
| **Grafana Dashboards** | Cluster and workload observability with real-time metrics, logs, and alerting — fully self-hosted. | Grafana + Prometheus + Loki + Alloy |
| **Velero Backups** | Automated cluster backups and recovery validation. | Velero + Backblaze B2 |
| **Argo CD** | GitOps-based continuous delivery that syncs GitHub changes to Kubernetes. | Argo CD + Helm |
| **Cloudflare Tunnel** | Secure tunnel routing all subdomains to the Pi without exposing ports. | cloudflared |
| **DNS Management** | DNS records for all subdomains managed as code. | Terraform + Cloudflare |

---

## ⚙️ Application Overview

### 🖥️ Frontend (Next.js)
- Built with **Next.js** and **TypeScript**.  
- Provides a sleek interface for generating and retrieving QR codes.  
- Runs on **Port 3000**, served through **Caddy → Traefik → k3s**.

### 🧩 Backend (FastAPI)
- Developed using **Python** and **FastAPI**.  
- Handles incoming URLs and generates QR codes.  
- Saves generated images to a local **PersistentVolume** (`qrs-pvc`, mounted at `/data/qrs`) and serves them at `/qrs/<file>.png`.  
- Runs on **Port 8000**, accessible via internal Kubernetes services.

---

## 🐳 Containerization & Deployment

- Both frontend and backend have independent **Dockerfiles**.  
- Images are built natively for ARM64 via **GitHub Actions** on GitHub's `ubuntu-24.04-arm` runners (backend and frontend in parallel, with a BuildKit layer cache) on every push to `master`.  
- Versioned images are pushed to **GitHub Container Registry (GHCR)**.  
- Deployments are managed by **Argo CD** via Kubernetes manifests.  
- Each deployment uses `revisionHistoryLimit: 2` to retain only two previous rollouts for clean rollback capability.  
- Both deployments include **liveness and readiness probes** — Kubernetes only routes traffic to healthy pods and restarts unresponsive ones automatically.

---

## 🔐 Secrets Management

All sensitive credentials are stored securely in **GitHub Actions Secrets**.

| Secret | Description |
|---------|-------------|
| `B2_KEY_ID` | Backblaze B2 Key ID (app storage) |
| `B2_APP_KEY` | Backblaze B2 Application Key (app storage) |
| `B2_ACCESS_KEY_ID` | Backblaze B2 Key ID (Terraform state bucket) |
| `B2_SECRET_ACCESS_KEY` | Backblaze B2 Secret (Terraform state bucket) |
| `S3_BUCKET_NAME` | S3-compatible bucket name |
| `API_KEY` | Internal API key for FastAPI |
| `KUBE_CONFIG` | Encoded kubeconfig for Raspberry Pi cluster access |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API token with DNS edit permissions |
| `CLOUDFLARE_ZONE_ID` | Cloudflare Zone ID for blainweb.com |
| `GHCR_READ_TOKEN` | Read-only GHCR token (`read:packages`) used as the k3s image pull secret for private container images. `platform.yml` rebuilds the `ghcr-creds` secret in namespace `qr` from this value (on infra changes and weekly), so when the token is rotated this Actions secret must be updated too, or the next Platform run puts the old token back. Current token expires around Dec 2027 |
| `GH_PAT` | GitHub Personal Access Token (Contents + Pull requests: read/write) used by the GitOps commit-back step to push updated image tags to `master`. Also stored as a **Dependabot secret** so the auto-merge workflow merges as you, which is what triggers `deploy.yml`. Also has **Administration: read** so the manual `external-checks.yml` can see whether the Pi runner is online |
| `HEALTHCHECKS_PING_KEY` | Healthchecks.io project ping key. `monitoring.yml` writes it to `/etc/default/hc-heartbeat` (root only) on the Pi for the heartbeat timer, and the manual `external-checks.yml` uses it too |
| `GRAFANA_ADMIN_PASSWORD` | Admin password for the local Grafana instance |
| `DISCORD_WEBHOOK_URL` | Discord webhook URL for Grafana alert notifications. `monitoring.yml` writes it into the untracked `grafana.env` on the Pi, and `contactpoints.yaml` reads it as `$DISCORD_WEBHOOK_URL` |
| `PI_SSH_KEY` | Private SSH key for GitHub Actions → Raspberry Pi connections |
| `PI_SSH_HOST` | Hostname/IP of the Raspberry Pi |
| `PI_SSH_USER` | SSH username for Pi connections |

Secrets are injected during CI/CD to:  
- Authenticate with **Backblaze B2**.  
- Deploy applications to the Pi's Kubernetes cluster.  
- Manage DNS records via **Terraform + Cloudflare**.  
- Pull private images from GHCR into k3s.  
- Configure runtime environment variables securely (never exposed in code).

---

## 🔁 CI/CD Pipeline (GitHub Actions)

Images are built on GitHub-hosted runners. The **Raspberry Pi** runs a **self-hosted ARM64 GitHub Actions runner full-time** (a systemd service), which handles only the steps that need access to the cluster and the Docker stack on the Pi.

### What happens when a PR merges

```plaintext
PR opened ──► Build and Test (build-and-scan: build both images + Trivy gate)
          ──► Lint YAML (yamllint + kubeconform)
                 │  required check on master, branch must be up to date
                 ▼
merge to master ──► Build, Push, and Deploy to Pi
                      1. build-and-push   native ARM64 matrix (backend ‖ frontend), gha cache → GHCR :<sha>
                      2. gitops-update    pin :<sha> in k8s/*.yaml, commit back to master
                      3. deploy (Pi)      refresh Argo CD, wait until both Deployments run :<sha>,
                                          then smoke test the new release (Caddy → Traefik → k3s)
```

Changes to `infra/**` or `monitoring/**` start their own **Platform** or **Monitoring** workflow instead, so an app release never re-applies the whole Pi setup. Each Pi workflow has its own concurrency group with `cancel-in-progress: false`, so a newer push queues behind a running deploy instead of killing it halfway.

The **Protect Master** ruleset requires the `build-and-scan` check and an up-to-date branch before anything (including Dependabot) can merge.

### Workflow Overview

| Workflow | Trigger | Description |
|-----------|---------|--------------|
| **Build and Test** | Pull requests to `master` (once per commit, older runs cancelled); pushes to `master`; Mondays 06:00 UTC; manual | Job `build-and-scan` builds both images locally and runs the Trivy gate, so a PR with a fixable CRITICAL CVE fails before it can merge. Also uploads Trivy SARIF reports to the repo's **Security** tab (the `master` and weekly runs keep those alerts current). Pushes nothing. |
| **Lint YAML** | Pull requests to `master`; pushes to `master`; manual | Job `yamllint` checks every YAML file (syntax, duplicate keys, indentation; rules in `.yamllint`, long lines are warnings only). Job `kubeconform` validates the Kubernetes manifests in `k8s/`, `infra/` and `monitoring/` against the Kubernetes schemas, plus the community CRDs-catalog for HelmChart, Application, ClusterIssuer, MetalLB, Velero and Traefik objects, in strict mode so unknown fields fail. Run locally: `yamllint .` |
| **Build, Push, and Deploy to Pi** | Push to `master` | Builds ARM64 images for backend and frontend on native ARM runners, tags them with the Git commit SHA and pushes to GHCR. A second job pins the new image tags in `k8s/` and commits back to `master`. Finally the Pi runner asks Argo CD to sync, confirms both Deployments run the new image tag, and smoke tests the new release end to end. Usually 1 to 2 minutes in total, with about 20 to 40 seconds on the Pi. |
| **Platform** | Push to `master` touching `infra/**` or the k8s exporter manifests in `monitoring/`; Sundays 04:00 UTC; manual | Re-applies cluster setup on the Pi: GHCR pull secret, Argo CD and the `qr-app` Application, Velero (credentials, chart, schedules, metrics Service), cert-manager, MetalLB, Traefik config, cAdvisor and kube-state-metrics. The weekly run puts back anything that drifted. |
| **Monitoring** | Push to `master` touching `monitoring/**`, `docker-compose.yml`, `Caddyfile` or `pi/**`; manual | Syncs `~/apps/devops-qr` on the Pi, writes `grafana.env` from secrets (Grafana admin password, Discord webhook), installs the Healthchecks.io heartbeat timer and crash logging (persistent journal, under-voltage check), runs `docker compose up -d`, validates `prometheus.yml` with `promtool` and hot-reloads it (`/-/reload`, no scrape gap), restarts Alloy and Grafana and waits until each is ready, then reloads Caddy. |
| **Dependabot auto-merge** | Dependabot PRs | Approves Dependabot PRs and enables auto-merge using `GH_PAT`. Merges made with the default `GITHUB_TOKEN` do not trigger other workflows, so the PAT is what makes a Dependabot merge start a deploy. |
| **Dependabot rebase queue** | Push to `master`; after each deploy or Build and Test run; hourly; manual | Because `master` must be up to date to merge, a batch of Dependabot PRs gets stuck "behind" after the first one merges. This updates the oldest behind PR (the "Update branch" button, via the API), waits for it to merge, then moves to the next, so a weekly batch drains with no clicks. |
| **External checks** | Every 15 minutes; manual | Runs on GitHub's runners, outside the Pi: checks `https://qr.blainweb.com` and whether the Pi runner is online, and reports both to Healthchecks.io (see [Outside alerts](#outside-alerts-when-the-pi-itself-is-down)). |
| **Terraform** | PR / merge to `master` | Runs `terraform plan` on PRs (posts result as a PR comment) and `terraform apply` on merge for any DNS changes. |
| **Velero Restore Test** | Mondays 02:30 UTC | Creates a test backup of a temporary namespace, verifies full restore integrity, then prunes old test backups (keeps 5). |
| **Velero Cleanup** | Sundays 03:10 UTC | Deletes old test backups to manage storage space efficiently. |
| **Claude Code / Claude Code Review** | PRs and `@claude` mentions | AI code review on pull requests. |

Dependabot checks GitHub Actions, pip, npm, Docker base images and the docker-compose monitoring images weekly (`.github/dependabot.yml`).

### Key Features
- ✅ **Full GitOps Deployment Flow** — Argo CD auto-syncs and self-heals the cluster from Git changes.  
- 🔁 **Zero-Downtime Rolling Updates** — Kubernetes manages rollout and rollback.  
- 🔒 **Immutable Builds** — Each build is tied to a unique commit SHA tag.  
- 🔄 **Self-Healing Cluster** — Argo CD restores drifted resources to match Git.  
- 💻 **ARM64 Images** — Images are built natively on GitHub's ARM64 runners (no QEMU emulation) with a layer cache; the Pi runner only deploys them.  
- ✔️ **Verified Releases** — A deploy only passes once Argo CD reports the new commit SHA on both Deployments and the end-to-end smoke test succeeds.  
- 🤖 **Automated Dependency Updates** — Dependabot PRs that pass the required `build-and-scan` check are auto-merged one at a time by the rebase queue, and each merge is deployed.  
- 🌍 **IaC DNS** — DNS changes reviewed via PR before being applied to Cloudflare.  
- 🛡️ **Container Security Scanning** — Trivy scans both images on every PR; a fixable CRITICAL CVE fails the required check and blocks the merge. Full reports appear in the GitHub **Security** tab.

### Pipeline improvements (Dec 2026)

A review of the pipeline's timings found slow emulated builds, duplicate CI runs, and a deploy that verified the old release instead of the new one. Fixed over PRs #401 to #415:

| | Before | After |
|---|---|---|
| Deploy run (merge → verified live) | 7 to 9.5 min (9m39s baseline) | about 1.5 min for app code, about 2 min for dependency changes |
| Image build | 6m43s (QEMU, backend then frontend) | 20 to 70s (native ARM64, in parallel, cached) |
| Pi deploy job | 1m43s (re-applied all platform + monitoring setup) | 20 to 40s (app only) |
| CI per PR commit | 2 runs (push + PR), about 6m50s of runner time, plus unused Docker Hub pushes | 1 run, about 3 min, nothing pushed |
| Smoke test | checked the *previous* release | waits for the new SHA, then tests it |
| Dependabot batch | PRs stuck "behind" until clicked by hand | queue merges them one by one, about 7 min each |
| Pi outage alerting | none (Grafana runs on the Pi) | Healthchecks.io heartbeat, site and runner checks |

---

## 🚀 GitOps with Argo CD

Argo CD continuously monitors the Git repository and ensures the live cluster state matches the configuration in Git.

### Features
- **Real-time Sync:** Watches the `master` branch and auto-applies changes.  
- **Self-Heal:** Detects and reverts manual changes to cluster resources.  
- **Pruning:** Cleans up old resources automatically.  
- **Visual Management:** View deployments via the **Argo CD UI** → [argocd.blainweb.com](https://argocd.blainweb.com).  
- Integrated with **Caddy + Traefik** for HTTPS ingress and Let's Encrypt certificates.

### Configuration

| Property | Value |
|-----------|--------|
| **Namespace** | `argocd` |
| **Repository** | `k8s-gitops-platform` |
| **Sync Policy** | Auto-sync, self-heal, prune |
| **App Namespace** | `qr` |
| **Managed Path** | `k8s/` |

---

## 🌐 DNS Management (Terraform + Cloudflare)

DNS records for all subdomains are managed as Infrastructure-as-Code using Terraform, defined in the `terraform/` directory.

- Changes go through a **PR → plan comment → merge → auto-apply** flow
- State is stored remotely in **Backblaze B2** (`terraform-state-blain` bucket)
- All subdomains route through the **Cloudflare Tunnel (qr-pi)** via proxied CNAME records

| Subdomain | Type | Target |
|-----------|------|--------|
| `qr.blainweb.com` | CNAME | Cloudflare Tunnel |
| `cv.blainweb.com` | CNAME | Cloudflare Tunnel |
| `grafana.blainweb.com` | CNAME | Cloudflare Tunnel |

---

## ☁️ Backups & Disaster Recovery (Velero + Backblaze B2)

Velero automatically backs up all cluster resources and persistent volumes to **Backblaze B2**.

### Production Backup Configuration

| Setting | Value |
|----------|--------|
| **Provider** | `aws` (S3-compatible) |
| **Bucket** | `velero-blain-backups` |
| **Endpoint** | `https://s3.eu-central-003.backblazeb2.com` |
| **Schedule** | Daily at 03:00 UTC (`infra/velero/schedule-daily.yaml`) |
| **Namespaces** | `qr`, `kube-system` |
| **Retention (TTL)** | 168 hours (7 days) |

### Validation & Cleanup
- **Restore Test** (Mondays 02:30 UTC): `scripts/velero-restore-test.sh` creates a fresh backup of a throwaway namespace, performs a full restore, and verifies data integrity. This is independent of the production daily backup.
- **Cleanup** (Sundays 03:10 UTC): `scripts/velero-cleanup.sh` removes old test backups, retaining the 5 most recent.
- **Fail-Soft Mode:** If Backblaze rate limits are hit, the restore test skips gracefully without failing the pipeline.

### Metrics
Velero exposes metrics on port `8085`, scraped by Prometheus via NodePort `31085`. The metrics service selector targets only the Velero server pod (`name: velero`) to avoid routing to the node-agent, which does not expose backup metrics.

---

## 📊 Monitoring & Observability

### Metrics Pipeline

**Prometheus** runs locally on the Pi and scrapes all cluster components via NodePort services and Docker targets, storing metrics locally in its own TSDB. The `monitoring/` folder is mounted into the container, so the Monitoring workflow checks a changed `prometheus.yml` with `promtool` and hot-reloads it without a restart.

### Log Pipeline

**Grafana Alloy** runs on the Pi and ships logs to a local **Loki** instance — journal logs (via systemd-journald) and Docker container logs (tailed from /var/lib/docker/containers/*/*.log), both filtered with a 24h drop rule to avoid ingesting historical backlog. Alloy pushes to Loki via loki.write, targeting http://loki:3100 over the internal Docker network — no authentication required.

### Dashboards & Access

- CPU, memory, and disk usage  
- Pod health and container uptime  
- Velero backup status and last successful timestamp  

Access via: **[grafana.blainweb.com](https://grafana.blainweb.com)** *(secured access only)* — dashboards query local Prometheus and Loki as data sources.

### Prometheus Scrape Targets

The following targets are scraped locally.

| Job | Target | Description |
|-----|--------|-------------|
| `prometheus` | `prometheus:9090` | Prometheus self-metrics |
| `node-exporter` | `node-exporter:9100` | Pi host CPU, memory, disk |
| `cadvisor` | `cadvisor:8080` | Docker container metrics |
| `kube-state-metrics` | `host.docker.internal:30090` | Kubernetes object state |
| `cadvisor-k8s` | `host.docker.internal:31090` | Kubernetes pod/container metrics |
| `velero` | `host.docker.internal:31085` | Velero backup metrics |

### Grafana Alert Rules

Alert rules are provisioned from `monitoring/grafana-provisioning/alerting/rules.yaml` and evaluated every minute.

| Alert | Condition | Severity |
|-------|-----------|----------|
| **Pod Crash Looping** | Container restarts > 3 in 15 minutes | Critical |
| **Node CPU High** | CPU usage > 80% for 5 minutes | Warning |
| **Node Memory High** | Memory usage > 85% for 5 minutes | Warning |
| **Node Disk Usage High** | Disk usage > 80% for 5 minutes | Warning |
| **Deployment Has No Ready Pods** | Available replicas < 1 for 5 minutes | Critical |
| **Velero Backup Not Completing** | `daily-backup` schedule not succeeded in 25+ hours | Warning |
| **PersistentVolume Almost Full** | PV usage > 85% for 5 minutes | Warning |
| **Pod OOMKilled** | Container terminated with OOMKilled reason | Warning |
| **Monitoring Stack Down** | Prometheus or kube-state-metrics unreachable for 2 minutes | Critical |
| **Pi Under-Voltage** | `vcgencmd get_throttled` reports under-voltage since boot | Critical |
| **Pi Throttle Check Not Running** | Under-voltage flags not updated for 5 minutes | Warning |
| **Pi CPU Temperature High** | CPU > 75°C for 5 minutes | Warning |
| **Pi Kernel OOM Kill** | Kernel OOM killer ran in the last 10 minutes | Warning |
| **Pi Swap Usage High** | Swap > 50% for 10 minutes | Warning |
| **Pi Kernel Errors In Logs** | Kernel logged disk (NVMe/SD), PCIe, filesystem or hang errors (Loki query) | Critical |

Alerts are delivered via **Discord** webhook. `contactpoints.yaml` reads the URL as `$DISCORD_WEBHOOK_URL` from `grafana.env`, so the secret is never written into a tracked file. The Velero alert targets only the `schedule="daily-backup"` production metric and has a 5-minute grace period to avoid false positives from transient scrape gaps.

### Outside alerts (when the Pi itself is down)

Grafana runs on the Pi, so it can't tell you when the Pi is dead. [Healthchecks.io](https://healthchecks.io) (free plan) covers that and posts to Discord:

| Check (slug) | Who pings it | Alerts when |
|---|---|---|
| `pi-heartbeat` | systemd timer on the Pi (`pi/healthchecks/`), every 5 min | Pings stop: Pi crashed, lost power or lost internet |
| `qr-site` | same timer, every 5 min | `https://qr.blainweb.com` doesn't return 2xx/3xx after 3 tries, or pings stop |
| `pi-runner` | same timer, every 5 min | The runner process isn't running on the Pi, or pings stop |

The checks run on the Pi, but they still catch a dead Pi: Healthchecks.io alerts when a check's pings stop arriving. (A GitHub scheduled workflow was tried first, but GitHub ran it hours late, which caused false alerts. `external-checks.yml` is now manual only.)

Healthchecks.io only notifies on a change of state, so an outage gives one "down" and one "up" message. Setup steps and what to do for each alert are in [docs/runbook.md](docs/runbook.md#outside-alerts-healthchecksio).

### Crash logging

The Pi's systemd journal is kept on disk (`pi/crash-logging/`), so logs and kernel messages from before a crash survive the reboot (`journalctl -b -1`). Alloy also ships the journal to Loki with `unit`, `transport`, `priority` and `boot_id` labels, and a 30s timer exports the Pi's under-voltage/throttle flags to node-exporter for the Pi alerts above. After a crash, follow [docs/pi-crash-checklist.md](docs/pi-crash-checklist.md).

---

## 🌍 Hosting Architecture

```plaintext
[GitHub]
├── Actions on GitHub's runners: CI + Trivy, native ARM64 image builds, Dependabot queue, external checks
└── GHCR (private images, tagged with the commit SHA)

[Healthchecks.io]  ← heartbeat from the Pi + site/runner checks from GitHub → Discord

[Cloudflare Edge]
├── Proxied CNAME records managed by Terraform
└── Tunnel (qr-pi) → cloudflared on Pi → Caddy (port 80)

[Raspberry Pi Cluster]
├── k3s / Kubernetes
│   ├── FastAPI Pod (qr-backend)
│   ├── Next.js Pod (qr-frontend)
│   ├── Velero Server + Node Agent
│   ├── Argo CD (GitOps controller)
│   └── Traefik Ingress Controller
│
├── Docker
│   ├── Caddy (reverse proxy)
│   ├── Grafana + Prometheus + Loki (fully local monitoring stack)
│   ├── Grafana Alloy (log collector → local Loki)
│   └── cAdvisor + Node Exporter (metrics collectors)
│
├── systemd
│   ├── GitHub Actions Runner (Self-Hosted ARM64, always-on)
│   └── hc-heartbeat.timer (pings Healthchecks.io every 5 min)
│
└── Persistent Volumes → Backblaze B2 (via Velero)
```

---

## 🔒 Linux & SSH Hardening

The Raspberry Pi nodes run **Ubuntu Server (headless)**, migrated from the default desktop image to reduce attack surface and resource overhead. SSH access is hardened with the following controls:

- **Key-based authentication only** — password authentication is disabled in `sshd_config`.
- **SSH keys managed via GitHub Actions Secrets** (`PI_SSH_KEY`, `PI_SSH_HOST`, `PI_SSH_USER`) — the runner authenticates non-interactively during CI/CD without any stored plain-text credentials.
- The Pi accepts no inbound public internet connections — all external traffic enters via the **Cloudflare Tunnel**, and SSH is only reachable on the local network.

Full migration notes are documented in [`docs/ssh-hardening-headless.md`](docs/ssh-hardening-headless.md).

---

## 🛠️ Incidents & Lessons Learned

Real operational issues encountered and resolved — included here because they demonstrate the kind of hands-on debugging that production systems require.

| Incident | Root Cause | Fix |
|----------|------------|-----|
| **Prometheus cardinality overage** | High-cardinality labels (per-request label dimensions) caused metric series to spike, exceeding Grafana Cloud's free-tier limit. | Identified offending jobs via the Grafana Cloud usage dashboard, dropped high-cardinality labels using `metric_relabel_configs`, and added a `sample_limit` guard in the scrape config. |
| **YAML duplicate-key crash loop** | A duplicate key in a Kubernetes manifest (`env:` block) was silently accepted by `kubectl apply` but caused the pod to enter a crash loop at runtime. | Traced via pod logs and `kubectl describe`; fixed the manifest. Lesson: validate manifests before they reach the cluster (now done: the **Lint YAML** workflow runs `yamllint` and `kubeconform` on every PR). |
| **GHCR token expiry / image pull failure** | The k3s image pull secret (`GHCR_READ_TOKEN`) expired, causing new pod deployments to fail with `ImagePullBackOff`. | Rotated the token in GitHub Secrets and re-ran the deploy workflow to re-provision the k3s pull secret. Documented token rotation as a recurring maintenance task. |
| **Alloy config parse failure (crash loop)** | A commented-out line intended to disconnect Alloy from a removed Grafana Cloud sink used `#`, which is invalid comment syntax in Alloy's config language (`//` is required). Alloy entered a continuous crash loop on startup. | Corrected the syntax and used an explicit `forward_to = []` to clearly mark the pipeline as intentionally disconnected pending local Loki setup. |
| **Deploy pipeline silently not syncing a config file** | `monitoring/alloy-config.alloy` was placed on the Pi manually during initial setup and was never wired into the `deploy.yml` sync steps — commits to this file in the repo had no effect on the running Pi, unlike `prometheus.yml`, which was correctly deploy-managed. | Traced by comparing the live file on the Pi against the repo post-merge. Added an explicit sync step for `alloy-config.alloy` to `deploy.yml`, matching the existing pattern used for `prometheus.yml`. |
| **Grafana admin lockout (recurring)** | The `GF_SECURITY_ADMIN_PASSWORD`/`GRAFANA_ADMIN_PASSWORD` environment variable is only applied by Grafana on first container initialization; once its internal database exists, later env var changes have no effect, causing drift between the stored secret and the actual running password. | Reset via `docker exec -it grafana grafana cli admin reset-admin-password <password>` (note: newer Grafana images use `grafana cli` as two words, not the older `grafana-cli` binary), then re-synced the GitHub secret to match. |
| **Argo CD admin login failure** | The Helm values used `argoAdminPassword` and `argoAdminPasswordMtime`, but chart 7.7.10 expects `argocdServerAdminPassword` and `argocdServerAdminPasswordMtime`; the invalid keys were ignored. A live reset also requires restarting the actual deployment, `argo-cd-argocd-server`. | Corrected the Helm keys, generated a bcrypt hash on the Pi, patched `argocd-secret`, restarted `argo-cd-argocd-server`, and recorded the recovery procedure in `docs/credentials.md`. |
| **CI blocked by a transitive CVE** | Trivy's CRITICAL gate failed every PR because of a vulnerable `cross-spawn` version pulled in indirectly by another npm package. | Bumped the lockfile to a patched `cross-spawn`, moved the frontend image to `node:24-bookworm-slim`, and switched the build to `npm ci` so the lockfile is what gets installed. |
| **Dependabot merges never deployed** | The auto-merge workflow merged with `GITHUB_TOKEN`. GitHub does not start other workflows from events made with that token, so `deploy.yml` never ran after Dependabot merges. | Enabled auto-merge with a fine-grained `GH_PAT`, stored as both an Actions and a Dependabot secret, so the merge counts as a normal push and triggers the deploy. |
| **Deploy smoke test checked the old release** | The Pi deploy job ran before the job that pinned the new image tags, so Argo CD was still serving the previous release when the smoke test ran. The new release went live a few minutes later, unverified. | Reordered the jobs (build → pin → deploy). The Pi job now asks Argo CD to refresh and waits until both Deployments run the new commit SHA before smoke testing. |
| **Dependabot PRs stuck "behind" master** | The branch ruleset requires PRs to be up to date. After one Dependabot PR merged, the rest of the batch fell behind, and GitHub auto-merge never updates a branch by itself. `@dependabot rebase` comments were sometimes ignored, and the deploy's own image-pin commit put PRs behind again. | Added a queue workflow that updates the oldest behind PR through the update-branch API after each push, deploy and CI run. Lesson: a commit message containing the skip-CI marker also skips required checks, so keep it out of normal commits. |
| **Alerts silently not reaching Discord** | The Discord webhook had been deleted on the Discord side (404 "Unknown Webhook"), and the URL was `sed`-ed into a tracked file that other workflows' `git reset` kept undoing. | Created a new webhook, moved it to `grafana.env` with Grafana env interpolation, and confirmed with Grafana's contact point **Test** button. |
| **Leftover pre-k3s containers on the Pi** | Old docker-compose QR frontend/backend containers from before the k3s migration had `restart: unless-stopped` and kept running alongside the k3s pods, unnoticed. | Found while rotating the GHCR token, stopped and removed them, and confirmed the site was still served by k3s. Lesson: decommission old deployments fully, not just replace them. |

---

## 🧩 Tech Stack Summary

| Category | Technology |
|-----------|-------------|
| **Frontend** | Next.js (React, TypeScript) |
| **Backend** | FastAPI (Python) |
| **Storage** | k3s PersistentVolume (QR images), Backblaze B2 (backups, Terraform state) |
| **Orchestration** | Kubernetes (k3s) |
| **Continuous Delivery** | Argo CD (GitOps) |
| **CI/CD** | GitHub Actions (native ARM64 GitHub-hosted builds, self-hosted ARM64 Pi runner for deploys), Dependabot, Trivy |
| **Monitoring** | Grafana, Prometheus, Loki (fully self-hosted) |
| **Log Shipping** | Grafana Alloy → local Loki |
| **Alerting** | Grafana Alerting → Discord; Healthchecks.io → Discord for Pi/site/runner outages |
| **Backups** | Velero |
| **Reverse Proxy** | Caddy → Traefik |
| **DNS / Tunneling** | Cloudflare Tunnel, Terraform |
| **IaC State** | Backblaze B2 |
| **Hosting** | Raspberry Pi (ARM64, Ubuntu Server) |
| **Domain** | blainweb.com |

---

## 🎯 Project Goals

This project demonstrates:

- ✅ End-to-end DevOps automation from commit to live deployment.  
- 🧩 Full GitOps workflow with Argo CD.  
- 🧠 Self-hosted CI/CD, monitoring, and recovery on ARM hardware.  
- 🔐 Secure secrets and image management with GitHub + GHCR.  
- 💾 Real-world disaster recovery using Velero and Backblaze B2.  
- 📈 Production-grade observability, alerting, and monitoring — self-hosted, with an outside check that still alerts when the Pi is down.  
- 🌍 Infrastructure-as-Code DNS management via Terraform with full GitOps review flow.

---

## ✅ Current Status

- All services (Frontend, Backend, Grafana, Argo CD, Velero) are live and healthy.  
- Argo CD auto-syncs all new deployments from `master`.  
- Velero performs daily verified backups to Backblaze B2 with 7-day retention.  
- Grafana dashboards actively monitor cluster health with Discord alerting for 9 alert conditions.  
- Metrics and logs are fully self-hosted: Prometheus stores metrics locally, Loki (via Grafana Alloy) stores logs locally — no external cloud monitoring dependency.  
- Images are built on GitHub's native ARM64 runners; the **self-hosted ARM64 Pi runner** deploys them, and a deploy only passes once the new release is live and smoke tested.  
- Terraform manages all DNS records for blainweb.com subdomains, with state stored in Backblaze B2.  
- Trivy scans every PR for fixable CRITICAL CVEs as a required check, with reports in the Security tab.  
- Dependabot updates are auto-merged one at a time and deployed without manual steps.  
- Healthchecks.io alerts Discord if the Pi, the site or the Pi runner goes down.  
- Liveness and readiness probes active on all deployments; Kubernetes auto-restarts unhealthy pods and withholds traffic until they pass.  
- Pi nodes run **Ubuntu Server (headless)** with SSH hardened to key-based auth only; password authentication disabled.
