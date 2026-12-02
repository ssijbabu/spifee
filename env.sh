# Shared settings. Source this file: `source env.sh`
export SUFFIX=1df7fd
export LOCATION=centralus
export RG=spiffe-rg
export AKS=spiffe-aks
export ACR=spiffeacr${SUFFIX}
export PG=spiffepg${SUFFIX}a
export PG_DB=appdb
export UAMI=id-spiffe-workload

# SPIRE
export TRUST_DOMAIN=spiffe.internal
export CLUSTER_NAME=spiffe-aks
# Public FQDN for the SPIRE OIDC discovery provider (Azure public IP DNS label, no custom domain needed)
export OIDC_DNS_LABEL=spiffe-oidc-${SUFFIX}
export OIDC_FQDN=${OIDC_DNS_LABEL}.${LOCATION}.cloudapp.azure.com
export OIDC_ISSUER=https://${OIDC_FQDN}
export SPIRE_VERSION=1.16.0

# Workload
export APP_NS=demo-spiffe
export APP_SA=demo-sa
export APP_SPIFFE_ID=spiffe://${TRUST_DOMAIN}/ns/${APP_NS}/sa/${APP_SA}

# Contact address registered with Let's Encrypt for the OIDC endpoint's TLS cert (change if you like)
export ACME_EMAIL=spire-oidc@${OIDC_FQDN}

# SPIRE server datastore (Postgres via AKS workload identity federation)
export SPIRE_UAMI=id-spire-server
export SPIRE_DB=spire
