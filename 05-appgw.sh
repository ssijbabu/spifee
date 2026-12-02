#!/usr/bin/env bash
# Application Gateway: the only public entry point, for the SPIRE OIDC discovery endpoint.
#
#   Entra ──HTTPS──► Application Gateway (public IP, listener $OIDC_FQDN:443, keyless TLS)
#                    each handshake is signed in Managed HSM $MHSM with the non-exportable key $MHSM_KEY
#                    only /.well-known/openid-configuration and /keys are routed; anything else → 502
#        ──HTTP 8080──► internal load balancer $OIDC_ILB_IP (AKS VNet, via peering) ──► spire-oidc
#
#   - $APPGW_VNET ($APPGW_VNET_PREFIX), peered both ways with the AKS VNet
#   - Standard public IP with DNS label $APPGW_DNS_LABEL → point $OIDC_FQDN at $OIDC_EDGE_FQDN (CNAME)
#   - Application Gateway Standard_v2 with managed identity $APPGW_UAMI (Managed HSM Crypto User on the key)
#   - health probe GET /keys with Host $OIDC_FQDN (spire-oidc rejects other host names)
#   - the TLS certificate = hsm { keyId, publicCertData }, set through the ARM API (2026-07-01) with
#     tools/appgw-keyless.py: the Azure CLI (API 2024-10-01) can't see that setting and would drop it on
#     any gateway update, so the CLI configures the gateway only when this script creates it.
# Needs 04-certificate.sh first (Managed HSM key + $CERT_DIR/$OIDC_FQDN.pem). Re-running is safe.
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
CHAIN="$CERT_DIR/$OIDC_FQDN.pem"
[ -f "$CHAIN" ] || { echo "Missing $CHAIN: run 04-certificate.sh with CERT_CHAIN first." >&2; exit 1; }
KEY_URI="https://${MHSM}.managedhsm.azure.net/keys/${MHSM_KEY}"
APPGW_UAMI_ID=$(az identity show -g "$RG" -n "$APPGW_UAMI" --query id -o tsv)

if ! az network application-gateway show -g "$RG" -n "$APPGW" -o none 2>/dev/null; then
  # Created with a plain listener on :443; the keyless HTTPS certificate is attached below.
  az network application-gateway create -g "$RG" -n "$APPGW" -l "$LOCATION" \
    --sku Standard_v2 --capacity 1 \
    --vnet-name "$APPGW_VNET" --subnet snet-appgw \
    --public-ip-address "pip-$APPGW" \
    --identity "$APPGW_UAMI_ID" \
    --frontend-port 443 \
    --servers "$OIDC_ILB_IP" --http-settings-port 8080 --http-settings-protocol Http \
    --priority 100 -o none

  GW=(-g "$RG" --gateway-name "$APPGW")
  LISTENER=$(az network application-gateway http-listener list "${GW[@]}" --query "[0].name" -o tsv)
  SETTINGS=$(az network application-gateway http-settings list "${GW[@]}" --query "[0].name" -o tsv)
  POOL=$(az network application-gateway address-pool list "${GW[@]}" --query "[0].name" -o tsv)
  RULE=$(az network application-gateway rule list "${GW[@]}" --query "[0].name" -o tsv)

  # Listener only answers for the issuer's host name.
  az network application-gateway http-listener update "${GW[@]}" -n "$LISTENER" --host-name "$OIDC_FQDN" -o none

  # Probe the real endpoint with the right Host header.
  az network application-gateway probe create "${GW[@]}" -n oidc-keys --protocol Http \
    --host "$OIDC_FQDN" --path /keys --interval 30 --timeout 30 --threshold 3 \
    --match-status-codes 200-399 -o none
  az network application-gateway http-settings update "${GW[@]}" -n "$SETTINGS" \
    --port 8080 --protocol Http --host-name "$OIDC_FQDN" --probe oidc-keys -o none

  # Route only the two OIDC paths; everything else goes to an empty pool (502).
  az network application-gateway address-pool create "${GW[@]}" -n deny -o none
  az network application-gateway url-path-map create "${GW[@]}" -n oidc-paths --rule-name oidc \
    --paths /.well-known/openid-configuration /keys \
    --address-pool "$POOL" --http-settings "$SETTINGS" \
    --default-address-pool deny --default-http-settings "$SETTINGS" -o none
  az network application-gateway rule update "${GW[@]}" -n "$RULE" \
    --rule-type PathBasedRouting --url-path-map oidc-paths -o none
else
  echo "Gateway $APPGW exists: CLI configuration skipped (the CLI would drop the keyless certificate)."
fi

# Keyless TLS certificate (Managed HSM key + public certificate) through the ARM API.
SUB=$(az account show --query id -o tsv)
URL="https://management.azure.com/subscriptions/$SUB/resourceGroups/$RG/providers/Microsoft.Network/applicationGateways/$APPGW?api-version=2026-07-01"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
az rest --method get --url "$URL" > "$TMP/gw.json"
if [ "$(python3 tools/appgw-keyless.py "$TMP/gw.json" "${APPGW}SslCert" "$KEY_URI" "$CHAIN" "$TMP/put.json")" = "changed" ]; then
  echo "Attaching keyless certificate ${APPGW}SslCert → $KEY_URI ..."
  az rest --method put --url "$URL" --body @"$TMP/put.json" -o none
  for i in $(seq 1 60); do
    [ "$(az rest --method get --url "$URL" --query properties.provisioningState -o tsv)" = "Succeeded" ] && break
    sleep 15
  done
else
  echo "Keyless certificate already in place."
fi
az rest --method get --url "$URL" \
  --query "properties.sslCertificates[].{cert:name,hsmKey:properties.hsm.keyId}" -o table

# ---- summary + DNS ------------------------------------------------------------------------------
PIP=$(az network public-ip show -g "$RG" -n "pip-$APPGW" --query ipAddress -o tsv)
echo "Application Gateway $APPGW: public IP $PIP ($OIDC_EDGE_FQDN) → $OIDC_ILB_IP:8080"
TARGET=$(dig +short CNAME "$OIDC_FQDN" | sed 's/\.$//')
if [ "$OIDC_FQDN" = "$OIDC_EDGE_FQDN" ]; then
  echo "DNS: ${OIDC_FQDN} is the gateway's own Azure DNS name (no CNAME needed)"
elif [ "$TARGET" = "$OIDC_EDGE_FQDN" ]; then
  echo "DNS: ${OIDC_FQDN} -> CNAME ${OIDC_EDGE_FQDN} (ok)"
else
  echo "DNS: create this record with your DNS provider:"
  echo "     ${OIDC_FQDN}.  CNAME  ${OIDC_EDGE_FQDN}."
fi
echo "Backend health (healthy once 06-spire.sh has deployed spire-oidc):"
az network application-gateway show-backend-health -g "$RG" -n "$APPGW" \
  --query "backendAddressPools[].backendHttpSettingsCollection[].servers[].{address:address,health:health}" -o table || true
