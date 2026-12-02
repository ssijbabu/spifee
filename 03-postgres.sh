#!/usr/bin/env bash
# Postgres: allow the AKS egress IP, and map each managed identity to a least-privilege Entra role:
#   id-spiffe-workload -> database appdb   (the demo workload)
#   id-spire-server    -> database spire   (SPIRE server datastore; it runs its own migrations)
# The admin step logs in as the signed-in Entra user with a short-lived access token (no password),
# through a temporary firewall rule for this machine that is removed on exit. Requires docker.
# Re-running is safe.
set -euo pipefail
cd "$(dirname "$0")"; source env.sh

PG_FQDN=$(az postgres flexible-server show -g "$RG" -n "$PG" --query fullyQualifiedDomainName -o tsv)
UAMI_OID=$(az identity show -g "$RG" -n "$UAMI" --query principalId -o tsv)
SPIRE_UAMI_OID=$(az identity show -g "$RG" -n "$SPIRE_UAMI" --query principalId -o tsv)
ME_UPN=$(az ad signed-in-user show --query userPrincipalName -o tsv)

AKS_EGRESS_IP=$(az network public-ip show --ids \
  "$(az aks show -g "$RG" -n "$AKS" --query 'networkProfile.loadBalancerProfile.effectiveOutboundIPs[0].id' -o tsv)" \
  --query ipAddress -o tsv)
az postgres flexible-server firewall-rule create -g "$RG" -n "$PG" -r aks-egress \
  --start-ip-address "$AKS_EGRESS_IP" --end-ip-address "$AKS_EGRESS_IP" -o none

# Temporary rule for this machine to run the admin SQL; removed at the end.
MY_IP=$(curl -4 -s ifconfig.me)
az postgres flexible-server firewall-rule create -g "$RG" -n "$PG" -r admin-tmp \
  --start-ip-address "$MY_IP" --end-ip-address "$MY_IP" -o none
trap 'az postgres flexible-server firewall-rule delete -g "$RG" -n "$PG" -r admin-tmp --yes -o none' EXIT

TOKEN=$(az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv)
psql_admin() {
  docker run --rm -i -e PGPASSWORD="$TOKEN" postgres:16-alpine \
    psql "host=$PG_FQDN port=5432 sslmode=require user=$ME_UPN dbname=$1" -v ON_ERROR_STOP=1 -q
}

psql_admin postgres <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${UAMI}') THEN
    PERFORM pgaadauth_create_principal_with_oid('${UAMI}', '${UAMI_OID}', 'service', false, false);
  END IF;
END \$\$;
GRANT CONNECT ON DATABASE ${PG_DB} TO "${UAMI}";
SQL

psql_admin "$PG_DB" <<SQL
GRANT USAGE, CREATE ON SCHEMA public TO "${UAMI}";
SQL

# SPIRE server datastore role: owns its own "spire" database schema objects (runs migrations).
psql_admin postgres <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${SPIRE_UAMI}') THEN
    PERFORM pgaadauth_create_principal_with_oid('${SPIRE_UAMI}', '${SPIRE_UAMI_OID}', 'service', false, false);
  END IF;
END \$\$;
GRANT CONNECT ON DATABASE ${SPIRE_DB} TO "${SPIRE_UAMI}";
SQL

psql_admin "$SPIRE_DB" <<SQL
GRANT USAGE, CREATE ON SCHEMA public TO "${SPIRE_UAMI}";
SQL

psql_admin postgres <<SQL
SELECT rolname, principaltype, objectid FROM pgaadauth_list_principals(false);
SQL
echo "PG_FQDN=$PG_FQDN AKS_EGRESS_IP=$AKS_EGRESS_IP"
