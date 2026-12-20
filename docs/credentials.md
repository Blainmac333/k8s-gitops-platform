# Credential Management

This document covers how admin credentials are managed for Grafana and Argo CD, how the GHCR image pull token is rotated, which Actions secrets the repo should have, which secrets the pipeline uses for alerts and GitHub automation, and how to reset them if needed.

---

## Grafana

### How credentials are set

Grafana reads its admin username, password and the Discord webhook URL from environment variables in `~/apps/devops-qr/grafana.env` on the Pi. The file is never committed: the **Monitoring** workflow writes it on every run from the `GRAFANA_ADMIN_PASSWORD` and `DISCORD_WEBHOOK_URL` Actions secrets (mode `600`), then resets the admin password to match the secret. A template is committed at `grafana.env.example`.

**File:** `grafana.env` (on Pi, not in git)
```
GF_SECURITY_ADMIN_USER=admin
GF_SECURITY_ADMIN_PASSWORD=your-password-here
GF_SERVER_ROOT_URL=https://grafana.blainweb.com
DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...
```

Because Grafana only applies `GF_SECURITY_ADMIN_PASSWORD` when its database is first created, the workflow's "Ensure Grafana admin password" step is what keeps the live password in line with the secret.

### Changing the password or Discord webhook

1. Update the `GRAFANA_ADMIN_PASSWORD` or `DISCORD_WEBHOOK_URL` Actions secret.
2. Run **Actions → Monitoring → Run workflow**.
3. For the webhook, check it in Grafana: **Alerting → Contact points → Discord → Test**.

Editing `grafana.env` by hand on the Pi only lasts until the next Monitoring run.

### Emergency reset on the Pi

If you are locked out and can't run the workflow, reset it from the Grafana CLI, then update the Actions secret to the same value so the next run doesn't change it back:
```bash
docker exec -it grafana grafana cli admin reset-admin-password NEW_PASSWORD
```
Newer Grafana images use `grafana cli` (two words). The older `grafana-cli` binary may not exist.

---

## Argo CD

### How credentials are set

The admin password lives in `argocd/argocd-secret`, which is stored in git as a **SealedSecret** (`infra/argocd/argocd-secret-sealed.yaml`) and applied by the **Platform** workflow. The Argo CD chart does not create this secret (`configs.secret.createSecret: false`), and the live secret carries `helm.sh/resource-policy: keep` so Helm never deletes it.

The plaintext password is stored only in your password manager. Before December 2026 the bcrypt hash sat in `helmchart.yaml`; that hash is still in git history, so that old password must never be reused.

### Changing the password

1. Save the new password in your password manager.
2. On the Pi, from a checkout of this repo (`sudo apt install apache2-utils` first if `htpasswd` is missing):
   ```bash
   scripts/seal-argocd-secret.sh argocd-secret-sealed.yaml
   ```
   It asks for the password twice, keeps the other keys (such as `server.secretkey`), and seals the result.
3. Replace `infra/argocd/argocd-secret-sealed.yaml` with the new file in a PR. After the merge, Platform applies it and the new password works straight away.

### Emergency reset directly on the Pi

If you are locked out, patch the live secret, then make it permanent with step 2-3 above (otherwise the next Platform run puts the sealed password back):

```bash
read -rsp "Enter temporary Argo CD password: " ARGO_PWD
echo
HASH=$(printf '%s' "$ARGO_PWD" | htpasswd -niBC 10 "" | tr -d ':\n' | sed 's/^\$2y/\$2a/')
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)

kubectl -n argocd patch secret argocd-secret \
   --type merge \
   -p "{\"stringData\":{\"admin.password\":\"${HASH}\",\"admin.passwordMtime\":\"${NOW}\"}}"

kubectl -n argocd rollout restart deployment/argo-cd-argocd-server
kubectl -n argocd rollout status deployment/argo-cd-argocd-server --timeout=600s
unset ARGO_PWD HASH
```

Log in with username `admin`. The Argo CD server deployment is named `argo-cd-argocd-server` in this cluster. Note that the Sealed Secrets controller may also put the sealed value back when it next resyncs, so seal the new password soon.

## GHCR image pull token

### How it works

The QR images on GHCR are private, so k3s needs a pull secret. `ghcr-creds` (a docker-registry secret in namespace `qr`) is stored in git as a **SealedSecret** (`k8s/qr-ghcr-creds-sealed.yaml`). Argo CD syncs it and the Sealed Secrets controller turns it into the real Secret. The **Platform** workflow only attaches it to the `default` service account. There is no Actions secret for it any more (`GHCR_READ_TOKEN` was deleted in Dec 2026).

