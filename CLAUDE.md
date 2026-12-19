# CLAUDE.md

Rules for AI assistants (Claude Code, pstack, the `@claude` GitHub Action) working in this repo.
The owner is Blain. This is a learning/portfolio DevOps project, so explain the "why" in PRs.

## What this repo is

- A QR code app (`front-end-nextjs/`, `api/`) running on **one Raspberry Pi 5** with k3s, served at `*.blainweb.com`.
- **GitOps:** Argo CD syncs `k8s/` into namespace `qr`. `deploy.yml` builds ARM64 images to GHCR, then
  commits `GitOps: pin images to <sha>` back to `master`.
- `platform.yml` applies `infra/` (Argo CD, Sealed Secrets, Velero, cert-manager, MetalLB, Traefik, the
  `ai-readonly` RBAC) on the self-hosted Pi runner. `monitoring.yml` runs the Grafana/Prometheus/Loki/Alloy
  docker-compose stack on the Pi (not in k8s yet).
- Velero backs up to Backblaze B2. Terraform manages Cloudflare DNS.
- Ignore `Kubernetes/` (legacy, Docker Hub images). `docs/runbook.md` covers every alert.

## The one rule: merging to master deploys

A merge to `master` goes live on the Pi within minutes. There is no staging. So:

1. **Every change goes through a pull request** on a `claude/...` branch. Never push to `master`.
2. **Never merge a PR.** Blain merges his own PRs by hand. Only Dependabot patch/minor PRs merge themselves
   (`.github/workflows/dependabot-auto-merge.yml`), and only after the required checks pass.
3. **Never change the live cluster directly.** No `kubectl apply/edit/patch/delete/scale/rollout restart`,
   no `helm install/upgrade`, no `argocd app sync`. If something is broken, fix it in git and open a PR. If a
   hands-on fix is truly needed (e.g. an outage), write the exact commands for Blain to run and explain them.
4. No "autopilot" or shipping playbooks that merge or deploy by themselves.

Required checks on `master`: `build-and-scan`, `yamllint`, `kubeconform`. Branches must be up to date.

## Live cluster: read-only, for debugging only

- Day to day, work from the repo only.
- When debugging (crash loop, OutOfSync app, failed backup), use the read-only kubeconfig:
  `export KUBECONFIG=~/.kube/ai-readonly.yaml` (made by `scripts/make-readonly-kubeconfig.sh`).
  It can get/list/watch pods, logs, events, Deployments, Argo Applications, HelmCharts, Velero objects.
  It **cannot** change anything, exec into pods, or read Secrets. RBAC in `infra/ai-readonly/rbac.yaml`
  enforces that. Never widen that role (no `secrets`, no write verbs, no `"*"` on core resources).
- Never use the admin kubeconfig (`~/.kube/config`, `/etc/rancher/k3s/k3s.yaml`).
- `.claude/settings.json` also denies write commands. It's a second layer, not the boundary.

## Secrets

- Never print, log, decode, or commit a secret value. Never read `grafana.env`, `monitoring/secrets/`,
  `terraform.tfvars`, tfstate, kubeconfigs, or the Sealed Secrets key.
- Cluster secrets are SealedSecrets (`*-sealed.yaml`, see `docs/sealed-secrets.md`). To change one, give
  Blain the `kubeseal` command to run; don't handle the plaintext yourself.
- This repo is **public**. Anything committed is world-readable forever.

## Verify before opening a PR

- YAML: `yamllint .` (config in `.yamllint`).
- Kubernetes manifests: `kubeconform -strict -summary` over `k8s/ infra/` and the k8s files in
  `monitoring/` (exact command in `.github/workflows/lint.yml`).
- Helm values: `helm template` the chart at the pinned version with the `valuesContent`.
- Bigger changes: test in a throwaway local cluster, not on the Pi. In cloud sessions `kind` fails (kubelet
  won't start), but k3s in docker works: `docker run -d --privileged -p 6443:6443 rancher/k3s:<ver> server`.
  Grafana/Loki can run in docker too.
- Say in the PR what you tested and what only the real Pi can prove.

## Gotchas that have bitten this repo

- **Any edit to a HelmChart file re-runs Helm** for that chart, even a whitespace change. Every chart must be
  pinned to an exact version (an unpinned Velero jumped a major version and broke). Keep `valuesContent: |-`.
- **Never change the `uid` of an existing provisioned Grafana datasource** without a `deleteDatasources`
  entry, or every alert breaks with "data source not found".
- GitHub cron schedules here run hours late or not at all. Don't rely on them for anything timely.
- Merges made with `GITHUB_TOKEN` don't trigger other workflows; that's why auto-merge uses `GH_PAT`.
- Some host changes live only on the Pi, not in git (e.g. NVMe power saving off in `cmdline.txt`, see
  `docs/pi-crash-checklist.md`). Don't assume git is the whole picture for the host OS.

## pstack / poteto-mode

- Normal mode is the default. Small YAML or doc changes don't need a playbook.
- The pstack plugin auto-routes multi-file tasks into poteto-mode unless routing is off. Blain keeps it off
  (`/pstack:setup-pstack` -> `session hook: off`; cloud sessions: env `PSTACK_SESSION_HOOK=off`). If it is
  on anyway, this rule wins: don't enter poteto-mode unless Blain asks or agrees.
- Suggest `/pstack:poteto-mode` (or `/blast-radius`, `/tdd`) for big, risky jobs: the Ansible Pi rebuild
  (including the manual NVMe change), moving monitoring into k3s (kube-prometheus-stack), Argo CD upgrades.
- Multi-model commands (`/arena`, `/interrogate`, `/swarm`, `/thermos`) start many subagents and cost a lot
  of tokens: suggest them, don't start them without Blain's OK.
- `/babysit` and `/fix-ci` may push fixes to a PR branch, never merge it.
- Prefer cheaper models for routine work; save the big ones for planning and review.

## PR style

- One topic per PR. Explain what changed, why, how it was tested, and the blast radius (what redeploys).
- Plain, short sentences. Blain is learning, so name the concept (e.g. "RBAC", "reconcile") when you use it.
