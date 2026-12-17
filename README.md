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
- Images are built for ARM64 via **GitHub Actions** (GitHub-hosted runner with QEMU) on every push to `master`.  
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
| `GH_PAT` | GitHub Personal Access Token (Contents + Pull requests: read/write) used by the GitOps commit-back step to push updated image tags to `master`. Also stored as a **Dependabot secret** so the auto-merge workflow merges as you, which is what triggers `deploy.yml`. Also needs **Administration: read** so `external-checks.yml` can see whether the Pi runner is online |
| `HEALTHCHECKS_PING_KEY` | Healthchecks.io project ping key. `monitoring.yml` writes it to `/etc/default/hc-heartbeat` (root only) on the Pi for the heartbeat timer, and `external-checks.yml` uses it to report the site and runner checks |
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

Images are built on GitHub-hosted runners. The **Raspberry Pi** runs a **self-hosted ARM64 GitHub Actions runner full-time**, which handles the deploy steps that need access to the cluster and the Docker stack on the Pi.

### Workflow Overview

| Workflow | Trigger | Description |
|-----------|---------|--------------|
| **Build and Test** | Pull requests to `master` (once per commit) | Builds both images locally and runs the Trivy gate, so a PR with a fixable CRITICAL CVE fails before it can merge. Pushes nothing. |
| **Build, Push, and Deploy to Pi** | Push to `master` | Builds ARM64 images for backend and frontend on native ARM runners, tags them with the Git commit SHA and pushes to GHCR. A second job pins the new image tags in `k8s/` and commits back to `master`. Finally the Pi runner asks Argo CD to sync, confirms both Deployments run the new image tag, and smoke tests the new release end to end. App only, so it takes about a minute on the Pi. |
| **Platform** | Push to `master` touching `infra/**` or the k8s exporter manifests in `monitoring/`; Sundays 04:00 UTC; manual | Re-applies cluster setup on the Pi: GHCR pull secret, Argo CD and the `qr-app` Application, Velero (credentials, chart, schedules, metrics Service), cert-manager, MetalLB, Traefik config, cAdvisor and kube-state-metrics. The weekly run puts back anything that drifted. |
| **Monitoring** | Push to `master` touching `monitoring/**`, `docker-compose.yml` or `Caddyfile`; manual | Syncs `~/apps/devops-qr` on the Pi, writes Grafana secrets, runs `docker compose up -d`, restarts Prometheus/Alloy/Grafana and waits until each is ready, then reloads Caddy. |
| **Dependabot auto-merge** | Dependabot PRs | Approves Dependabot PRs and enables auto-merge using `GH_PAT`. Merges made with the default `GITHUB_TOKEN` do not trigger other workflows, so the PAT is what makes a Dependabot merge start a deploy. |
| **Terraform** | PR / merge to `master` | Runs `terraform plan` on PRs (posts result as a PR comment) and `terraform apply` on merge for any DNS changes. |
| **Velero Restore Test** | Mondays 02:30 UTC | Creates a test backup of a temporary namespace, verifies full restore integrity, then prunes old test backups (keeps 5). |
| **Velero Cleanup** | Sundays 03:10 UTC | Deletes old test backups to manage storage space efficiently. |

Dependabot checks GitHub Actions, pip, npm, Docker base images and the docker-compose monitoring images weekly (`.github/dependabot.yml`).

### Key Features
- ✅ **Full GitOps Deployment Flow** — Argo CD auto-syncs and self-heals the cluster from Git changes.  
- 🔁 **Zero-Downtime Rolling Updates** — Kubernetes manages rollout and rollback.  
- 🔒 **Immutable Builds** — Each build is tied to a unique commit SHA tag.  
- 🔄 **Self-Healing Cluster** — Argo CD restores drifted resources to match Git.  
- 💻 **ARM64 Images** — Images are cross-built for ARM64 on GitHub-hosted runners; the Pi runner deploys them.  
- 🤖 **Automated Dependency Updates** — Dependabot PRs that pass CI are auto-merged and deployed.  
- 🌍 **IaC DNS** — DNS changes reviewed via PR before being applied to Cloudflare.  
- 🛡️ **Container Security Scanning** — Trivy scans every image for fixable CRITICAL CVEs before push; the build is blocked if any are found.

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

**Prometheus** runs locally on the Pi and scrapes all cluster components via NodePort services and Docker targets, storing metrics locally in its own TSDB.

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

Alerts are delivered via **Discord** webhook. The Velero alert targets only the `schedule="daily-backup"` production metric and has a 5-minute grace period to avoid false positives from transient scrape gaps.

### Outside alerts (when the Pi itself is down)

Grafana runs on the Pi, so it can't tell you when the Pi is dead. [Healthchecks.io](https://healthchecks.io) (free plan) covers that and posts to Discord:

| Check (slug) | Who pings it | Alerts when |
|---|---|---|
| `pi-heartbeat` | systemd timer on the Pi (`pi/healthchecks/`), every 5 min | Pings stop: Pi crashed, lost power or lost internet |
| `qr-site` | `external-checks.yml` on GitHub's runners, every 15 min | `https://qr.blainweb.com` doesn't return 2xx/3xx after 3 tries |
| `pi-runner` | `external-checks.yml`, every 15 min | The self-hosted runner shows as offline in GitHub |

