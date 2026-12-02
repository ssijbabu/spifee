# SPIFFE/SPIRE on AKS → Azure Database for PostgreSQL, with Entra workload identity federation only

Follows Microsoft Learn: [Federate a SPIFFE/SPIRE workload identity with Microsoft Entra](https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-spiffe-spire).

No passwords or client secrets. Every identity credential is a short-lived token issued on demand, and the one TLS private key is non-exportable: it stays in a Managed HSM (keyless TLS).

## Architecture

![Architecture: SPIFFE/SPIRE on AKS with Azure PostgreSQL via Entra workload identity federation](docs/architecture.svg)

**Workload → Postgres (federation through SPIRE)**
1. `spiffe-pg-demo` fetches a JWT-SVID from the node's SPIRE agent over the Workload API socket (`/run/spire/sockets/agent.sock`). Audience `api://AzureADTokenExchange`, RS256, 5-minute lifetime. The agent first identifies the pod by asking the kubelet for its namespace and service account.
2. The app sends it to the Entra token endpoint as `client_assertion`, with `client_id` = `id-spiffe-workload` and scope `https://ossrdbms-aad.database.windows.net/.default`.
3. Entra matches `iss`/`sub`/`aud` to the federated credential `AccessUsingSpiffe`. It then fetches `https://abc.axy.com/.well-known/openid-configuration` and `/keys` and verifies the signature. Those requests go to Application Gateway, which ends HTTPS and forwards them over VNet peering to the internal load balancer in front of the `spire-oidc` pod.
4. The app connects to database `appdb` over TLS on port 5432 as role `id-spiffe-workload`, with the Entra access token as the password.

**SPIRE server → Postgres (federation through AKS workload identity)**
- **A.** The AKS workload identity webhook adds `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_FEDERATED_TOKEN_FILE` to `spire-server-0`, along with a projected service-account token (audience `api://AzureADTokenExchange`, 1 hour).
- **B.** SPIRE's `azure_postgres` datastore sends that token to Entra as `client_assertion`, with `client_id` = `id-spire-server`.
- **C.** Entra matches it to the federated credential `spire-server-aks`, then fetches the AKS OIDC issuer's discovery document and keys and verifies the signature.
- **D.** The server connects to database `spire` as role `id-spire-server`, which owns SPIRE's tables.

**Supporting connections**
- **SPIRE internals.** Agents prove their node with `k8s_psat`; the server checks the token through the Kubernetes TokenReview API. Agents and the server talk over mTLS on port 8081 through Service `spire-server`. The server publishes the X.509 trust bundle to ConfigMap `spire-bundle`, which the agents read. `spire-oidc` reads its keys through the agent's Workload API.
- **Inbound.** The only public entry point is Application Gateway `agw-spiffe` (public IP with DNS label `spiffe-agw-1df7fd`; `abc.axy.com` is a CNAME to it). It routes only the two OIDC paths, over HTTP port 8080, to the internal load balancer `10.224.255.200` in the AKS VNet. The cluster has no inbound public IP.
- **Keyless TLS.** The private key for `abc.axy.com` is `spire-oidc-tls` in Managed HSM `mhsm-spiffe-1df7fd`: RSA 2048, non-exportable, sign/verify only. Application Gateway holds only the public certificate and asks the HSM to sign each TLS handshake, as its own managed identity `id-appgw-spiffe` (Managed HSM Crypto User on that one key). No copy of the key exists in the gateway, the cluster or anywhere else.
- **Outbound.** All pod outbound traffic (to Entra, Postgres and the registries) leaves through the AKS load balancer's outbound IP `172.170.149.93`, the only address the Postgres firewall allows.
- **Images.** SPIRE images come from `ghcr.io/spiffe`. The app image comes from ACR `spiffeacr1df7fd`, which the kubelet identity pulls from with the AcrPull role. The operator pushes to ACR after `az acr login`.

