#!/usr/bin/env bash
# Keyless TLS key and certificate for the SPIRE OIDC discovery endpoint (https://$OIDC_FQDN).
# The private key is created inside Azure Key Vault Managed HSM, is non-exportable, and never leaves it:
# Application Gateway asks the HSM to sign each TLS handshake (05-appgw.sh).
#
#   1. Managed HSM $MHSM. A new HSM must be activated by downloading its security domain, wrapped with
#      three RSA public keys you control (any two can recover the HSM):
#        SD_CERTS="sd0.cer sd1.cer sd2.cer" SD_OUT=/secure/place/sd.json ./04-certificate.sh
#      Keep SD_OUT and the three private keys outside this repo, apart and offline.
#   2. You (the operator): Managed HSM Crypto User on /keys. Key $MHSM_KEY: RSA-HSM 2048, sign/verify only.
#   3. $APPGW_UAMI: Managed HSM Crypto User on /keys/$MHSM_KEY only.
#   4. A CSR for $OIDC_FQDN signed in the HSM (tools/hsm-csr) → $CERT_DIR/$OIDC_FQDN.csr
#      → have a public CA issue a certificate for it, then run again with:
#        CERT_CHAIN=/path/chain.pem ./04-certificate.sh
#   5. The chain is checked (host name, public CA, public key = the HSM key) and saved as
#      $CERT_DIR/$OIDC_FQDN.pem for 05-appgw.sh. It holds no private key.
#
# Managed HSM costs about USD 3.20/hour (centralus) from creation until deletion. Re-running is safe.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

ME_OID=$(az ad signed-in-user show --query id -o tsv)
mkdir -p "$CERT_DIR"
CSR="$CERT_DIR/$OIDC_FQDN.csr"
CHAIN_OUT="$CERT_DIR/$OIDC_FQDN.pem"
KEY_URI="https://${MHSM}.managedhsm.azure.net/keys/${MHSM_KEY}"
pubkey_fp() { openssl "$1" -in "$2" -noout -pubkey | openssl pkey -pubin -outform DER 2>/dev/null | shasum -a 256 | cut -d' ' -f1; }

# ---- 1. Managed HSM ---------------------------------------------------------------------------
if ! az keyvault show --hsm-name "$MHSM" -o none 2>/dev/null; then
  echo "Creating Managed HSM $MHSM (takes about 20 minutes)..."
  az keyvault create --hsm-name "$MHSM" -g "$RG" -l "$LOCATION" --sku Standard_B1 \
    --administrators "$ME_OID" --retention-days 7 -o none
fi
ACT=$(az keyvault show --hsm-name "$MHSM" --query properties.securityDomainProperties.activationStatus -o tsv)
if [ "$ACT" != "Active" ]; then
  if [ -z "${SD_CERTS:-}" ] || [ -z "${SD_OUT:-}" ]; then
    cat >&2 <<EOM
Managed HSM $MHSM is not activated. Create three RSA key pairs somewhere safe, then run:
  SD_CERTS="sd0.cer sd1.cer sd2.cer" SD_OUT=/secure/place/$MHSM-security-domain.json ./04-certificate.sh
(for i in 0 1 2; do openssl req -newkey rsa:2048 -nodes -keyout sd\$i.key -x509 -days 3650 -out sd\$i.cer -subj /CN=mhsm-sd-\$i; done)
EOM
    exit 1
  fi
  # shellcheck disable=SC2086
  az keyvault security-domain download --hsm-name "$MHSM" --sd-wrapping-keys $SD_CERTS --sd-quorum 2 \
    --security-domain-file "$SD_OUT" -o none
  for i in $(seq 1 40); do
    ACT=$(az keyvault show --hsm-name "$MHSM" --query properties.securityDomainProperties.activationStatus -o tsv)
    [ "$ACT" = "Active" ] && break; sleep 15
  done
  [ "$ACT" = "Active" ] || { echo "HSM activation did not finish" >&2; exit 1; }
fi

