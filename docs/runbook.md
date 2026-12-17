# Alerting Runbook

This document covers all 9 Grafana alerts, the outside alerts from Healthchecks.io, and common pipeline failures. For each: what it means, what to check, and how to fix it.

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
- Check that the GitHub Actions backup workflow ran: look at Actions → Velero schedule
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
   | `qr-site` | 15 minutes | 45 minutes |
   | `pi-runner` | 15 minutes | 45 minutes |

   The grace for the GitHub checks is long because GitHub often starts scheduled workflows late.
6. Give `GH_PAT` read access to runner status: GitHub **Settings → Developer settings → Fine-grained tokens → gitops-pat → Edit → Repository permissions → Administration: Read-only → Update**. The token value stays the same, so no secret needs changing.
7. Run **Actions → Monitoring → Run workflow** (installs the heartbeat on the Pi) and **Actions → External checks → Run workflow**. All three checks should turn green.

### `pi-heartbeat` is down

The Pi stopped pinging. It has crashed, lost power, lost its network, or the timer stopped.

- Can you SSH in? If not, power-cycle the Pi, then look at the logs from before the crash: `journalctl -b -1 -p warning --no-pager | tail -100`
- If the Pi is up but not pinging: `systemctl status hc-heartbeat.timer hc-heartbeat.service` and `journalctl -u hc-heartbeat.service -n 20`
- Test by hand: `sudo systemctl start hc-heartbeat.service`

### `qr-site` is down

GitHub could not load https://qr.blainweb.com. The alert text says the HTTP code it got (`000` means no answer at all).

- If `pi-heartbeat` is also down, fix the Pi first.
- `530`/`1033` from Cloudflare: the tunnel is down. On the Pi, `systemctl status cloudflared` or `docker ps | grep cloudflared`.
- `502`/`504`: Caddy or Traefik can't reach the app. `docker ps --filter name=qr-proxy`, `kubectl -n qr get pods`, and check the qr-app in Argo CD.

### `pi-runner` is down

GitHub shows the self-hosted runner as offline, so deploys and Pi workflows will queue and never start.

- If `pi-heartbeat` is also down, fix the Pi first.
- On the Pi: `sudo systemctl status 'actions.runner.*'` and restart it with `sudo systemctl restart 'actions.runner.*'`.
- If the alert text says "Could not read runner status", `GH_PAT` is missing **Administration: read** or has expired (setup step 6).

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
