# Alerting Runbook

This document covers all 21 Grafana alerts, the outside alerts from Healthchecks.io, and common pipeline failures. For each: what it means, what to check, and how to fix it.

---

## 1. Pod Crash Looping

**What it means:** A pod has restarted more than 3 times in 15 minutes. The container is starting, crashing, and being restarted repeatedly by Kubernetes.

**What to check:**
```bash
kubectl get pods -A | grep -v Running
kubectl logs <pod-name> -n <namespace> --previous
kubectl describe pod <pod-name> -n <namespace>
```

**How to fix:**
- Check the previous logs — the exit reason is almost always there
- If it's a config error (bad env var, missing secret), fix the deployment manifest
- If it's an application crash, check the app logs for stack traces
- If it just started after a deploy, roll back: `kubectl rollout undo deployment/<name> -n <namespace>`

---

## 2. Node CPU High

**What it means:** CPU usage has been above 80% for more than 5 minutes. On a Pi this can cause slowdowns and cascading pod failures.

**What to check:**
```bash
kubectl top nodes
kubectl top pods -A --sort-by=cpu
```

**How to fix:**
- Identify the top CPU consumer from `kubectl top pods`
- If it's a runaway pod, restart it: `kubectl rollout restart deployment/<name> -n <namespace>`
- If it's sustained load, consider adding CPU limits to the deployment manifest
- Check if a CronJob or batch task triggered the spike — it may resolve on its own

---

## 3. Node Memory High

**What it means:** Memory usage has been above 85% for more than 5 minutes. At this level the kernel may start OOM-killing processes.

**What to check:**
```bash
kubectl top nodes
kubectl top pods -A --sort-by=memory
free -h  # run on the Pi directly
```

**How to fix:**
- Identify the top memory consumer from `kubectl top pods`
- Restart the offending pod if it appears to be leaking memory
- If memory is genuinely exhausted, consider reducing replica counts or tightening memory limits on non-critical workloads
- Check for OOMKilled events: `kubectl get events -A | grep OOMKill`

---

## 4. Node Disk Usage High

**What it means:** The root filesystem on the Pi is above 80% full. Kubernetes will start evicting pods if disk hits 85–90%.

**What to check:**
```bash
df -h  # run on the Pi directly
du -sh /var/log/* | sort -h
kubectl get pods -A  # check for evicted pods
```

**How to fix:**
- Clear old container images: `sudo crictl rmi --prune` or `sudo docker system prune -a` depending on runtime
- Check `/var/log` for large log files and rotate or delete old ones
- Check Velero backup storage if it's writing locally
- If a PV is the culprit, see the PersistentVolume Almost Full runbook entry below

---

## 5. Deployment Has No Ready Pods

**What it means:** A deployment outside of `kube-system` has had zero available replicas for more than 5 minutes. The service is completely down.

**What to check:**
```bash
kubectl get deployments -A | grep -v kube-system
kubectl describe deployment <name> -n <namespace>
kubectl get pods -n <namespace>
kubectl get events -n <namespace> --sort-by='.lastTimestamp'
```

**How to fix:**
- Check events for ImagePullBackOff (bad image tag), Pending (resource pressure), or CrashLoopBackOff
- If ImagePullBackOff: verify the image tag exists in the registry and the GitOps pipeline deployed the correct SHA
- If Pending: check node resources with `kubectl top nodes` — the Pi may be under pressure
- If CrashLoopBackOff: follow the Pod Crash Looping runbook above

---

## 6. Velero Backup Not Completing

**What it means:** No successful Velero backup has completed in over 25 hours. Your cluster state is not being backed up.

**What to check:**
```bash
velero backup get
velero backup describe <latest-backup-name>
velero backup logs <latest-backup-name>
kubectl get pods -n velero
```

**How to fix:**
- Check backup logs for storage errors (S3/Backblaze connectivity, credentials)
- Verify the Velero pod is running: `kubectl get pods -n velero`
- The daily backup is a Velero `Schedule` inside the cluster (`infra/velero/schedule-daily.yaml`, 03:00 UTC), not a GitHub Actions job: check it with `velero schedule get`
- If credentials expired, update the Backblaze secret in the cluster and re-run the workflow manually
- Trigger a manual backup to test: `velero backup create manual-test --include-namespaces default`

---

## 7. PersistentVolume Almost Full

**What it means:** A PersistentVolume has exceeded 85% capacity. If it fills completely, the pod using it will crash or enter a read-only error state.

