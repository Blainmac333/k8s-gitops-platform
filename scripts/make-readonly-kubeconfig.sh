#!/usr/bin/env bash
# Writes a read-only kubeconfig for AI assistants (see infra/ai-readonly/rbac.yaml).
# Run on the Pi after platform.yml has applied the RBAC:
#
#   scripts/make-readonly-kubeconfig.sh                 # -> ~/.kube/ai-readonly.yaml, server 127.0.0.1
#   scripts/make-readonly-kubeconfig.sh 192.168.1.x     # server = Pi LAN IP, for use from a laptop
#
# Then point Claude Code at it:  export KUBECONFIG=~/.kube/ai-readonly.yaml
# The file holds a token: keep it chmod 600 and never commit it.
set -euo pipefail

SERVER_HOST="${1:-127.0.0.1}"
OUT="${OUT:-$HOME/.kube/ai-readonly.yaml}"
ADMIN_KUBECONFIG="${ADMIN_KUBECONFIG:-$HOME/.kube/config}"
NS=ai-readonly
SECRET=ai-readonly-token

k() { kubectl --kubeconfig "$ADMIN_KUBECONFIG" "$@"; }

TOKEN=""
for _ in $(seq 1 15); do
  TOKEN=$(k -n "$NS" get secret "$SECRET" -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)
  [ -n "$TOKEN" ] && break
  sleep 2
done
if [ -z "$TOKEN" ]; then
  echo "No token in $NS/$SECRET. Has platform.yml applied infra/ai-readonly/rbac.yaml?" >&2
  exit 1
fi
CA=$(k -n "$NS" get secret "$SECRET" -o jsonpath='{.data.ca\.crt}')

mkdir -p "$(dirname "$OUT")"
umask 077
cat > "$OUT" <<KUBECONFIG
apiVersion: v1
kind: Config
clusters:
  - name: pi-k3s
    cluster:
      server: https://${SERVER_HOST}:6443
      certificate-authority-data: ${CA}
users:
  - name: ai-readonly
    user:
      token: ${TOKEN}
contexts:
  - name: ai-readonly
    context:
      cluster: pi-k3s
      user: ai-readonly
current-context: ai-readonly
KUBECONFIG
chmod 600 "$OUT"
echo "Wrote $OUT"

# Prove it is read-only. Each line should say what's expected.
kc() { kubectl --kubeconfig "$OUT" "$@"; }
echo "list pods (expect yes):        $(kc auth can-i list pods -A)"
echo "read pod logs (expect yes):    $(kc auth can-i get pods --subresource=log -n qr)"
echo "read secrets (expect no):      $(kc auth can-i get secrets -n qr || true)"
echo "delete pods (expect no):       $(kc auth can-i delete pods -n qr || true)"
echo "exec into pods (expect no):    $(kc auth can-i create pods --subresource=exec -n qr || true)"
echo "patch deployments (expect no): $(kc auth can-i patch deployments -n qr || true)"