The token is a classic personal access token (`k3s-ghcr-read-2027`) with only the `read:packages` scope. It expires around **17 December 2027**. Classic tokens are used because fine-grained tokens can't read GHCR packages.

### Rotating the token

1. Create a new classic token with only `read:packages`, and set a reminder before its expiry date.
2. On the Pi, seal it as described in [sealed-secrets.md](sealed-secrets.md#changing-a-sealed-value-later) and open a PR that replaces `k8s/qr-ghcr-creds-sealed.yaml`.
3. After the merge, check that a fresh pull works (the pod must not hit `ImagePullBackOff`):
   ```bash
   kubectl -n qr rollout restart deployment/qr-backend
   kubectl -n qr rollout status deployment/qr-backend
   ```
4. Delete the old token in GitHub settings.

---

## Pipeline tokens

### `GH_PAT`

A fine-grained personal access token (`gitops-pat`) scoped to this repo only, expiring 2027-12-17. It is stored as **both** an Actions secret and a Dependabot secret (Dependabot-triggered runs can only read Dependabot secrets).

| Used by | Why it needs a PAT | Permission |
|---|---|---|
| `deploy.yml` gitops-update | Push the image-pin commit to `master` | Contents: read/write |
| `dependabot-auto-merge.yml` | Merges made with `GITHUB_TOKEN` start no other workflows, so a deploy would never run | Contents + Pull requests: read/write |
| `dependabot-rebase.yml` | Update behind Dependabot PRs; the update push must trigger `build-and-scan` | Contents + Pull requests: read/write |
| `external-checks.yml` | Read whether the self-hosted runner is online | Administration: read |

The token also has Workflows: read/write so it can push commits that touch workflow files.

**Rotating:** create the new token with the same permissions, update the secret in **both** places (Settings → Secrets and variables → Actions, and → Dependabot), run **External checks** by hand to confirm, then delete the old token.

### `HEALTHCHECKS_PING_KEY`

The Healthchecks.io project ping key. `monitoring.yml` writes it to `/etc/default/hc-heartbeat` (root only) on the Pi for the heartbeat timer, and `external-checks.yml` uses it for the site and runner checks. To rotate, create a new ping key in Healthchecks.io (**Settings → API Access**), update the Actions secret, then run **Monitoring** and **External checks**. Setup is in the [runbook](runbook.md#outside-alerts-healthchecksio).

---

## Summary

| Service  | Credential storage         | Where to update               | Plaintext in git? |
|----------|----------------------------|-------------------------------|-------------------|
| Grafana  | `GRAFANA_ADMIN_PASSWORD` Actions secret → `grafana.env` on Pi | Actions secret, run Monitoring | No |
| Discord webhook | `DISCORD_WEBHOOK_URL` Actions secret → `grafana.env` on Pi | Actions secret, run Monitoring | No |
| Argo CD  | SealedSecret `infra/argocd/argocd-secret-sealed.yaml` | Seal a new one on the Pi, PR | No (encrypted) |
| GHCR pull | SealedSecret `k8s/qr-ghcr-creds-sealed.yaml` → `qr/ghcr-creds` | Seal a new one on the Pi, PR | No (encrypted) |
| GitHub automation | `GH_PAT` (Actions **and** Dependabot secret) | Both secret stores | No |
| Healthchecks.io | `HEALTHCHECKS_PING_KEY` Actions secret → `/etc/default/hc-heartbeat` | Actions secret, run Monitoring | No |

---

## Which Actions secrets should exist

Workflows reference exactly these secrets. Anything else in **Settings → Secrets and variables → Actions** (or **→ Dependabot**) is a leftover and can be deleted. `GITHUB_TOKEN` is made by GitHub for each run and isn't stored.

| Secret | Store | Used by |
|---|---|---|
| `GH_PAT` | Actions **and** Dependabot | deploy, dependabot-auto-merge, dependabot-rebase, external-checks |
| `CLAUDE_CODE_OAUTH_TOKEN` | Actions | claude, claude-code-review |
| `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ZONE_ID` | Actions | terraform |
| `B2_ACCESS_KEY_ID`, `B2_SECRET_ACCESS_KEY` | Actions | terraform (state bucket) |
| `GRAFANA_ADMIN_PASSWORD`, `DISCORD_WEBHOOK_URL` | Actions | monitoring |
| `HEALTHCHECKS_PING_KEY` | Actions | monitoring, external-checks |

To check: `grep -rhoE 'secrets\.[A-Za-z0-9_]+' .github/ | sort -u`.
