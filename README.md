# SPIFFE/SPIRE on AKS → Azure Database for PostgreSQL, with Entra workload identity federation only

Follows Microsoft Learn: [Federate a SPIFFE/SPIRE workload identity with Microsoft Entra](https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-spiffe-spire).

No passwords, client secrets or long-lived certificates. Every credential is a short-lived token issued on demand.

## Architecture

![Architecture: SPIFFE/SPIRE on AKS with Azure PostgreSQL via Entra workload identity federation](docs/architecture.svg)

**Workload → Postgres (federation through SPIRE)**
1. `spiffe-pg-demo` fetches a JWT-SVID from the node's SPIRE agent over the Workload API socket (`/run/spire/sockets/agent.sock`). Audience `api://AzureADTokenExchange`, RS256, 5-minute lifetime. The agent first identifies the pod by asking the kubelet for its namespace and service account.
2. The app sends it to the Entra token endpoint as `client_assertion`, with `client_id` = `id-spiffe-workload` and scope `https://ossrdbms-aad.database.windows.net/.default`.
3. Entra matches `iss`/`sub`/`aud` to the federated credential `AccessUsingSpiffe`. It then fetches `https://spiffe-oidc-1df7fd.centralus.cloudapp.azure.com/.well-known/openid-configuration` and `/keys`, through the Load Balancer's public IP to the `spire-oidc` pod, and verifies the signature.
4. The app connects to database `appdb` over TLS on port 5432 as role `id-spiffe-workload`, with the Entra access token as the password.

**SPIRE server → Postgres (federation through AKS workload identity)**
- **A.** The AKS workload identity webhook adds `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_FEDERATED_TOKEN_FILE` to `spire-server-0`, along with a projected service-account token (audience `api://AzureADTokenExchange`, 1 hour).
- **B.** SPIRE's `azure_postgres` datastore sends that token to Entra as `client_assertion`, with `client_id` = `id-spire-server`.
- **C.** Entra matches it to the federated credential `spire-server-aks`, then fetches the AKS OIDC issuer's discovery document and keys and verifies the signature.
- **D.** The server connects to database `spire` as role `id-spire-server`, which owns SPIRE's tables.