**What to check:**
```bash
kubectl get pvc -A
kubectl exec -n <namespace> <pod-name> -- df -h  # check from inside the pod
```

**How to fix:**
- Identify which PVC is full from the alert labels
- Delete old data inside the volume if possible (logs, temp files, old DB records)
- For `qrs-pvc` (QR code PNGs): the `qr-cleanup` CronJob (`k8s/qr-cleanup.yaml`) deletes codes not regenerated in 30 days every Sunday 04:30 UTC, only after checking the newest `daily-backup` holds the volume. Check its last run with `kubectl -n qr get jobs` and `kubectl -n qr logs job/<name>`; run it now with `kubectl -n qr create job qr-cleanup-manual --from=cronjob/qr-cleanup`. An `ABORT` line means the backup check failed and nothing was deleted
- If it's a database PV, run a cleanup query or archive old rows
- If the workload genuinely needs more space, resize the PVC (requires the StorageClass to support expansion)

---

## 8. Pod OOMKilled

**What it means:** A container was killed by the Linux kernel because it exceeded its memory limit. This is different from a crash — the process was forcibly terminated.

**What to check:**
```bash
kubectl get events -A | grep OOMKill
kubectl describe pod <pod-name> -n <namespace>  # look for OOMKilled in Last State
kubectl top pods -n <namespace>
```

**How to fix:**
- Check the pod's current memory limit: `kubectl get pod <name> -n <namespace> -o yaml | grep -A5 resources`
- If the limit is too low for normal operation, increase it in the deployment manifest
- If memory usage is unexpected (leak), check application logs for the cause before just raising the limit
- If it's a one-off spike, monitor and only act if it recurs

---

## 9. Monitoring Stack Down

**What it means:** Prometheus or kube-state-metrics has been unreachable for 2 minutes. Your other alerts may not be firing — you are effectively blind.

Prometheus, Grafana, Loki and Alloy run as Docker containers on the Pi (`docker-compose.yml`), not in Kubernetes. kube-state-metrics runs in k3s and is scraped through NodePort `30090`.

**What to check (on the Pi):**
```bash
docker ps --filter name=prometheus
docker logs --tail 100 prometheus
curl -s http://localhost:9090/-/ready
kubectl get pods -A | grep kube-state-metrics
```

