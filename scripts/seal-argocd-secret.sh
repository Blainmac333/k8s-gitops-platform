#!/usr/bin/env bash
# Set a NEW Argo CD admin password and seal the whole argocd-secret, so it can
# live in git as a SealedSecret instead of a bcrypt hash in helmchart.yaml.
#
# Run on the Pi (needs kubectl, kubeseal, python3 and htpasswd from
# apache2-utils). See docs/sealed-secrets.md, "Argo CD admin password".
#
# Usage: scripts/seal-argocd-secret.sh [output-file]
#
# What it does:
#   1. Asks for the new password twice (not echoed, never on the command line)
#      and bcrypt-hashes it.
#   2. Copies the live argocd-secret (keeping server.secretkey and any other
#      keys, so sessions and settings survive), with the new admin.password
#      and admin.passwordMtime.
#   3. Seals it with kubeseal. The output is safe to commit.
#   4. Marks the live Secret so Helm keeps it when the chart stops creating it
#      (helm.sh/resource-policy=keep), and so the Sealed Secrets controller may
#      take it over.
# The live password does NOT change here. It changes when the sealed file is
# merged and applied by the Platform workflow.
set -euo pipefail

OUT=${1:-argocd-secret-sealed.yaml}
NS=argocd
NAME=argocd-secret

for cmd in kubectl kubeseal python3 htpasswd; do
  command -v "$cmd" >/dev/null || {
    echo "❌ $cmd not found" >&2
    if [ "$cmd" = htpasswd ]; then echo "   Install it with: sudo apt install apache2-utils" >&2; fi
    exit 1
  }
done

read -rsp "New Argo CD admin password: " PW1; echo
read -rsp "Same password again: " PW2; echo
if [ "$PW1" != "$PW2" ]; then echo "❌ Passwords don't match." >&2; exit 1; fi
if [ ${#PW1} -lt 12 ]; then echo "❌ Use at least 12 characters." >&2; exit 1; fi

# -i reads the password from stdin, so it never shows up in `ps`.
HASH=$(printf '%s' "$PW1" | htpasswd -niBC 10 "" | tr -d ':\n' | sed 's/^\$2y/\$2a/')
unset PW1 PW2
MTIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT

kubectl -n "$NS" get secret "$NAME" -o json \
  | HASH="$HASH" MTIME="$MTIME" python3 -c '
import base64, json, os, sys
s = json.load(sys.stdin)
m = s["metadata"]
data = dict(s.get("data", {}))
b64 = lambda v: base64.b64encode(v.encode()).decode()
data["admin.password"] = b64(os.environ["HASH"])
data["admin.passwordMtime"] = b64(os.environ["MTIME"])
if "server.secretkey" not in data:
    sys.exit("argocd-secret has no server.secretkey; is Argo CD running?")
# Argo CD finds its settings by this label; drop only Helm bookkeeping labels.
labels = {k: v for k, v in (m.get("labels") or {}).items()
          if k not in ("helm.sh/chart", "app.kubernetes.io/managed-by")}
labels.setdefault("app.kubernetes.io/part-of", "argocd")
json.dump({
    "apiVersion": "v1",
    "kind": "Secret",
    "type": "Opaque",
    # keep: Helm must never delete this Secret now that the chart no longer
    # creates it (kubeseal copies this annotation into the SealedSecret).
    "metadata": {"name": m["name"], "namespace": m["namespace"], "labels": labels,
                 "annotations": {"helm.sh/resource-policy": "keep"}},
    "data": data,
}, sys.stdout)
' > "$TMP"

kubeseal --format yaml < "$TMP" > "$OUT"

# Safety check: no plain or base64 value may appear in the sealed file.
if python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))["data"]
out = open(sys.argv[2]).read()
sys.exit(0 if any(v and v in out for v in d.values()) else 1)
' "$TMP" "$OUT"; then
  echo "❌ $OUT contains an unencrypted value. Not marking the Secret; delete the file." >&2
  exit 1
fi

kubectl -n "$NS" annotate secret "$NAME" \
  helm.sh/resource-policy=keep \
  sealedsecrets.bitnami.com/managed=true \
  --overwrite >/dev/null

echo "✅ Wrote $OUT (safe to commit). The password is unchanged until it is merged."
echo "   Save the new password in your password manager now."
