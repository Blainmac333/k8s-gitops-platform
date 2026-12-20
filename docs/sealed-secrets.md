# Sealed Secrets

[Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets) lets secrets live in git safely. You encrypt a normal Kubernetes Secret with the controller's **public** key, which gives you a `SealedSecret` that is safe to commit, even in this public repo. Only the controller in this cluster holds the **private** key, so only it can turn the `SealedSecret` back into a real Secret.

```
Secret (plain) --kubeseal--> SealedSecret (encrypted, in git) --Argo CD--> controller --> Secret (in cluster)
```

The controller is installed by the **Platform** workflow from `infra/sealed-secrets/helmchart.yaml` (chart 2.22.0, controller 0.41.2, downloaded from the GitHub release) into `kube-system`. The same workflow installs the `kubeseal` CLI on the Pi.

## Which secrets move

| Secret | Moves? | Value |
|---|---|---|
| `qr/ghcr-creds` | Done: `k8s/qr-ghcr-creds-sealed.yaml` (Argo CD) | Re-sealed the current value |
| `velero/velero-credentials` | Done: `infra/velero/velero-credentials-sealed.yaml` (Platform workflow) | Re-sealed the current value |
| Argo CD admin password (`argocd/argocd-secret`) | Done: `infra/argocd/argocd-secret-sealed.yaml` (Platform workflow), sealed with `scripts/seal-argocd-secret.sh` | **New password**: the old hash is in git history |
| cert-manager keys/certs, service-account tokens, Helm release secrets | No | Created automatically |
| `grafana.env`, Healthchecks key, cloudflared credentials | No | Docker Compose on the Pi, not Kubernetes |
| CI-only Actions secrets (`GH_PAT`, Terraform, Claude) | No | Only used by GitHub Actions |

## 1. Back up the sealing key (do this once, right after the first install)

If the Pi's disk dies and this key is lost, **nothing can decrypt the SealedSecrets in git** and every secret has to be recreated by hand. Run on the Pi:

```bash
kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > sealed-secrets-key-backup.yaml
```

Store that file somewhere **off the Pi**, for example as a secure note/attachment in your password manager, then delete it from the Pi:

```bash
shred -u sealed-secrets-key-backup.yaml
```

Never commit this file. It is the one thing that unlocks everything.

The daily Velero backup also includes `kube-system`, so the key is in B2 too. That is a second copy, not a replacement: to restore from Velero you first need the B2 key, so keep the password-manager copy.

Key rotation is turned off (`keyrenewperiod: "0"`), so this one backup stays valid. If you ever rotate, back up again.

## 2. Seal `qr/ghcr-creds`

On the Pi, from a checkout of this repo:

```bash
scripts/seal-existing-secret.sh qr ghcr-creds qr-ghcr-creds-sealed.yaml
cat qr-ghcr-creds-sealed.yaml
```

The script reads the live Secret, keeps only its data, seals it, checks that no plain value leaked into the file, and marks the live Secret so the controller may take it over.

Then, in a new branch, add the file as **`k8s/qr-ghcr-creds-sealed.yaml`** and open a PR. (It is safe to copy the content over by hand or through the GitHub web editor.) After the merge, Argo CD syncs it and the controller takes over `ghcr-creds`.

Check it worked:

```bash
kubectl -n qr get sealedsecret ghcr-creds        # SYNCED should be True
kubectl -n qr get secret ghcr-creds -o jsonpath='{.metadata.ownerReferences[0].kind}{"\n"}'   # SealedSecret
kubectl -n qr rollout restart deployment/qr-backend
kubectl -n qr rollout status deployment/qr-backend  # no ImagePullBackOff
```

From then on the Platform workflow stopped rebuilding `ghcr-creds` from the `GHCR_READ_TOKEN` Actions secret. Once you have seen it work, you can delete that Actions secret. (Done in Dec 2026: the Actions secret is gone and Platform no longer has the fallback.)

## Changing a sealed value later

Make the new plain Secret locally (never commit it) and seal it:

```bash
read -rsp "GHCR token: " GHCR_TOKEN; echo
kubectl -n qr create secret docker-registry ghcr-creds \
  --docker-server=ghcr.io --docker-username=Blainmac333 \
  --docker-password="$GHCR_TOKEN" --dry-run=client -o yaml \
  | kubeseal --format yaml > k8s/qr-ghcr-creds-sealed.yaml
unset GHCR_TOKEN
```

Commit and merge. Argo CD applies it and the controller updates the Secret.

A SealedSecret is tied to its **name and namespace**. Renaming it, or moving it to another namespace, means sealing it again.

## Restoring the key on a rebuilt cluster

Before Argo CD syncs any SealedSecrets (or straight after; the controller retries):

```bash
kubectl apply -f sealed-secrets-key-backup.yaml
kubectl -n kube-system rollout restart deployment/sealed-secrets-controller
```

## Troubleshooting

- Controller never appears: `kubectl -n kube-system logs job/helm-install-sealed-secrets --tail=40` shows why Helm failed (for example the chart download).

- `kubectl -n qr describe sealedsecret ghcr-creds` shows the controller's events.
- **"already exists and is not managed by SealedSecret"**: the live Secret wasn't marked. Run `kubectl -n qr annotate secret ghcr-creds sealedsecrets.bitnami.com/managed=true`.
- **"no key could decrypt secret"**: it was sealed with a different controller's key (for example, before a rebuild without restoring the key). Restore the key backup or seal it again.
- Controller logs: `kubectl -n kube-system logs deploy/sealed-secrets-controller`.
