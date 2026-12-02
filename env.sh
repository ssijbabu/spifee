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
# (Can be overridden from the shell, e.g. OIDC_FQDN=<gateway's Azure DNS name> for a test without a domain.)
export OIDC_FQDN=${OIDC_FQDN:-abc.axy.com}
export OIDC_ISSUER=https://${OIDC_FQDN}
# Private IP of the internal load balancer in front of spire-oidc (inside the AKS node subnet)
export OIDC_ILB_IP=10.224.255.200
export SPIRE_VERSION=1.16.0

# Workload
export APP_NS=demo-spiffe
export APP_SA=demo-sa
export APP_SPIFFE_ID=spiffe://${TRUST_DOMAIN}/ns/${APP_NS}/sa/${APP_SA}

# Keyless TLS: the private key for OIDC_FQDN lives in Azure Key Vault Managed HSM, non-exportable.
# Application Gateway asks the HSM to sign each TLS handshake (see 04-certificate.sh, 05-appgw.sh).
# The certificate must come from a public CA: Entra does not trust self-signed or private-CA certificates.
export MHSM=mhsm-spiffe-${SUFFIX}
export MHSM_KEY=spire-oidc-tls
export CERT_DIR=certs                   # CSR + issued public certificate chain (no private keys); git-ignored
# For 04-certificate.sh (set in your shell, not here):
#   SD_CERTS="sd0.cer sd1.cer sd2.cer" SD_OUT=/secure/path/sd.json   activate a new HSM (security domain)
#   CERT_CHAIN=/path/chain.pem                                        the certificate your CA issued for the CSR

# Application Gateway: the only public entry point. Ends HTTPS for OIDC_FQDN with keyless TLS (key in
# the Managed HSM) and forwards the two OIDC paths to the internal load balancer over VNet peering.
export APPGW=agw-spiffe
export APPGW_UAMI=id-appgw-spiffe        # identity Application Gateway signs with (Managed HSM Crypto User, one key)
export APPGW_VNET=vnet-appgw
export APPGW_VNET_PREFIX=10.240.0.0/24
export APPGW_DNS_LABEL=spiffe-agw-${SUFFIX}
export OIDC_EDGE_FQDN=${APPGW_DNS_LABEL}.${LOCATION}.cloudapp.azure.com   # CNAME target for OIDC_FQDN

# SPIRE server datastore (Postgres via AKS workload identity federation)
export SPIRE_UAMI=id-spire-server
export SPIRE_DB=spire