Healthchecks.io only notifies on a change of state, so an outage gives one "down" and one "up" message. Setup steps and what to do for each alert are in [docs/runbook.md](docs/runbook.md#outside-alerts-healthchecksio).

---

## 🌍 Hosting Architecture

```plaintext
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
│   ├── cAdvisor + Node Exporter (metrics collectors)
│   └── GitHub Actions Runner (Self-Hosted ARM64, always-on)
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
| **YAML duplicate-key crash loop** | A duplicate key in a Kubernetes manifest (`env:` block) was silently accepted by `kubectl apply` but caused the pod to enter a crash loop at runtime. | Traced via pod logs and `kubectl describe`; fixed the manifest. Lesson: validate manifests before they reach the cluster (adding `yamllint` to CI is a planned follow-up). |
| **GHCR token expiry / image pull failure** | The k3s image pull secret (`GHCR_READ_TOKEN`) expired, causing new pod deployments to fail with `ImagePullBackOff`. | Rotated the token in GitHub Secrets and re-ran the deploy workflow to re-provision the k3s pull secret. Documented token rotation as a recurring maintenance task. |
| **Alloy config parse failure (crash loop)** | A commented-out line intended to disconnect Alloy from a removed Grafana Cloud sink used `#`, which is invalid comment syntax in Alloy's config language (`//` is required). Alloy entered a continuous crash loop on startup. | Corrected the syntax and used an explicit `forward_to = []` to clearly mark the pipeline as intentionally disconnected pending local Loki setup. |
| **Deploy pipeline silently not syncing a config file** | `monitoring/alloy-config.alloy` was placed on the Pi manually during initial setup and was never wired into the `deploy.yml` sync steps — commits to this file in the repo had no effect on the running Pi, unlike `prometheus.yml`, which was correctly deploy-managed. | Traced by comparing the live file on the Pi against the repo post-merge. Added an explicit sync step for `alloy-config.alloy` to `deploy.yml`, matching the existing pattern used for `prometheus.yml`. |
| **Grafana admin lockout (recurring)** | The `GF_SECURITY_ADMIN_PASSWORD`/`GRAFANA_ADMIN_PASSWORD` environment variable is only applied by Grafana on first container initialization; once its internal database exists, later env var changes have no effect, causing drift between the stored secret and the actual running password. | Reset via `docker exec -it grafana grafana cli admin reset-admin-password <password>` (note: newer Grafana images use `grafana cli` as two words, not the older `grafana-cli` binary), then re-synced the GitHub secret to match. |
| **Argo CD admin login failure** | The Helm values used `argoAdminPassword` and `argoAdminPasswordMtime`, but chart 7.7.10 expects `argocdServerAdminPassword` and `argocdServerAdminPasswordMtime`; the invalid keys were ignored. A live reset also requires restarting the actual deployment, `argo-cd-argocd-server`. | Corrected the Helm keys, generated a bcrypt hash on the Pi, patched `argocd-secret`, restarted `argo-cd-argocd-server`, and recorded the recovery procedure in `docs/credentials.md`. |
| **CI blocked by a transitive CVE** | Trivy's CRITICAL gate failed every PR because of a vulnerable `cross-spawn` version pulled in indirectly by another npm package. | Bumped the lockfile to a patched `cross-spawn`, moved the frontend image to `node:24-bookworm-slim`, and switched the build to `npm ci` so the lockfile is what gets installed. |
| **Dependabot merges never deployed** | The auto-merge workflow merged with `GITHUB_TOKEN`. GitHub does not start other workflows from events made with that token, so `deploy.yml` never ran after Dependabot merges. | Enabled auto-merge with a fine-grained `GH_PAT`, stored as both an Actions and a Dependabot secret, so the merge counts as a normal push and triggers the deploy. |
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
| **CI/CD** | GitHub Actions (GitHub-hosted builds, self-hosted ARM64 Pi runner for deploys), Dependabot |
| **Monitoring** | Grafana, Prometheus, Loki (fully self-hosted) |
| **Log Shipping** | Grafana Alloy → local Loki |
| **Alerting** | Grafana Alerting → Discord |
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
- 📈 Production-grade observability, alerting, and monitoring — fully self-hosted, no external dependency.  
- 🌍 Infrastructure-as-Code DNS management via Terraform with full GitOps review flow.

---

## ✅ Current Status

- All services (Frontend, Backend, Grafana, Argo CD, Velero) are live and healthy.  
- Argo CD auto-syncs all new deployments from `master`.  
- Velero performs daily verified backups to Backblaze B2 with 7-day retention.  
- Grafana dashboards actively monitor cluster health with Discord alerting for 9 alert conditions.  
- Metrics and logs are fully self-hosted: Prometheus stores metrics locally, Loki (via Grafana Alloy) stores logs locally — no external cloud monitoring dependency.  
- The GitHub Actions deploy pipeline runs entirely on the **self-hosted ARM64 Pi runner**.  
- Terraform manages all DNS records for blainweb.com subdomains, with state stored in Backblaze B2.  
- Trivy scans every image build for fixable CRITICAL CVEs and blocks the build if any are found.  
- Dependabot updates are auto-merged and deployed without manual steps.  
- Liveness and readiness probes active on all deployments; Kubernetes auto-restarts unhealthy pods and withholds traffic until they pass.  
- Pi nodes run **Ubuntu Server (headless)** with SSH hardened to key-based auth only; password authentication disabled.
