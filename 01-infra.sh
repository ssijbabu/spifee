#!/usr/bin/env bash
# Creates the Azure resources:
#   - resource group, ACR (admin user disabled)
#   - AKS with OIDC issuer + workload identity (used by the SPIRE server to reach Postgres)
#   - Postgres Flexible Server: Entra auth only, password auth disabled, signed-in user as Entra admin,
#     databases "appdb" (workload) and "spire" (SPIRE server datastore)
#   - user-assigned managed identities: id-spiffe-workload (workload), id-spire-server (SPIRE server)
# No passwords or client secrets anywhere.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

ME_OID=$(az ad signed-in-user show --query id -o tsv)
ME_UPN=$(az ad signed-in-user show --query userPrincipalName -o tsv)

az group create -n "$RG" -l "$LOCATION" -o none

az acr create -g "$RG" -n "$ACR" --sku Basic --admin-enabled false -o none

# AKS uses its own system-assigned managed identity; the kubelet identity pulls from ACR (no pull secrets).
# Standard_D2s_v4: this subscription has no DSv5 quota.
az aks create -g "$RG" -n "$AKS" -l "$LOCATION" \
  --node-count 2 --node-vm-size Standard_D2s_v4 \
  --enable-managed-identity --attach-acr "$ACR" \
  --enable-oidc-issuer --enable-workload-identity \
  --generate-ssh-keys -o none &
AKS_PID=$!

# Public access is enabled but gated by firewall rules (see 03-postgres.sh); with no rules nothing can connect.
az postgres flexible-server create -g "$RG" -n "$PG" -l "$LOCATION" \
  --tier Burstable --sku-name Standard_B1ms --storage-size 32 --version 16 \
  --microsoft-entra-auth Enabled --password-auth Disabled \
  --admin-object-id "$ME_OID" --admin-display-name "$ME_UPN" --admin-type User \
  --public-access Enabled --yes -o none &
PG_PID=$!

az identity create -g "$RG" -n "$UAMI" -l "$LOCATION" -o none
az identity create -g "$RG" -n "$SPIRE_UAMI" -l "$LOCATION" -o none

wait $AKS_PID
wait $PG_PID
az postgres flexible-server db create -g "$RG" -s "$PG" -d "$PG_DB" -o none
az postgres flexible-server db create -g "$RG" -s "$PG" -d "$SPIRE_DB" -o none

az aks get-credentials -g "$RG" -n "$AKS" --overwrite-existing
echo "infra done"
