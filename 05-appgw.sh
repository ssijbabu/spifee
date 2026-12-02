#!/usr/bin/env bash
# Application Gateway: the only public entry point, for the SPIRE OIDC discovery endpoint.
#
#   Entra ──HTTPS──► Application Gateway (public IP, listener $OIDC_FQDN:443, Key Vault certificate)
#                    only /.well-known/openid-configuration and /keys are routed; anything else → 502
#        ──HTTP 8080──► internal load balancer $OIDC_ILB_IP (AKS VNet, via peering) ──► spire-oidc
#
#   - $APPGW_VNET ($APPGW_VNET_PREFIX), peered both ways with the AKS VNet
#   - Standard public IP with DNS label $APPGW_DNS_LABEL → point $OIDC_FQDN at $OIDC_EDGE_FQDN (CNAME)
#   - Application Gateway Standard_v2 with managed identity $APPGW_UAMI, which reads the certificate
#     from Key Vault (versionless secret ID: renewed versions are picked up automatically, ~every 4 h)
#   - health probe GET /keys with Host $OIDC_FQDN (spire-oidc rejects other host names)
# Needs 04-certificate.sh first. Re-running is safe.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

NODE_RG=$(az aks show -g "$RG" -n "$AKS" --query nodeResourceGroup -o tsv)
AKS_VNET_ID=$(az network vnet list -g "$NODE_RG" --query "[0].id" -o tsv)
AKS_VNET_NAME=$(az network vnet list -g "$NODE_RG" --query "[0].name" -o tsv)

# ---- network: gateway VNet, peering, public IP ----------------------------------------------------
az network vnet show -g "$RG" -n "$APPGW_VNET" -o none 2>/dev/null || \
  az network vnet create -g "$RG" -n "$APPGW_VNET" -l "$LOCATION" \
    --address-prefixes "$APPGW_VNET_PREFIX" --subnet-name snet-appgw --subnet-prefixes "$APPGW_VNET_PREFIX" -o none
APPGW_VNET_ID=$(az network vnet show -g "$RG" -n "$APPGW_VNET" --query id -o tsv)

az network vnet peering show -g "$RG" --vnet-name "$APPGW_VNET" -n appgw-to-aks -o none 2>/dev/null || \
  az network vnet peering create -g "$RG" --vnet-name "$APPGW_VNET" -n appgw-to-aks \
    --remote-vnet "$AKS_VNET_ID" --allow-vnet-access -o none
az network vnet peering show -g "$NODE_RG" --vnet-name "$AKS_VNET_NAME" -n aks-to-appgw -o none 2>/dev/null || \
  az network vnet peering create -g "$NODE_RG" --vnet-name "$AKS_VNET_NAME" -n aks-to-appgw \
    --remote-vnet "$APPGW_VNET_ID" --allow-vnet-access -o none

az network public-ip show -g "$RG" -n "pip-$APPGW" -o none 2>/dev/null || \
  az network public-ip create -g "$RG" -n "pip-$APPGW" -l "$LOCATION" \
    --sku Standard --allocation-method Static --dns-name "$APPGW_DNS_LABEL" -o none

# ---- Application Gateway ------------------------------------------------------------------------
SID=$(az keyvault certificate show --vault-name "$KV" -n "$KV_CERT_NAME" --query sid -o tsv)
SECRET_ID=${SID%/*}     # drop the version so renewals are picked up automatically
APPGW_UAMI_ID=$(az identity show -g "$RG" -n "$APPGW_UAMI" --query id -o tsv)

if ! az network application-gateway show -g "$RG" -n "$APPGW" -o none 2>/dev/null; then
  az network application-gateway create -g "$RG" -n "$APPGW" -l "$LOCATION" \
    --sku Standard_v2 --capacity 1 \
    --vnet-name "$APPGW_VNET" --subnet snet-appgw \
    --public-ip-address "pip-$APPGW" \
    --identity "$APPGW_UAMI_ID" --key-vault-secret-id "$SECRET_ID" \
    --frontend-port 443 \
    --servers "$OIDC_ILB_IP" --http-settings-port 8080 --http-settings-protocol Http \
    --priority 100 -o none
fi

GW=(-g "$RG" --gateway-name "$APPGW")
LISTENER=$(az network application-gateway http-listener list "${GW[@]}" --query "[0].name" -o tsv)
SETTINGS=$(az network application-gateway http-settings list "${GW[@]}" --query "[0].name" -o tsv)
POOL=$(az network application-gateway address-pool list "${GW[@]}" --query "[?name!='deny'] | [0].name" -o tsv)
RULE=$(az network application-gateway rule list "${GW[@]}" --query "[0].name" -o tsv)

# Listener only answers for the issuer's host name.
az network application-gateway http-listener update "${GW[@]}" -n "$LISTENER" --host-name "$OIDC_FQDN" -o none

# Probe the real endpoint with the right Host header.
az network application-gateway probe show "${GW[@]}" -n oidc-keys -o none 2>/dev/null || \
  az network application-gateway probe create "${GW[@]}" -n oidc-keys --protocol Http \
    --host "$OIDC_FQDN" --path /keys --interval 30 --timeout 30 --threshold 3 \
    --match-status-codes 200-399 -o none
az network application-gateway http-settings update "${GW[@]}" -n "$SETTINGS" \
  --port 8080 --protocol Http --host-name "$OIDC_FQDN" --probe oidc-keys -o none

# Route only the two OIDC paths; everything else goes to an empty pool (502).
az network application-gateway address-pool show "${GW[@]}" -n deny -o none 2>/dev/null || \
  az network application-gateway address-pool create "${GW[@]}" -n deny -o none
az network application-gateway url-path-map show "${GW[@]}" -n oidc-paths -o none 2>/dev/null || \
  az network application-gateway url-path-map create "${GW[@]}" -n oidc-paths --rule-name oidc \
    --paths /.well-known/openid-configuration /keys \
    --address-pool "$POOL" --http-settings "$SETTINGS" \
    --default-address-pool deny --default-http-settings "$SETTINGS" -o none
az network application-gateway rule update "${GW[@]}" -n "$RULE" \
  --rule-type PathBasedRouting --url-path-map oidc-paths -o none

# ---- summary + DNS ------------------------------------------------------------------------------
PIP=$(az network public-ip show -g "$RG" -n "pip-$APPGW" --query ipAddress -o tsv)
echo "Application Gateway $APPGW: public IP $PIP ($OIDC_EDGE_FQDN) → $OIDC_ILB_IP:8080"
TARGET=$(dig +short CNAME "$OIDC_FQDN" | sed 's/\.$//')
if [ "$TARGET" = "$OIDC_EDGE_FQDN" ]; then
  echo "DNS: ${OIDC_FQDN} -> CNAME ${OIDC_EDGE_FQDN} (ok)"
else
  echo "DNS: create this record with your DNS provider:"
  echo "     ${OIDC_FQDN}.  CNAME  ${OIDC_EDGE_FQDN}."
fi
echo "Backend health (healthy once 06-spire.sh has deployed spire-oidc):"
az network application-gateway show-backend-health -g "$RG" -n "$APPGW" \
  --query "backendAddressPools[].backendHttpSettingsCollection[].servers[].{address:address,health:health}" -o table || true
