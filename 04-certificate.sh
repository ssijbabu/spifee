#!/usr/bin/env bash
# TLS certificate for the SPIRE OIDC discovery endpoint (https://$OIDC_FQDN), kept in Azure Key Vault.
#
#   - Key Vault $KV (RBAC authorization)
#   - AKS Key Vault provider add-on (Secrets Store CSI driver) with auto-rotation every 2 minutes
#   - $OIDC_UAMI: the identity the CSI driver uses to read the certificate. It logs in through AKS
#     workload identity federation (issuer = AKS OIDC issuer, subject = spire:spire-oidc), so no
#     secret is involved. Role: Key Vault Secrets User on the vault.
#   - the certificate $KV_CERT_NAME, from one of:
#       CERT_PFX=/path/cert.pfx (or .pem with key)  import an existing certificate
#                                                   (CERT_PFX_PASSWORD only if the file is encrypted)
#       KV_CERT_ISSUER=<issuer>                     Key Vault issues and auto-renews it through a CA
#                                                   issuer already configured in the vault
#                                                   (az keyvault certificate issuer create ...)
#       neither                                     use the certificate already in the vault
#
# Entra fetches https://$OIDC_FQDN/.well-known/openid-configuration and only trusts certificates from
# a public CA, so a self-signed or private-CA certificate makes the token exchange fail.
# Re-running is safe.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

ME_OID=$(az ad signed-in-user show --query id -o tsv)

# ---- Key Vault ---------------------------------------------------------------------------------
if ! az keyvault show -n "$KV" -o none 2>/dev/null; then
  az keyvault create -g "$RG" -n "$KV" -l "$LOCATION" --enable-rbac-authorization true -o none
fi
KV_ID=$(az keyvault show -n "$KV" --query id -o tsv)

# ---- AKS Key Vault provider add-on (CSI driver) with rotation --------------------------------------
if [ "$(az aks show -g "$RG" -n "$AKS" --query 'addonProfiles.azureKeyvaultSecretsProvider.enabled' -o tsv)" != "true" ]; then
  az aks enable-addons -g "$RG" -n "$AKS" --addons azure-keyvault-secrets-provider \
    --enable-secret-rotation --rotation-poll-interval 2m -o none
fi

# ---- identity used by the CSI driver for spire-oidc ------------------------------------------------
az identity show -g "$RG" -n "$OIDC_UAMI" -o none 2>/dev/null || \
  az identity create -g "$RG" -n "$OIDC_UAMI" -l "$LOCATION" -o none
OIDC_UAMI_PID=$(az identity show -g "$RG" -n "$OIDC_UAMI" --query principalId -o tsv)

AKS_OIDC_ISSUER=$(az aks show -g "$RG" -n "$AKS" --query oidcIssuerProfile.issuerUrl -o tsv)
az identity federated-credential create -g "$RG" --identity-name "$OIDC_UAMI" -n spire-oidc-aks \
  --issuer "$AKS_OIDC_ISSUER" \
  --subject system:serviceaccount:spire:spire-oidc \
  --audiences api://AzureADTokenExchange -o none

# The private key is read as a Key Vault secret -> Key Vault Secrets User (read-only).
az role assignment create --assignee-object-id "$OIDC_UAMI_PID" --assignee-principal-type ServicePrincipal \
  --role "Key Vault Secrets User" --scope "$KV_ID" -o none
# You (the operator) import or create the certificate.
az role assignment create --assignee-object-id "$ME_OID" --assignee-principal-type User \
  --role "Key Vault Certificates Officer" --scope "$KV_ID" -o none

# Role assignments take a moment to apply to the data plane.
for i in $(seq 1 30); do
  az keyvault certificate list --vault-name "$KV" -o none 2>/dev/null && break
  sleep 10
done

# ---- the certificate ----------------------------------------------------------------------------
if [ -n "${CERT_PFX:-}" ]; then
  az keyvault certificate import --vault-name "$KV" -n "$KV_CERT_NAME" -f "$CERT_PFX" \
    ${CERT_PFX_PASSWORD:+--password "$CERT_PFX_PASSWORD"} -o none
