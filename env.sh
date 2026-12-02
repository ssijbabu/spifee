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
# Public hostname of the SPIRE OIDC discovery endpoint = the issuer Entra trusts. Your own domain.
export OIDC_FQDN=abc.axy.com
export OIDC_ISSUER=https://${OIDC_FQDN}
# Private IP of the internal load balancer in front of spire-oidc (inside the AKS node subnet)
export OIDC_ILB_IP=10.224.255.200
export SPIRE_VERSION=1.16.0

# Workload
export APP_NS=demo-spiffe
export APP_SA=demo-sa
export APP_SPIFFE_ID=spiffe://${TRUST_DOMAIN}/ns/${APP_NS}/sa/${APP_SA}

# TLS certificate for OIDC_FQDN, kept in Azure Key Vault (see 04-certificate.sh).
# It must come from a public CA: Entra does not trust self-signed or private-CA certificates.
export KV=kv-spiffe-${SUFFIX}
export KV_CERT_NAME=spire-oidc-tls
# Optional, for 04-certificate.sh (set in your shell, not here):
#   CERT_PFX=/path/cert.pfx|.pem  [CERT_PFX_PASSWORD=...]  import an existing certificate
#   KV_CERT_ISSUER=<issuer name>   have Key Vault issue + auto-renew it via a CA issuer (DigiCert/GlobalSign)

# Application Gateway: the only public entry point. Ends HTTPS for OIDC_FQDN with the Key Vault
# certificate and forwards the two OIDC paths to the internal load balancer over VNet peering.
export APPGW=agw-spiffe
export APPGW_UAMI=id-appgw-spiffe        # identity Application Gateway uses to read the certificate
export APPGW_VNET=vnet-appgw
export APPGW_VNET_PREFIX=10.240.0.0/24
export APPGW_DNS_LABEL=spiffe-agw-${SUFFIX}
export OIDC_EDGE_FQDN=${APPGW_DNS_LABEL}.${LOCATION}.cloudapp.azure.com   # CNAME target for OIDC_FQDN

# SPIRE server datastore (Postgres via AKS workload identity federation)
export SPIRE_UAMI=id-spire-server
export SPIRE_DB=spire
