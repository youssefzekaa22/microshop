#!/bin/sh
# One-shot bootstrap for a local cluster: make sure Vault is reachable, load the secrets and
# roles this project needs, then restart the workloads so the agent re-renders them.
# The Vault install itself is a prerequisite - see README "Kubernetes".
set -e

kubectl get namespace vault >/dev/null 2>&1 || {
  echo "Vault is not installed. Install it first (README -> Kubernetes), then re-run." >&2
  exit 1
}

kubectl wait --for=condition=ready pod/vault-0 -n vault --timeout=180s

# Port-forward so the setup script can talk to the API without an ingress.
kubectl port-forward -n vault svc/vault 8200:8200 >/dev/null 2>&1 &
PF_PID=$!
trap 'kill $PF_PID 2>/dev/null || true' EXIT
sleep 3

VAULT_ADDR=${VAULT_ADDR:-http://127.0.0.1:8200} ./scripts/vault-dev-setup.sh

# Re-run case: make already-running pods re-render their secrets. On a first install
# there is nothing to restart yet.
kubectl rollout restart deployment,statefulset -n micro2 2>/dev/null || true
