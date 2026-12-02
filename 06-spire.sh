#!/usr/bin/env bash
# Deploys SPIRE server, agent and OIDC discovery provider, following the Microsoft Learn tutorial
# "Federate a SPIFFE/SPIRE workload identity with Microsoft Entra".
# Needs 02-federation.sh and 03-postgres.sh first: the server stores its data in Postgres ("spire"
# database) and logs in with an Entra token from AKS workload identity federation. spire-oidc serves
# plain HTTP behind an internal load balancer; Application Gateway (05-appgw.sh) publishes it as
# https://$OIDC_FQDN.
# Re-running is safe (entries are created only if missing).
set -euo pipefail
cd "$(dirname "$0")"; source env.sh
export PG_FQDN=$(az postgres flexible-server show -g "$RG" -n "$PG" --query fullyQualifiedDomainName -o tsv)
export SPIRE_UAMI_CLIENT_ID=$(az identity show -g "$RG" -n "$SPIRE_UAMI" --query clientId -o tsv)
VARS='${TRUST_DOMAIN} ${CLUSTER_NAME} ${OIDC_ISSUER} ${OIDC_FQDN} ${OIDC_ILB_IP} ${SPIRE_VERSION} ${PG_FQDN} ${SPIRE_DB} ${SPIRE_UAMI} ${SPIRE_UAMI_CLIENT_ID}'
render() { envsubst "$VARS" < "$1"; }
srv() { kubectl exec -n spire spire-server-0 -c spire-server -- /opt/spire/bin/spire-server "$@"; }

# Pods don't restart when only a ConfigMap changes; restart them when their config did.
cm() { kubectl get configmap -n spire "$1" -o jsonpath='{.data}' 2>/dev/null || true; }

BEFORE=$(cm spire-server)
render k8s/spire/10-server.yaml | kubectl apply -f -
[ -n "$BEFORE" ] && [ "$BEFORE" != "$(cm spire-server)" ] && kubectl rollout restart -n spire statefulset/spire-server
kubectl rollout status -n spire statefulset/spire-server --timeout=300s

render k8s/spire/20-agent.yaml | kubectl apply -f -
kubectl rollout status -n spire daemonset/spire-agent --timeout=300s

# Node entry for agents (k8s_psat; the doc uses the older k8s_sat)
srv entry show -spiffeID "spiffe://${TRUST_DOMAIN}/ns/spire/sa/spire-agent" | grep -q 'Entry ID' || \
srv entry create -node \
  -spiffeID "spiffe://${TRUST_DOMAIN}/ns/spire/sa/spire-agent" \
  -selector "k8s_psat:cluster:${CLUSTER_NAME}" \
  -selector k8s_psat:agent_ns:spire \
  -selector k8s_psat:agent_sa:spire-agent

# Identity for the OIDC discovery provider (it reads JWKS through the Workload API)
srv entry show -spiffeID "spiffe://${TRUST_DOMAIN}/oidc-discovery" | grep -q 'Entry ID' || \
srv entry create \
  -spiffeID "spiffe://${TRUST_DOMAIN}/oidc-discovery" \
  -parentID "spiffe://${TRUST_DOMAIN}/ns/spire/sa/spire-agent" \
  -selector k8s:ns:spire -selector k8s:sa:spire-oidc

BEFORE=$(cm oidc-discovery-provider)
render k8s/spire/30-oidc-discovery.yaml | kubectl apply -f -
[ -n "$BEFORE" ] && [ "$BEFORE" != "$(cm oidc-discovery-provider)" ] && kubectl rollout restart -n spire deployment/spire-oidc
kubectl rollout status -n spire deployment/spire-oidc --timeout=300s
kubectl get pods,svc -n spire -o wide