**How to fix:**
- If the Prometheus container is restarting, check `docker logs prometheus` for the root cause (config error, OOM, disk full)
- If `prometheus.yml` is invalid, fix it in the repo. The **Monitoring** workflow syncs it to the Pi, checks it with `promtool` (the run fails here if it's invalid) and hot-reloads Prometheus with `/-/reload`
- If Prometheus storage is full, the TSDB will refuse writes; clear old data or reduce retention in the Prometheus config
- Restart if needed: `docker restart prometheus`, then wait for `curl -s http://localhost:9090/-/ready` to succeed
- If kube-state-metrics is down: `kubectl rollout restart deployment/kube-state-metrics -n kube-system`
- After restoring, verify alert rules are evaluating again in Grafana → Alerting → Alert rules

---

## 10. Pi Under-Voltage

**What it means:** `vcgencmd get_throttled` says the Pi's supply voltage dropped too low at some point since it booted. This is a very common cause of random crashes and SD card corruption. The flag only clears on reboot, so the alert keeps firing (and repeats every 4 hours) until then.

**What to check:** `vcgencmd get_throttled` on the Pi (`0x50000` or `0x50005` = under-voltage happened). In Grafana, `rpi_throttled{flag="under_voltage_now"}` shows when it happens.

**How to fix:** Use the official Raspberry Pi power supply (or one rated for the model, 5V 3A for a Pi 4, 5V 5A for a Pi 5) and a short, thick cable. Unplug power-hungry USB devices or put them on a powered hub.

---

## 11. Pi Throttle Check Not Running

**What it means:** The 30s timer that writes the under-voltage flags (`pi/crash-logging/`) stopped, or `vcgencmd` failed. Alert 10 can't work until this is fixed.

**What to check:** `systemctl status rpi-throttled.timer rpi-throttled.service`, `journalctl -u rpi-throttled.service -n 20`, `cat /var/lib/node_exporter/textfile/rpi_throttled.prom`.

**How to fix:** Re-run **Actions → Monitoring → Run workflow**, which reinstalls the timer.

---

## 12. Pi CPU Temperature High

**What it means:** The CPU has been above 75°C for 5 minutes. The Pi slows itself down at 80 to 85°C and can become unstable.

**What to check:** `vcgencmd measure_temp`, and **Node CPU High** for what's causing the load.

**How to fix:** Check the fan and heatsink, give the case more airflow, or move the Pi somewhere cooler.

---

## 13. Pi Kernel OOM Kill

**What it means:** The whole Pi ran out of memory and the kernel killed a process to survive. Unlike **Pod OOMKilled**, this can hit anything, including k3s, Docker or the runner.

**What to check:** `journalctl -k --since "1 hour ago" | grep -i -A5 "out of memory"` shows which process was killed and who was using the memory.

**How to fix:** Same as **Node Memory High**: find the biggest memory user and add or tighten its memory limit.

---

## 14. Pi Swap Usage High

**What it means:** More than half of swap has been in use for 10 minutes. Swapping to an SD card is very slow, so the Pi can seem frozen.

**What to check:** `free -h`, `kubectl top pods -A --sort-by=memory`, `docker stats --no-stream`.

**How to fix:** Same as **Node Memory High**.

---

## 15. Pi Kernel Errors In Logs

**What it means:** The kernel logged lines that look like disk errors (`nvme0: ... timeout`, `nvme0: ... reset`, PCIe `AER:` errors, or SD card `mmc0: ... error`), filesystem errors (`EXT4-fs error`, `I/O error`) or hangs (`blocked for more than 120 seconds`, `soft lockup`). A failing disk, or an NVMe SSD that doesn't get enough power, is a top cause of Pi freezes.

**What to check:** Grafana → Explore → Loki: `{job="journal", transport="kernel"}`, or on the Pi `journalctl -k -p warning --since "1 hour ago"`.

**How to fix:** Back up now (Velero covers the cluster, but not the monitoring data). For NVMe on a Pi 5: use the official 5V 5A (27W) power supply, reseat the PCIe ribbon cable, and if `dtparam=pciex1_gen=3` is in `/boot/firmware/config.txt`, remove it (Gen 3 is not officially supported). If the errors repeat, replace the disk.

---

## 16. Velero Backup Failed

**What it means:** A `daily-backup` run ended as `Failed` or `PartiallyFailed` in the last 26 hours. Unlike **Velero Backup Not Completing**, this fires as soon as a run fails, not a day later. It repeats once a day, not every 4 hours.

**What to check:**
```bash
velero backup get                       # find the failed one
velero backup describe <name> --details
velero backup logs <name> | grep -iE "error|fail"
```

**How to fix:** Usually Backblaze B2 (expired key, cap reached, network) or a volume the node agent couldn't read. Fix the cause, then run one by hand: `velero backup create --from-schedule daily-backup`.

---

## 17. No Deploy In 7 Days

**What it means:** The newest qr app rollout in the cluster is over 7 days old. Every merge to `master` pins new image tags, so this means nothing was merged, or the pipeline is stuck somewhere: the Pi runner is offline, the deploy workflow is failing, or Argo CD isn't syncing. Dependabot merges at least weekly, so 7 quiet days is unusual. It repeats once a day.

**What to check:** GitHub → Actions → *Build, Push, and Deploy to Pi* (last run and its result), Settings → Actions → Runners (is the Pi runner online?), and Argo CD → `qr-app` (Synced and Healthy?).

**How to fix:** See **Pipeline failures** below and `/mnt/project-files/deploys/deploy-recovery-checklist.md`. If nothing needed deploying, the alert clears on the next merge.

---

## 18. Pi Disk Almost Full

**What it means:** The root disk is above 90% full (the 80% alert is the early warning). At about 95% k3s starts evicting pods, and Prometheus and Loki can stop writing.

**What to check:**
```bash
df -h /
sudo du -xh / --max-depth=2 | sort -h | tail -20
docker system df
sudo journalctl --disk-usage
```

**How to fix:** Same as **Node Disk Usage High**. Loki and Prometheus data live in Docker volumes under `/var/lib/docker/volumes`.

---

## 19. Pi Disk Will Fill Within 24h

**What it means:** For an hour, the trend of the last 6 hours says free space on `/` reaches zero within a day. Something is writing fast: a runaway log, a crash-looping container dumping output, or images piling up.

**What to check:** Run the commands from **Pi Disk Almost Full** twice, a few minutes apart, to see which folder grows. `docker ps -s` shows container sizes.

**How to fix:** Stop or fix whatever is writing, then clear the space. If it was container logs, Docker log rotation (on the todo list) stops it happening again.

---

## 20. Pi Error Log Spike

**What it means:** The systemd journal (host services, k3s, kernel) logged over 50 error-level lines in 15 minutes, and that is at least 3x a normal 15 minutes from the day before. A steady background of errors does not fire it, only a jump.

**What to check:** Grafana → Explore → Loki: `{job="journal", priority=~"emerg|alert|crit|err"}`, then `sum by (unit) (count_over_time({job="journal", priority=~"emerg|alert|crit|err"}[15m]))` to see which service. On the Pi: `journalctl -p err --since "30 min ago"`.

**How to fix:** Depends on the service. Kernel lines also trigger **Pi Kernel Errors In Logs**, which says more.

---

## 21. Container Error Log Spike

**What it means:** Docker containers (Grafana, Prometheus, Loki, Alloy, Caddy, ...) logged over 50 lines containing `error`, `panic` or `fatal` in 15 minutes, at least 3x a normal 15 minutes from the day before.

**What to check:** Grafana → Explore → Loki: `{job="docker"} != "query=" |~ "(?i)(error|panic|fatal)"` (switch the query editor to **Code**, not Builder, before pasting). The `!= "query="` part hides Loki's own query logs, which repeat the word "error" from the alert's query. Logs aren't labelled per container yet, so open a line to see its `filename`, then match the id with `docker ps --no-trunc`. On the Pi, `docker logs --since 30m <name>` for the likely one.

**How to fix:** Depends on the container. A restart loop (`docker ps` shows "Restarting") is the most common cause.

---

## After a Pi crash

Follow [pi-crash-checklist.md](pi-crash-checklist.md): photograph the screen, then read the crashed boot's logs with `journalctl -b -1`.

---

## Outside alerts (Healthchecks.io)

These alerts come from [Healthchecks.io](https://healthchecks.io), not Grafana, so they still work when the Pi is down. Healthchecks.io doesn't probe websites itself; it waits for "pings". If an expected ping doesn't arrive in time, or a `/fail` ping arrives, it alerts Discord. It sends one alert when a check goes down and one when it comes back.

### One-time setup

1. Sign up at https://healthchecks.io (free "Hobbyist" plan, 20 checks).
2. **Integrations → Discord → Add Integration**, and pick the Discord channel you use for Grafana alerts.
3. **Settings → API Access / Ping key → Create ping key.** Copy it.
4. On GitHub: repo **Settings → Secrets and variables → Actions → New repository secret**, name `HEALTHCHECKS_PING_KEY`, value = the ping key.
5. Create three checks (**Add Check**), and for each set the slug under **Name and tags**, and the schedule under **Change Period/Grace**:

   | Slug | Period | Grace |
   |---|---|---|
   | `pi-heartbeat` | 5 minutes | 10 minutes |
   | `qr-site` | 5 minutes | 10 minutes |
   | `pi-runner` | 5 minutes | 10 minutes |

   All three are pinged by `hc-checks` on the Pi every 5 minutes.
6. (Only for the manual External checks workflow.) Give `GH_PAT` read access to runner status: GitHub **Settings → Developer settings → Fine-grained tokens → gitops-pat → Edit → Repository permissions → Administration: Read-only → Update**. The token value stays the same, so no secret needs changing.
7. Run **Actions → Monitoring → Run workflow** (installs the heartbeat on the Pi) and **Actions → External checks → Run workflow**. All three checks should turn green.

### `pi-heartbeat` is down

The Pi stopped pinging. It has crashed, lost power, lost its network, or the timer stopped.

- Can you SSH in? If not, photograph anything on the Pi's screen, power-cycle it, then follow [pi-crash-checklist.md](pi-crash-checklist.md) to read the logs from before the crash.
- If the Pi is up but not pinging: `systemctl status hc-heartbeat.timer hc-heartbeat.service` and `journalctl -u hc-heartbeat.service -n 20`
- Test by hand: `sudo systemctl start hc-heartbeat.service`

### `qr-site` is down

The Pi could not load https://qr.blainweb.com through Cloudflare, or its pings stopped. The alert text says the HTTP code it got (`000` means no answer at all).

- If `pi-heartbeat` is also down, fix the Pi first.
- `530`/`1033` from Cloudflare: the tunnel is down. On the Pi, `systemctl status cloudflared` or `docker ps | grep cloudflared`.
- `502`/`504`: Caddy or Traefik can't reach the app. `docker ps --filter name=qr-proxy`, `kubectl -n qr get pods`, and check the qr-app in Argo CD.

### `pi-runner` is down

The runner process (`Runner.Listener`) isn't running on the Pi, or its pings stopped. Deploys and Pi workflows will queue and never start.

- If `pi-heartbeat` is also down, fix the Pi first.
- On the Pi: `sudo systemctl status 'actions.runner.*'` and restart it with `sudo systemctl restart 'actions.runner.*'`.
- If the manual External checks run says "Could not read runner status", `GH_PAT` is missing **Administration: read** or has expired (setup step 6).

---

## Pipeline failures

Which workflow does what is in the README's [workflow table](../README.md#workflow-overview).

### Deploy fails at "Wait for Argo CD to deploy this commit's images"

The new images were pushed and pinned in `k8s/`, but within 5 minutes Argo CD did not show the new SHA on both Deployments, or the pods did not become ready.

```bash
kubectl -n argocd get application qr-app -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision}{"\n"}'
kubectl -n qr get deploy -o wide
kubectl -n qr get pods
kubectl -n qr describe pod <pod-name>     # ImagePullBackOff? crash loop?
```

- `ImagePullBackOff`: the GHCR pull token has expired or is wrong. See [credentials.md](credentials.md#ghcr-image-pull-token).
- Argo stuck `OutOfSync` or `Unknown`: open [argocd.blainweb.com](https://argocd.blainweb.com) and check the app's sync error.
- Pods crash looping: see [Pod Crash Looping](#1-pod-crash-looping).

### Deploy fails at the smoke test

Argo CD rolled out the new release, but `POST /api/generate-qr` through Caddy → Traefik → k3s did not return a working QR image. Check `kubectl -n qr logs deploy/qr-backend` and `docker logs qr-proxy`. To roll back, revert the PR on GitHub: the revert deploys the previous code the same way.

### Deploy or a Pi workflow stays "Queued"

The Pi runner is offline. See [`pi-runner` is down](#pi-runner-is-down).

### Dependabot PRs aren't merging

- Check **Actions → Dependabot rebase queue**. It updates one behind PR at a time, so a batch of four takes about half an hour.
- A PR with a failing `build-and-scan` (for example a new CRITICAL CVE) stays open: the queue skips it until it's fixed.
- Run the queue by hand with **Run workflow** if it seems stuck; it also runs hourly.
- Never put the skip-CI marker (`skip ci` in square brackets) in a commit or squash message: it also skips the required `build-and-scan` check, so the PR can never merge.

## Pi repo folder (~/apps/devops-qr)

The Monitoring and Velero workflows run files from `~/apps/devops-qr` on the Pi
(the docker-compose monitoring stack, `pi/`, `scripts/`). Their first step,
**Sync repo on Pi**, keeps it on `master` of this repo: it resets `origin` to
`https://github.com/Blainmac333/k8s-gitops-platform.git` if it points anywhere
else (for example the old `Devops-Project` name), discards local edits to
tracked files (listed as a warning in the log), and checks out `master` at
`origin/master`. Untracked and ignored files such as `grafana.env` and
`monitoring/secrets/` are kept.

If the step fails with "not a git repo", re-clone by hand:

```bash
cd ~/apps
mv devops-qr devops-qr.broken-$(date +%F)
git clone https://github.com/Blainmac333/k8s-gitops-platform.git devops-qr
cp devops-qr.broken-*/grafana.env devops-qr/ 2>/dev/null || true
cp -r devops-qr.broken-*/monitoring/secrets devops-qr/monitoring/ 2>/dev/null || true
```

Then re-run the Monitoring workflow. Don't edit files in this folder on the Pi:
change them in git, or the next sync throws the edit away.

---

## Read-only cluster access for AI debugging

`infra/ai-readonly/rbac.yaml` (applied by `platform.yml`) creates a ServiceAccount that can read pods,
logs, events and the CRDs this repo uses, but can't change anything, exec into pods, or read Secrets.

Make the kubeconfig once, on the Pi, after the Platform workflow has run:

```bash
cd ~/apps/devops-qr && git pull
scripts/make-readonly-kubeconfig.sh            # writes ~/.kube/ai-readonly.yaml
# from a laptop on the LAN instead: scripts/make-readonly-kubeconfig.sh <pi-lan-ip>
```

The script ends with `kubectl auth can-i` checks: pods and logs should say `yes`, secrets/delete/exec/patch `no`.
Start Claude Code with `KUBECONFIG=~/.kube/ai-readonly.yaml` when you want it to look at the cluster.

To rotate the token: `kubectl -n ai-readonly delete secret ai-readonly-token`, re-run the Platform
workflow, then run the script again. To remove access completely: delete the `ai-readonly` namespace and
the two `ai-readonly-*` ClusterRoleBindings.