elif ! az keyvault certificate show --vault-name "$KV" -n "$KV_CERT_NAME" -o none 2>/dev/null; then
  if [ -z "${KV_CERT_ISSUER:-}" ]; then
    cat >&2 <<EOM
No certificate "$KV_CERT_NAME" in Key Vault "$KV" yet. Provide one of:
  CERT_PFX=/path/to/$OIDC_FQDN.pfx ./04-certificate.sh        # import an existing public certificate
  KV_CERT_ISSUER=<issuer-name> ./04-certificate.sh            # Key Vault issues it via a CA issuer
EOM
    exit 1
  fi
  POLICY=$(mktemp)
  trap 'rm -f "$POLICY"' EXIT
  cat > "$POLICY" <<EOP
{
  "issuerParameters": { "name": "${KV_CERT_ISSUER}" },
  "keyProperties": { "exportable": true, "keyType": "RSA", "keySize": 2048, "reuseKey": false },
  "secretProperties": { "contentType": "application/x-pkcs12" },
  "x509CertificateProperties": {
    "subject": "CN=${OIDC_FQDN}",
    "subjectAlternativeNames": { "dnsNames": ["${OIDC_FQDN}"] },
    "keyUsage": ["digitalSignature", "keyEncipherment"],
    "ekus": ["1.3.6.1.5.5.7.3.1"],
    "validityInMonths": 6
  },
  "lifetimeActions": [ { "trigger": { "lifetimePercentage": 70 }, "action": { "actionType": "AutoRenew" } } ]
}
EOP
  az keyvault certificate create --vault-name "$KV" -n "$KV_CERT_NAME" --policy @"$POLICY" -o none
  echo "Waiting for the CA to issue the certificate..."
  for i in $(seq 1 60); do
    st=$(az keyvault certificate pending show --vault-name "$KV" -n "$KV_CERT_NAME" --query status -o tsv 2>/dev/null || echo completed)
    [ "$st" = "completed" ] && break
    [ "$st" = "failed" ] && { az keyvault certificate pending show --vault-name "$KV" -n "$KV_CERT_NAME" -o json >&2; exit 1; }
    sleep 20
  done
fi

# ---- verify: hostname and issuer ---------------------------------------------------------------
CERT=$(mktemp -u)   # path only: download refuses to overwrite an existing file
az keyvault certificate download --vault-name "$KV" -n "$KV_CERT_NAME" -f "$CERT" -e PEM
SUBJECT=$(openssl x509 -in "$CERT" -noout -subject | sed 's/^subject= *//')
ISSUER=$(openssl x509 -in "$CERT" -noout -issuer | sed 's/^issuer= *//')
SANS=$(openssl x509 -in "$CERT" -noout -text | grep -A1 'Subject Alternative Name' | tail -1 | tr -d ' ')
EXPIRES=$(openssl x509 -in "$CERT" -noout -enddate | cut -d= -f2)
rm -f "$CERT"
echo "certificate: subject=$SUBJECT"
echo "             issuer=$ISSUER"
echo "             SANs=$SANS  expires=$EXPIRES"
case ",$SANS," in
  *",DNS:${OIDC_FQDN},"*) ;;
  *) echo "ERROR: certificate does not cover ${OIDC_FQDN}" >&2; exit 1 ;;
esac
if [ "$SUBJECT" = "$ISSUER" ]; then
  echo "WARNING: self-signed certificate. Entra will reject it; the token exchange will fail." >&2
fi

# ---- DNS ----------------------------------------------------------------------------------------
TARGET=$(dig +short CNAME "$OIDC_FQDN" | sed 's/\.$//')
if [ "$TARGET" = "$OIDC_LB_FQDN" ]; then
  echo "DNS: ${OIDC_FQDN} -> CNAME ${OIDC_LB_FQDN} (ok)"
else
  echo "DNS: create this record with your DNS provider:"
  echo "     ${OIDC_FQDN}.  CNAME  ${OIDC_LB_FQDN}."
fi
