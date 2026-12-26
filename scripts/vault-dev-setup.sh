#!/usr/bin/env bash
# Creates the Vault side of this project: the two KV secrets, the two policies, and the
# Kubernetes auth roles the pod annotations ask for. Run it against a Vault you can reach
# with the vault CLI (VAULT_ADDR + VAULT_TOKEN set), with the Kubernetes auth method
# already enabled - see README "Kubernetes" for that prerequisite.
#
#   VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=root ./scripts/vault-dev-setup.sh
#
# Anything you do not pass in is generated. Values are printed once at the end so you can
# save them; nothing is written into the repository.
set -euo pipefail

NAMESPACE=${NAMESPACE:-micro2}
PG_USER=${PG_USER:-app}
PG_PASSWORD=${PG_PASSWORD:-$(openssl rand -hex 16)}
JWT_SECRET=${JWT_SECRET:-$(openssl rand -hex 32)}
INTERNAL_TOKEN=${INTERNAL_TOKEN:-$(openssl rand -hex 32)}
SERVICE_ACCOUNTS="postgres,user-service,product-service,order-service,notification-service"

command -v vault >/dev/null || { echo "vault CLI not found on PATH" >&2; exit 1; }
[ -n "${VAULT_ADDR:-}" ] || { echo "VAULT_ADDR is not set" >&2; exit 1; }

echo "==> writing secrets (kv v2 at secret/)"
vault kv put secret/postgres POSTGRES_USER="$PG_USER" POSTGRES_PASSWORD="$PG_PASSWORD" >/dev/null
vault kv put secret/shared JWT_SECRET="$JWT_SECRET" INTERNAL_TOKEN="$INTERNAL_TOKEN" >/dev/null

echo "==> writing policies"
vault policy write postgres-access - >/dev/null <<'POLICY'
path "secret/data/postgres" { capabilities = ["read"] }
path "secret/data/shared"   { capabilities = ["read"] }
POLICY
vault policy write gateway - >/dev/null <<'POLICY'
path "secret/data/shared" { capabilities = ["read"] }
POLICY

echo "==> writing Kubernetes auth roles"
# Every service that reads the database, plus postgres itself, authenticates as postgres-access.
vault write auth/kubernetes/role/postgres-access \
  bound_service_account_names="$SERVICE_ACCOUNTS" \
  bound_service_account_namespaces="$NAMESPACE" \
  policies=postgres-access \
  ttl=1h >/dev/null
# The gateway only ever needs the JWT secret and the internal token.
vault write auth/kubernetes/role/gateway \
  bound_service_account_names="gateway" \
  bound_service_account_namespaces="$NAMESPACE" \
  policies=gateway \
  ttl=1h >/dev/null

cat <<INFO

Done. Save these somewhere safe - they are not stored anywhere else:

  POSTGRES_USER=$PG_USER
  POSTGRES_PASSWORD=$PG_PASSWORD
  JWT_SECRET=$JWT_SECRET
  INTERNAL_TOKEN=$INTERNAL_TOKEN

If the pods were already running before this, restart them so the agent re-renders:
  kubectl rollout restart deployment,statefulset -n $NAMESPACE
INFO