**Supporting connections**
- **SPIRE internals.** Agents prove their node with `k8s_psat`; the server checks the token through the Kubernetes TokenReview API. Agents and the server talk over mTLS on port 8081 through Service `spire-server`. The server publishes the X.509 trust bundle to ConfigMap `spire-bundle`, which the agents read. `spire-oidc` reads its keys through the agent's Workload API.
- **Network.** All pod outbound traffic (to Entra, Postgres, Let's Encrypt and the registries) leaves through the Load Balancer's outbound IP `172.170.149.93`, the only address the Postgres firewall allows. Inbound HTTPS on port 443 goes to `spire-oidc` through public IP `172.134.114.12`. Let's Encrypt validates and renews its certificate over that same port.
- **Images.** SPIRE images come from `ghcr.io/spiffe`. The app image comes from ACR `spiffeacr1df7fd`, which the kubelet identity pulls from with the AcrPull role. The operator pushes to ACR after `az acr login`.

To regenerate the diagram after a change: `python3 docs/architecture.py docs/architecture.svg`. The icons are embedded, so the SVG has no external dependencies. They come from [Microsoft Azure Architecture Icons](https://learn.microsoft.com/en-us/azure/architecture/icons/) (in [docs/icons/azure](docs/icons/azure)) and the [Kubernetes icons set](https://github.com/kubernetes/community/tree/master/icons), CC BY 4.0 (in [docs/icons/k8s](docs/icons/k8s)).

## How it works

There are two separate trust chains, one per identity:

| Who | Proves identity with | Federated credential (on a user-assigned managed identity) | Gets | Uses it for |
|---|---|---|---|---|
| Demo workload (`demo-spiffe/demo-sa`) | SPIRE JWT-SVID (RS256, 5 min) from the local SPIRE agent | `id-spiffe-workload`: issuer = SPIRE OIDC discovery URL, subject = `spiffe://spiffe.internal/ns/demo-spiffe/sa/demo-sa` | Entra token for `ossrdbms-aad` | Logs in to Postgres database `appdb` as role `id-spiffe-workload` |
| SPIRE server (`spire/spire-server`) | AKS projected service-account token (AKS workload identity) | `id-spire-server`: issuer = AKS OIDC issuer, subject = `system:serviceaccount:spire:spire-server` | Entra token for `ossrdbms-aad` | SPIRE `azure_postgres` datastore, database `spire`, role `id-spire-server` |

The SPIRE server can't use its own SPIFFE identity for its datastore, because it needs the database before it can issue anything. That's why it federates through the AKS OIDC issuer instead.

Components:

- **SPIRE server** (StatefulSet): trust domain `spiffe.internal`, RSA-2048 CA and JWT keys (Entra requires RS256), `jwt_issuer` = OIDC discovery URL, CA rotated every 24h. It stores its data in Postgres. Its disk volume holds only the signing keys.
- **SPIRE agent** (DaemonSet): node attestation with `k8s_psat`, using projected, audience-bound tokens. The doc uses the older `k8s_sat`. Workload attestation with `k8s`. The Workload API socket is at hostPath `/run/spire/sockets`.
- **OIDC discovery provider** (Deployment + LoadBalancer): serves `/.well-known/openid-configuration` and `/keys` with `set_key_use = true` at `https://spiffe-oidc-<suffix>.<region>.cloudapp.azure.com`, a free Azure public IP DNS label. It reads the keys through the Workload API, as the doc does. Its TLS certificate is a publicly trusted Let's Encrypt cert obtained over ACME and renewed automatically. Entra needs public trust here, so this is the one certificate a private CA can't replace.
- **Postgres Flexible Server** (B1ms, PG 16): Entra authentication only, password authentication disabled. Public network access is on, but the firewall allows only the AKS egress IP. The signed-in user is the Entra admin, used only to create the two roles.
- **Demo app** ([app/main.go](app/main.go)): fetches a JWT-SVID, passes it to `azidentity.ClientAssertionCredential`, connects to `appdb` and inserts a row every 30s.

## Files

| File | Purpose |
|---|---|
| [env.sh](env.sh) | All names and settings |
| [01-infra.sh](01-infra.sh) | RG, ACR, AKS (OIDC issuer + workload identity), Postgres (Entra-only) with `appdb` and `spire` databases, both managed identities |
| [02-federation.sh](02-federation.sh) | The two federated identity credentials |
| [03-postgres.sh](03-postgres.sh) | Firewall rule for the AKS egress IP, Entra roles `id-spiffe-workload` and `id-spire-server` with least-privilege grants |
| [04-spire.sh](04-spire.sh) | SPIRE server → agent → node entry → OIDC entry → OIDC discovery provider ([k8s/spire/](k8s/spire/)) |
| [05-workload.sh](05-workload.sh) | Build and push the app image, register its SPIFFE ID, deploy it ([k8s/app/demo.yaml](k8s/app/demo.yaml)) |
| [docs/architecture.svg](docs/architecture.svg) | Architecture diagram, generated by [docs/architecture.py](docs/architecture.py) |

## Run

Requires `az` (logged in), `kubectl`, `envsubst`, and `docker` with buildx.

```bash
./01-infra.sh && ./02-federation.sh && ./03-postgres.sh && ./04-spire.sh && ./05-workload.sh
```

Scripts 02–05 are safe to re-run. 01 is for a fresh install.

Check:

```bash
source env.sh
curl -s https://$OIDC_FQDN/.well-known/openid-configuration
curl -s https://$OIDC_FQDN/keys            # keys carry "use":"sig", alg RS256
kubectl logs -n demo-spiffe deploy/spiffe-pg-demo -f   # "SUCCESS: connected ... as \"id-spiffe-workload\""
kubectl logs -n spire spire-server-0 | grep 'Connected to SQL database'   # type=azure_postgres
```

## Notes

- **Region:** `centralus`. On this subscription, eastus rejects new Postgres servers and has no DSv5 quota. In the current deployment the ACR and `id-spiffe-workload` are in eastus because they were created before the region change. The scripts create them in `$LOCATION`, which works the same.
- **Token lifetimes:** JWT-SVIDs 5 min, X.509-SVIDs 1h, SPIRE CA 24h, AKS service-account token 1h. The Entra access token is 24h, which Entra sets for managed identities.
- **Changing the SPIRE datastore** starts a fresh database. Re-run `04-spire.sh` and `05-workload.sh` to recreate the entries, then restart the agents, OIDC provider and app.
- **Let's Encrypt contact:** `ACME_EMAIL` in `env.sh` is a placeholder. Set a real address if you want expiry notices.
- **Cleanup:** `az group delete -n spiffe-rg --yes`. AKS's node resource group is removed with it.
