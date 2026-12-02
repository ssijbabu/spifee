#!/usr/bin/env bash
# Entra federated identity credentials (audience api://AzureADTokenExchange for both):
#   1. id-spiffe-workload trusts SPIRE:   issuer = SPIRE OIDC discovery URL, subject = workload SPIFFE ID
#   2. id-spire-server    trusts AKS:     issuer = AKS OIDC issuer,          subject = spire-server service account
# Entra does not contact the issuer at creation time, so this can run before SPIRE is deployed.
# Re-running is safe (create updates an existing credential with the same name).
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

az identity federated-credential create -g "$RG" --identity-name "$UAMI" -n AccessUsingSpiffe \
  --issuer "$OIDC_ISSUER" \
  --subject "$APP_SPIFFE_ID" \
  --audiences api://AzureADTokenExchange -o none

AKS_OIDC_ISSUER=$(az aks show -g "$RG" -n "$AKS" --query oidcIssuerProfile.issuerUrl -o tsv)
az identity federated-credential create -g "$RG" --identity-name "$SPIRE_UAMI" -n spire-server-aks \
  --issuer "$AKS_OIDC_ISSUER" \
  --subject system:serviceaccount:spire:spire-server \
  --audiences api://AzureADTokenExchange -o none

for id in "$UAMI" "$SPIRE_UAMI"; do
  echo "== $id"
  az identity federated-credential list -g "$RG" --identity-name "$id" \
    --query "[].{name:name,issuer:issuer,subject:subject,aud:audiences[0]}" -o table
done
