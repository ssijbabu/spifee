#!/usr/bin/env bash
# Builds and pushes the demo workload image, gives the workload the SPIFFE ID used as the
# federated credential subject, and deploys it. Re-running is safe.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh
export TENANT_ID=$(az account show --query tenantId -o tsv)
export UAMI_CLIENT_ID=$(az identity show -g "$RG" -n "$UAMI" --query clientId -o tsv)
export PG_FQDN=$(az postgres flexible-server show -g "$RG" -n "$PG" --query fullyQualifiedDomainName -o tsv)
export ACR APP_NS APP_SA UAMI PG_DB

# ACR login uses the signed-in Entra identity (no registry password).
az acr login -n "$ACR"
docker buildx build --platform linux/amd64 -t "${ACR}.azurecr.io/spiffe-pg-demo:v1" --push app

srv() { kubectl exec -n spire spire-server-0 -c spire-server -- /opt/spire/bin/spire-server "$@"; }
srv entry show -spiffeID "$APP_SPIFFE_ID" | grep -q 'Entry ID' || \
srv entry create \
  -spiffeID "$APP_SPIFFE_ID" \
  -parentID "spiffe://${TRUST_DOMAIN}/ns/spire/sa/spire-agent" \
  -selector "k8s:ns:${APP_NS}" -selector "k8s:sa:${APP_SA}"

envsubst '${APP_NS} ${APP_SA} ${ACR} ${TENANT_ID} ${UAMI_CLIENT_ID} ${PG_FQDN} ${UAMI} ${PG_DB}' \
  < k8s/app/demo.yaml | kubectl apply -f -
kubectl rollout status -n "$APP_NS" deployment/spiffe-pg-demo --timeout=180s
