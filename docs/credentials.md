# Credential Management

This document covers how admin credentials are managed for Grafana and Argo CD, how the GHCR image pull token is rotated, and how to reset them if needed.

---

## Grafana

### How credentials are set

Grafana reads its admin username and password from environment variables injected via a `.env` file on the Pi. A safe template is committed to the repo at `grafana.env.example` — the actual file lives only on the Pi and is never committed.

**File:** `grafana.env` (on Pi, not in git)
```
GF_SECURITY_ADMIN_USER=admin
GF_SECURITY_ADMIN_PASSWORD=your-password-here
GF_SERVER_ROOT_URL=https://grafana.blainweb.com
```

### Initial setup / recovery

1. SSH into the Pi.
2. Copy the example file if `grafana.env` doesn't exist:
   ```bash
   cp grafana.env.example grafana.env
   ```
3. Edit it with your real password:
   ```bash
   nano grafana.env
   ```
4. Restart the Grafana container to apply:
   ```bash
   docker compose restart grafana
   # or, if using docker run directly:
   docker stop grafana && docker start grafana
   ```

### Resetting the password

If you need to change the password, update `grafana.env` on the Pi and restart Grafana as above. You can also reset it from the Grafana CLI without restarting:
```bash
docker exec -it grafana grafana cli admin reset-admin-password NEW_PASSWORD
```
Newer Grafana images use `grafana cli` (two words). The older `grafana-cli` binary may not exist.

---

## Argo CD

### How credentials are set

ArgoCD's admin password is set via a **bcrypt hash** stored directly in the Helm chart values at `infra/argocd/helmchart.yaml`. This means the password is defined in Git (as a hash, not plaintext) and survives any redeployment.

**File:** `infra/argocd/helmchart.yaml`
```yaml
configs:
  secret:
      argocdServerAdminPassword: "$2a$10$..."   # bcrypt hash of the password
      argocdServerAdminPasswordMtime: "YYYY-MM-DDT00:00:00Z"
```

The plaintext password is stored only in your password manager. The bcrypt hash is safe to commit.

### Changing the password

1. Generate a new bcrypt hash on the Pi:
   ```bash
   sudo apt install apache2-utils   # if not already installed
   htpasswd -nbBC 10 "" YOUR_NEW_PASSWORD | tr -d ':\n' | sed 's/$2y/$2a/'
   ```
2. Copy the output (starts with `$2a$10$...`).
3. Create a new branch and update `infra/argocd/helmchart.yaml`:
   - Replace the `argocdServerAdminPassword` value with the new hash.
   - Update `argocdServerAdminPasswordMtime` to today's date.
4. Commit, push, and open a PR. After merge, Argo CD will sync and apply the new password automatically.

### Recovering a lost password

If the current hash in `helmchart.yaml` is unknown or you are locked out:

1. Generate a new bcrypt hash as above using your desired password.
2. Update `helmchart.yaml` with the new hash and today's timestamp via a PR.
3. After the PR merges and Argo CD syncs, log in with the new password.

Alternatively, recover the current password directly from the cluster (only works if `argocd-initial-admin-secret` still exists):
```bash
kubectl get secret argocd-initial-admin-secret -n argocd \
  -o jsonpath="{.data.password}" | base64 -d && echo
```
This secret is often deleted after first login, so it may not be present.

### Emergency reset directly on the Pi

If the UI password is unknown, generate and apply a temporary password directly on the Pi. Run this as one uninterrupted shell session:

```bash
read -rsp "Enter temporary Argo CD password: " ARGO_PWD
echo
HASH=$(htpasswd -nbBC 10 "" "$ARGO_PWD" \
   | cut -d: -f2- \
   | sed 's/^\$2y/\$2a/')
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)

kubectl -n argocd patch secret argocd-secret \
   --type merge \
   -p "{\"stringData\":{\"admin.password\":\"${HASH}\",\"admin.passwordMtime\":\"${NOW}\"}}"

kubectl -n argocd rollout restart deployment/argo-cd-argocd-server
kubectl -n argocd rollout status deployment/argo-cd-argocd-server --timeout=600s
unset ARGO_PWD HASH
```

Log in with username `admin`. The Argo CD server deployment is named `argo-cd-argocd-server` in this cluster. A live secret patch can be overwritten by Helm/GitOps, so replace the hash in `infra/argocd/helmchart.yaml`, update the mtime, and merge that change after confirming the login works.

Common mistakes:

- `read -rsp "..." ARGO_PWD` uses the text in quotes as the prompt; type the password after the prompt appears.
- The Helm chart keys must be `argocdServerAdminPassword` and `argocdServerAdminPasswordMtime`. The shorter `argoAdminPassword` names are ignored.

---

## GHCR image pull token

### How it works

The QR images on GHCR are private, so k3s needs a pull secret. The deploy workflow's "Ensure GHCR pull secret exists" step rebuilds the `ghcr-creds` docker-registry secret in namespace `qr` from the `GHCR_READ_TOKEN` Actions secret on every deploy, and attaches it to the `default` service account.

The token is a classic personal access token with only the `read:packages` scope. The current one expires around December 2027.

### Rotating the token

1. Create a new classic token with only `read:packages`, and set a reminder before its expiry date.
2. Update the `GHCR_READ_TOKEN` Actions secret. If you skip this, the next deploy puts the old token back.
3. Update the live secret on the Pi so you don't have to wait for a deploy:
   ```bash
   read -rsp "GHCR token: " GHCR_TOKEN; echo
   kubectl -n qr create secret docker-registry ghcr-creds \
     --docker-server=ghcr.io \
     --docker-username=Blainmac333 \
     --docker-password="$GHCR_TOKEN" \
     --dry-run=client -o yaml | kubectl apply -f -
   unset GHCR_TOKEN
   ```
4. Check that a fresh pull works, for example by restarting a deployment and confirming the pod doesn't hit `ImagePullBackOff`:
   ```bash
   kubectl -n qr rollout restart deployment/qr-backend
   kubectl -n qr rollout status deployment/qr-backend
   ```
5. Delete the old token in GitHub settings.

---

## Summary

| Service  | Credential storage         | Where to update               | Plaintext in git? |
|----------|----------------------------|-------------------------------|-------------------|
| Grafana  | `grafana.env` on Pi        | Edit file on Pi, restart      | No                |
| Argo CD  | bcrypt hash in `helmchart.yaml` | PR to update the hash    | No (hash only)    |
| GHCR pull | `GHCR_READ_TOKEN` Actions secret → `qr/ghcr-creds` | Actions secret + live secret | No |