# ---- 2. operator access + the key -------------------------------------------------------------
role() {  # role <principal-id> <type> <scope>   (Managed HSM local RBAC, idempotent)
  [ -n "$(az keyvault role assignment list --hsm-name "$MHSM" --scope "$3" --assignee-object-id "$1" \
          --role "Managed HSM Crypto User" --query "[0].id" -o tsv 2>/dev/null)" ] && return 0
  az keyvault role assignment create --hsm-name "$MHSM" --role "Managed HSM Crypto User" --scope "$3" \
    --assignee-object-id "$1" --assignee-principal-type "$2" -o none
}
role "$ME_OID" User /keys

if ! az keyvault key show --hsm-name "$MHSM" -n "$MHSM_KEY" -o none 2>/dev/null; then
  for i in $(seq 1 20); do   # local RBAC takes a moment to apply
    az keyvault key create --hsm-name "$MHSM" -n "$MHSM_KEY" --kty RSA-HSM --size 2048 --ops sign verify -o none 2>/dev/null && break
    sleep 15
  done
fi
EXPORTABLE=$(az keyvault key show --hsm-name "$MHSM" -n "$MHSM_KEY" --query attributes.exportable -o tsv)
[ "$EXPORTABLE" = "false" ] || { echo "ERROR: key $MHSM_KEY is exportable" >&2; exit 1; }
echo "key: $KEY_URI (RSA-HSM, non-exportable)"

# ---- 3. Application Gateway's identity: sign with this one key -------------------------------------
az identity show -g "$RG" -n "$APPGW_UAMI" -o none 2>/dev/null || \
  az identity create -g "$RG" -n "$APPGW_UAMI" -l "$LOCATION" -o none
role "$(az identity show -g "$RG" -n "$APPGW_UAMI" --query principalId -o tsv)" ServicePrincipal "/keys/$MHSM_KEY"

# ---- 4. CSR signed in the HSM ------------------------------------------------------------------
(cd tools/hsm-csr && go run . -key "$KEY_URI" -cn "$OIDC_FQDN" -out "../../$CSR")
openssl req -in "$CSR" -noout -verify >/dev/null

# ---- 5. the issued certificate ------------------------------------------------------------------
if [ -z "${CERT_CHAIN:-}" ]; then
  if [ -f "$CHAIN_OUT" ] && [ "$(pubkey_fp x509 "$CHAIN_OUT")" = "$(pubkey_fp req "$CSR")" ]; then
    echo "certificate: $CHAIN_OUT already matches the HSM key"
    exit 0
  fi
  echo "Next: have a public CA issue a certificate for $CSR (host $OIDC_FQDN), then run:"
  echo "  CERT_CHAIN=/path/chain.pem ./04-certificate.sh"
  exit 0
fi
SUBJECT=$(openssl x509 -in "$CERT_CHAIN" -noout -subject | sed 's/^subject= *//')
ISSUER=$(openssl x509 -in "$CERT_CHAIN" -noout -issuer | sed 's/^issuer= *//')
SANS=$(openssl x509 -in "$CERT_CHAIN" -noout -text | grep -A1 'Subject Alternative Name' | tail -1 | tr -d ' ')
case ",$SANS," in *",DNS:${OIDC_FQDN},"*) ;; *) echo "ERROR: certificate does not cover ${OIDC_FQDN}" >&2; exit 1 ;; esac
[ "$SUBJECT" != "$ISSUER" ] || { echo "ERROR: self-signed certificate; Entra would reject it" >&2; exit 1; }
[ "$(pubkey_fp x509 "$CERT_CHAIN")" = "$(pubkey_fp req "$CSR")" ] || \
  { echo "ERROR: certificate's public key is not the HSM key $MHSM_KEY" >&2; exit 1; }
cp "$CERT_CHAIN" "$CHAIN_OUT"
echo "certificate: $SUBJECT, issued by $ISSUER, expires $(openssl x509 -in "$CHAIN_OUT" -noout -enddate | cut -d= -f2)"
echo "saved $CHAIN_OUT (public certificate chain) for 05-appgw.sh"