To regenerate the diagram after a change: `python3 docs/architecture.py docs/architecture.svg`. The icons are embedded, so the SVG has no external dependencies. They come from [Microsoft Azure Architecture Icons](https://learn.microsoft.com/en-us/azure/architecture/icons/) (in [docs/icons/azure](docs/icons/azure)) and the [Kubernetes icons set](https://github.com/kubernetes/community/tree/master/icons), CC BY 4.0 (in [docs/icons/k8s](docs/icons/k8s)).

## How it works

There are two separate trust chains, one per identity:

| Who | Proves identity with | Federated credential (on a user-assigned managed identity) | Gets | Uses it for |
|---|---|---|---|---|
| Demo workload (`demo-spiffe/demo-sa`) | SPIRE JWT-SVID (RS256, 5 min) from the local SPIRE agent | `id-spiffe-workload`: issuer = `https://abc.axy.com`, subject = `spiffe://spiffe.internal/ns/demo-spiffe/sa/demo-sa` | Entra token for `ossrdbms-aad` | Logs in to Postgres database `appdb` as role `id-spiffe-workload` |
| SPIRE server (`spire/spire-server`) | AKS projected service-account token (AKS workload identity) | `id-spire-server`: issuer = AKS OIDC issuer, subject = `system:serviceaccount:spire:spire-server` | Entra token for `ossrdbms-aad` | SPIRE `azure_postgres` datastore, database `spire`, role `id-spire-server` |

The SPIRE server can't use its own SPIFFE identity for its datastore, because it needs the database before it can issue anything. That's why it federates through the AKS OIDC issuer instead.

A third managed identity, `id-appgw-spiffe`, has no federated credential. It's attached to Application Gateway, and Azure manages its credentials. Its only permission is signing with the TLS key in the Managed HSM (local RBAC, scope `/keys/spire-oidc-tls`).

Components:

- **SPIRE server** (StatefulSet): trust domain `spiffe.internal`, RSA-2048 CA and JWT keys (Entra requires RS256), `jwt_issuer` = `https://abc.axy.com`, CA rotated every 24h. It stores its data in Postgres. Its disk volume holds only the signing keys.
- **SPIRE agent** (DaemonSet): node attestation with `k8s_psat`, using projected, audience-bound tokens. The doc uses the older `k8s_sat`. Workload attestation with `k8s`. The Workload API socket is at hostPath `/run/spire/sockets`.
- **OIDC discovery provider** (Deployment + internal LoadBalancer Service): serves `/.well-known/openid-configuration` and `/keys` with `set_key_use = true` on plain HTTP port 8080 (`insecure_addr`), at private IP `10.224.255.200`. It reads the keys through the Workload API, as the doc does. `jwt_issuer` and `jwks_uri` are set explicitly, so the documents advertise `https://abc.axy.com`, not the internal HTTP address. It only answers requests whose Host is `abc.axy.com` (`domains`).
- **Application Gateway** (Standard_v2, own VNet `vnet-appgw` 10.240.0.0/24, peered with the AKS VNet): HTTPS listener for `abc.axy.com` with keyless TLS: the certificate is `hsm { keyId, publicCertData }`, so the key stays in the HSM (TLS offload without the key). A path map routes only `/.well-known/openid-configuration` and `/keys` to the internal load balancer; everything else gets 502. Health probe: `GET /keys` with Host `abc.axy.com`.
- **Managed HSM** (`mhsm-spiffe-1df7fd`, Standard_B1, activated with a 3-key security domain): holds the non-exportable TLS key. The certificate for it comes from a public CA, from a CSR the HSM signed ([tools/hsm-csr](tools/hsm-csr/main.go)); Entra needs public trust here, so a private CA can't replace it.
- **Postgres Flexible Server** (B1ms, PG 16): Entra authentication only, password authentication disabled. Public network access is on, but the firewall allows only the AKS egress IP. The signed-in user is the Entra admin, used only to create the two roles.
- **Demo app** ([app/main.go](app/main.go)): fetches a JWT-SVID, passes it to `azidentity.ClientAssertionCredential`, connects to `appdb` and inserts a row every 30s.

## What Entra ID needs, and why there is an Application Gateway

### What Entra ID needs

The workload hands Entra a JWT-SVID and asks for an access token in exchange. Entra has never talked to SPIRE and shares no secret with it. So it trusts the token only if all of these hold:

| Entra needs | Why | Where it comes from in this setup |
|---|---|---|
| A **federated credential** on the managed identity, with matching `issuer`, `subject` and `audience` | Says, in advance, which issuer and which identity Entra should accept for `id-spiffe-workload` | [02-federation.sh](02-federation.sh): issuer = `https://abc.axy.com`, subject = the workload's SPIFFE ID, audience = `api://AzureADTokenExchange` |
| The token's `iss` claim equal to that issuer, character for character | Entra uses `iss` to find the federated credential and the keys | SPIRE server `jwt_issuer` in [k8s/spire/10-server.yaml](k8s/spire/10-server.yaml) |
| A **discovery document** at `{iss}/.well-known/openid-configuration` | Standard OIDC discovery: tells Entra where the public keys are (`jwks_uri`) | `spire-oidc` pod (SPIRE OIDC discovery provider) |
| The **public signing keys** (JWKS) at `jwks_uri`, RSA keys with `"use": "sig"` | Entra verifies the token's signature with them. It accepts only RS256, and expects `use: sig` on each key. | SPIRE keys are `rsa-2048`; `set_key_use = true` on the provider |
| Both documents served over **HTTPS with a publicly trusted certificate** | Entra won't fetch from plain HTTP or trust a private CA, including SPIRE's own | Application Gateway with keyless TLS: a public-CA certificate for `abc.axy.com` whose key stays in the Managed HSM ([04-certificate.sh](04-certificate.sh)) |
| Both documents **reachable from the public internet** | Entra fetches them from Microsoft's cloud, outside your network. There's no private-network option. | `abc.axy.com` → CNAME → Application Gateway public IP (below) |

Entra itself needs no other configuration. The issuer URL in the federated credential is the only link: Entra resolves its hostname through public DNS like any client.

Only public keys are published. They can verify signatures but can't create them; SPIRE's private key never leaves `spire-server-0`. SPIRE rotates its signing key every 24h and publishes the next key before using it. Entra re-fetches the keys when it sees a key ID it doesn't know, so nothing in Entra needs updating.

The SPIRE server's own login (flow A–D) needs the same five things. The AKS OIDC issuer, which Azure hosts, already provides all of them, so this repo publishes nothing extra for that flow.

### Why there is an Application Gateway

The OIDC discovery provider runs as a pod, and pods have only private cluster IPs. Something has to give it a public HTTPS address that Entra can reach, and present a publicly trusted certificate:

```
Entra (internet)
  │  GET https://abc.axy.com/.well-known/openid-configuration , /keys
  ▼
Public DNS: abc.axy.com  CNAME  spiffe-agw-1df7fd.centralus.cloudapp.azure.com
  ▼
Application Gateway agw-spiffe  (public IP; HTTPS ends here, keyless: Managed HSM signs each handshake)
  │  only the two OIDC paths; Host abc.axy.com; HTTP :8080
  ▼  VNet peering  vnet-appgw (10.240.0.0/24) ↔ AKS VNet (10.224.0.0/16)
Internal load balancer 10.224.255.200  (Service spire-oidc, no public IP)
  ▼
spire-oidc pod :8080
```

- **TLS offload, keyless.** Application Gateway ends HTTPS without ever holding the private key: for each handshake it calls the Managed HSM, as `id-appgw-spiffe`, to sign with the non-exportable key.
- **Only two paths are public.** Any other path, or another host name, never reaches the cluster.
- **The cluster stays private.** Service `spire-oidc` is an internal load balancer (`azure-load-balancer-internal`) at a fixed private IP. The SPIRE server, the agents and the Workload API aren't reachable from outside.
- **Stable issuer.** The issuer uses your domain, so moving the gateway or the cluster only means updating the CNAME. Entra and SPIRE are unaffected.
- **Hub-ready.** The gateway lives in its own peered VNet, so it can move to your organization's hub without changing the cluster.

> [!NOTE]
> This setup terminates TLS at Application Gateway, and `spire-oidc` serves plain HTTP inside the cluster. If the `spire-oidc` pod must terminate TLS itself (for example, end-to-end encryption all the way to the pod), the code has to be updated:
> - **`spire-oidc`** ([k8s/spire/30-oidc-discovery.yaml](k8s/spire/30-oidc-discovery.yaml)): replace `insecure_addr` with `serving_cert_source "cert_file"` on port 443 (or 8443), and give the pod the certificate. For example, the Key Vault CSI driver can mount it, reading the vault as its own identity through AKS workload identity federation, as in commit `c8ccf31`. That needs a certificate in Key Vault with an exportable key: the pod has to hold the key, so keyless TLS isn't possible there (requested in [spiffe/spire#7488](https://github.com/spiffe/spire/issues/7488)).
> - **Key Vault access**: give that identity a federated credential and `Key Vault Secrets User` on the vault holding the certificate.
> - **Application Gateway** ([05-appgw.sh](05-appgw.sh)): set the backend settings and health probe to HTTPS on the pod's port, with host name `abc.axy.com`. The certificate comes from a public CA, so the gateway trusts it without uploading a root certificate.
> - **Service** `spire-oidc`: change the port from 8080 to the HTTPS port.

### In a private network

This setup already keeps the cluster without an inbound public IP; the gateway is the only public piece. If your organization runs a central hub Application Gateway (or Azure Front Door Premium), publish the same two paths there instead of `agw-spiffe`. If no inbound path into Azure is allowed at all, SPIRE's `azure_blob` BundlePublisher can write the keys to a read-only public Blob container, and the issuer becomes the container's URL.

For outbound traffic, route egress through your firewall (`outboundType: userDefinedRouting`) and use private endpoints for Postgres and ACR.

## Files

| File | Purpose |
|---|---|
| [env.sh](env.sh) | All names and settings |
| [01-infra.sh](01-infra.sh) | RG, ACR, AKS (OIDC issuer + workload identity), Postgres (Entra-only) with `appdb` and `spire` databases, the workload and SPIRE server managed identities |
| [02-federation.sh](02-federation.sh) | The two federated identity credentials |
| [03-postgres.sh](03-postgres.sh) | Firewall rule for the AKS egress IP, Entra roles `id-spiffe-workload` and `id-spire-server` with least-privilege grants |
| [04-certificate.sh](04-certificate.sh) | Managed HSM (create, activate), the non-exportable TLS key, `id-appgw-spiffe` with sign access to that key, a CSR signed in the HSM, and the check of the issued certificate (host name, public CA, key match) |
| [05-appgw.sh](05-appgw.sh) | `vnet-appgw` + peering, gateway public IP, Application Gateway (listener, probe, path map), the keyless certificate through the ARM API, DNS check |
| [tools/hsm-csr](tools/hsm-csr/main.go) | Builds a CSR for the HSM key; the HSM signs it, so the key never leaves |
| [tools/appgw-keyless.py](tools/appgw-keyless.py) | Sets the gateway's certificate to `hsm { keyId, publicCertData }` and points the HTTPS listener at it |
| [06-spire.sh](06-spire.sh) | SPIRE server → agent → node entry → OIDC entry → OIDC discovery provider behind the internal load balancer ([k8s/spire/](k8s/spire/)) |
| [07-workload.sh](07-workload.sh) | Build and push the app image, register its SPIFFE ID, deploy it ([k8s/app/demo.yaml](k8s/app/demo.yaml)) |
| [docs/architecture.svg](docs/architecture.svg) | Architecture diagram, generated by [docs/architecture.py](docs/architecture.py) |
| [docs/keyless-tls-appgw.md](docs/keyless-tls-appgw.md) | Manual, portal-based guide to keyless TLS on Application Gateway, with screenshots |

## Run

Requires `az` (logged in), `kubectl`, `envsubst`, `dig`, `openssl`, `python3`, `go` (for the CSR tool), and `docker` with buildx.

```bash
./01-infra.sh && ./02-federation.sh && ./03-postgres.sh
SD_CERTS="sd0.cer sd1.cer sd2.cer" SD_OUT=/secure/place/sd.json ./04-certificate.sh   # HSM + key + CSR
#  → have a public CA issue a certificate for certs/abc.axy.com.csr, then:
CERT_CHAIN=./chain.pem ./04-certificate.sh
./05-appgw.sh                                         # prints the CNAME to create
./06-spire.sh && ./07-workload.sh
```

Create the DNS record that `05-appgw.sh` prints (`abc.axy.com. CNAME spiffe-agw-1df7fd.centralus.cloudapp.azure.com.`) before the workload needs Entra tokens. Re-run `05-appgw.sh` afterwards to confirm the record and see the backend health.

Scripts 02–07 are safe to re-run. 01 is for a fresh install.

**Keyless certificate with `04-certificate.sh`** (the certificate must be for `abc.axy.com` and come from a public CA):
1. **Security domain.** A new Managed HSM can't be used until it's activated. Create three RSA key pairs where your security team keeps secrets (`openssl req -newkey rsa:2048 -nodes -keyout sd0.key -x509 -days 3650 -out sd0.cer -subj /CN=sd0`, and so on) and pass the `.cer` files as `SD_CERTS`; the script downloads the security domain to `SD_OUT`. Any two of the three private keys plus that file can recover the HSM, so keep them outside this repo, apart and offline.
2. **CSR.** The script creates the key (RSA-HSM 2048, non-exportable, sign/verify only), gives `id-appgw-spiffe` sign access to it alone, and writes `certs/abc.axy.com.csr`, signed in the HSM by [tools/hsm-csr](tools/hsm-csr/main.go). Only public material leaves the HSM.
3. **Certificate.** Submit the CSR to your CA (DNS-01 validation is easiest; HTTP-01 needs port 80, which the gateway doesn't serve) and save the issued chain as PEM. Run again with `CERT_CHAIN`: it checks the host name, that it's not self-signed, and that its public key is the HSM key, then saves `certs/abc.axy.com.pem` for `05-appgw.sh`.
4. **Renewal.** Same key: repeat step 3 with a new CSR and run `05-appgw.sh`; it updates `publicCertData`. Nothing renews automatically.

The step-by-step portal version, with screenshots, is in the [keyless TLS setup guide](docs/keyless-tls-appgw.md).

Check:

```bash
source env.sh
curl -s https://$OIDC_FQDN/.well-known/openid-configuration   # issuer + jwks_uri are https://abc.axy.com…
curl -s https://$OIDC_FQDN/keys            # keys carry "use":"sig", alg RS256
curl -s -o /dev/null -w '%{http_code}\n' https://$OIDC_FQDN/anything-else   # 502: not routed
echo | openssl s_client -connect $OIDC_FQDN:443 -servername $OIDC_FQDN 2>/dev/null | openssl x509 -noout -subject -issuer -enddate
source env.sh; az keyvault key show --hsm-name $MHSM -n $MHSM_KEY --query attributes.exportable   # false
az network application-gateway show-backend-health -g $RG -n $APPGW -o table
kubectl logs -n demo-spiffe deploy/spiffe-pg-demo -f   # "SUCCESS: connected ... as \"id-spiffe-workload\""
kubectl logs -n spire spire-server-0 | grep 'Connected to SQL database'   # type=azure_postgres
```

## Notes

- **Region:** `centralus`. On this subscription, eastus rejects new Postgres servers and has no DSv5 quota. In the current deployment the ACR and `id-spiffe-workload` are in eastus because they were created before the region change. The scripts create them in `$LOCATION`, which works the same.
- **Token lifetimes:** JWT-SVIDs 5 min, X.509-SVIDs 1h, SPIRE CA 24h, AKS service-account token 1h. The Entra access token is 24h, which Entra sets for managed identities.
- **TLS certificate lifetime:** the one long-lived credential is the public HTTPS certificate for `abc.axy.com` (public CAs currently allow up to 200 days, dropping to 100 days in March 2027). It only protects the transport of the published *public* keys and never signs identities. Its private key is non-exportable and never leaves the Managed HSM; `id-appgw-spiffe` can only ask the HSM to sign with it.
- **Managed HSM:** about USD 3.20/hour (about USD 2,300/month) in centralus, from creation until deletion; it can't be paused. Keep the security domain file and its private keys safe: without them a lost HSM can't be recovered.
- **Azure CLI and keyless certificates:** the CLI's gateway commands use API 2024-10-01, which doesn't know the `hsm` certificate setting and would drop it on any update. Change the gateway through the portal or the ARM API (`az rest`, 2025-07-01 or later); `05-appgw.sh` uses the CLI only when it creates the gateway.
- **Internal load balancer IP:** `10.224.255.200` (`OIDC_ILB_IP`) must be free and inside the AKS node subnet `10.224.0.0/16`. `vnet-appgw` (`10.240.0.0/24`) must not overlap the AKS VNet, pod or service ranges.
- **Cost:** Application Gateway Standard_v2 has a fixed hourly charge plus capacity units, unlike the public load balancer it replaces.
- **Changing the SPIRE datastore** starts a fresh database. Re-run `06-spire.sh` and `07-workload.sh` to recreate the entries, then restart the agents, OIDC provider and app.
- **Issuer hostname:** `abc.axy.com` is a placeholder; set `OIDC_FQDN` in `env.sh` to your real name before running. Changing it later changes the issuer, so re-run `02-federation.sh` (federated credential), `05-appgw.sh` (listener and probe) and `06-spire.sh` (`jwt_issuer`), and get a certificate for the new name.
- **Current deployment:** runs this configuration as a test with `OIDC_FQDN=spiffe-agw-1df7fd.centralus.cloudapp.azure.com` (the gateway's own Azure name) and a Let's Encrypt certificate for the HSM key, valid until 2 March 2027. The Key Vault `kv-spiffe-1df7fd` from the earlier, exportable-key version is no longer used; delete it and purge its certificate.
- **Cleanup:** `az group delete -n spiffe-rg --yes`. AKS's node resource group is removed with it. Delete the CNAME record in your DNS.
