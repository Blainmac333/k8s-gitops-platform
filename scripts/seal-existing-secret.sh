#!/usr/bin/env bash
# Seal a Secret that already exists in the cluster, so it can be committed to git.
#
# Run on the Pi (needs kubectl, kubeseal and python3; the Platform workflow
# installs kubeseal). See docs/sealed-secrets.md.
#
# Usage: scripts/seal-existing-secret.sh <namespace> <secret-name> [output-file]
# Example: scripts/seal-existing-secret.sh qr ghcr-creds qr-ghcr-creds-sealed.yaml
#
# What it does:
#   1. Reads the live Secret and keeps only name, namespace, type, labels and
#      data. Everything else is dropped on purpose: the
#      kubectl.kubernetes.io/last-applied-configuration annotation holds a
#      plain copy of the data and must never end up in git.
#   2. Encrypts it with the controller's public key (kubeseal). The output is
#      safe to commit; only this cluster's controller can decrypt it.
#   3. Marks the live Secret as managed by Sealed Secrets, so the controller
#      may take it over instead of refusing with "already exists".
set -euo pipefail

if [ $# -lt 2 ]; then
  echo "Usage: $0 <namespace> <secret-name> [output-file]" >&2
  exit 2
fi

NS=$1
NAME=$2
OUT=${3:-${NS}-${NAME}-sealed.yaml}

for cmd in kubectl kubeseal python3; do
  command -v "$cmd" >/dev/null || { echo "❌ $cmd not found" >&2; exit 1; }
done

kubectl -n "$NS" get secret "$NAME" -o json \
  | python3 -c '
import json, sys
s = json.load(sys.stdin)
m = s["metadata"]
clean = {
    "apiVersion": "v1",
    "kind": "Secret",
    "type": s.get("type", "Opaque"),
    "metadata": {"name": m["name"], "namespace": m["namespace"]},
    "data": s.get("data", {}),
}
if m.get("labels"):
    clean["metadata"]["labels"] = m["labels"]
json.dump(clean, sys.stdout)
' \
  | kubeseal --format yaml > "$OUT"

# Safety check: the sealed file must not contain any of the plain values.
if kubectl -n "$NS" get secret "$NAME" -o go-template='{{range .data}}{{.}}{{"\n"}}{{end}}' \
    | grep -v '^$' | grep -qFf - "$OUT"; then
  echo "❌ $OUT contains an unencrypted value. Not marking the Secret; delete the file." >&2
  exit 1
fi

kubectl -n "$NS" annotate secret "$NAME" sealedsecrets.bitnami.com/managed=true --overwrite >/dev/null

echo "✅ Wrote $OUT (safe to commit)."
echo "   Live Secret $NS/$NAME is now marked for Sealed Secrets to take over."
