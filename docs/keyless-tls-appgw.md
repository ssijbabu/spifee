# Set up keyless TLS on Azure Application Gateway (manual)

Dec 2, 2026 · @Sujay

## Overview

With keyless TLS, Application Gateway terminates HTTPS with a private key that never leaves Azure Key Vault Managed HSM. The gateway holds only the public certificate; for every TLS handshake it asks the HSM to sign, and the HSM returns the signature. This is the only way to use a non-exportable key with Application Gateway: ordinary Key Vault certificates are loaded as secrets and must be exportable.

This guide sets it up by hand, as it was done on 2026-12-02 for a working deployment (gateway `agw-spiffe` in Central US). At the end:

- Managed HSM `mhsm-spiffe-1df7fd` holds an RSA 2048 key, `spire-oidc-tls`, marked non-exportable and usable only to sign and verify.
- A publicly trusted certificate for the listener host name is issued from a CSR that the HSM signed, so no copy of the key ever exists.
- The gateway's TLS certificate points at the HSM key (`hsm.keyId`) plus the public certificate (`hsm.publicCertData`).
- The gateway's user-assigned identity can sign with that one key and nothing else.

Use your own names wherever this guide shows `spiffe` resources.

## Prerequisites and cost

Budget for the Managed HSM first: it bills $3.20 per hour in Central US (about $2,300 a month) from creation until it is deleted, and it cannot be paused ([Azure retail prices API](https://prices.azure.com/api/retail/prices), Key Vault HSM Pool, Standard B1).

| You need | Why | Used in this guide |
| --- | --- | --- |
| Application Gateway v2 with an HTTPS listener | Keyless TLS is a v2 feature | `agw-spiffe` (Standard\_v2) |
| A user-assigned managed identity on the gateway | The gateway calls the HSM as this identity | `id-appgw-spiffe` |
| Azure Key Vault Managed HSM | Holds the non-exportable key and signs each handshake | `mhsm-spiffe-1df7fd` |
| A host name you can get a public certificate for | Clients must trust the certificate | `spiffe-agw-1df7fd.centralus.cloudapp.azure.com` |
| A public CA that accepts a CSR | Issues the certificate for the HSM key | Let's Encrypt |
| Azure CLI 2.86 or later, signed in | Data-plane role assignments and the gateway update | Cloud Shell works too |
| A way to sign a CSR with the HSM key | The key cannot be exported to sign it locally | [`tools/hsm-csr`](../tools/hsm-csr/main.go) (Go), or OpenSSL 3 with the Managed HSM TLS offload library |

Roles for the person doing the setup: Owner or Contributor on the resource group, plus the HSM's local roles granted in step 1 and step 2 (Managed HSM Administrator, then Managed HSM Crypto User).

The portal supports keyless certificates directly (Listener TLS certificates, type Managed HSM), and step 5 uses it. The Azure CLI does not yet have an `--hsm` option ([Azure/azure-cli#33263](https://github.com/Azure/azure-cli/issues/33263)); step 5 also shows the equivalent ARM REST call through `az rest` (API version 2025-07-01 or later) for scripting.

## Step 1: Create and activate the Managed HSM

The HSM is usable only after you activate it by downloading its security domain, wrapped with at least three of your own RSA public keys. Creation took about 20 minutes here; activation about 5.

1. Create the HSM. In the portal: **Create a resource** › **Azure Key Vault Managed HSM**, pick the resource group and region, name it, add yourself as **initial administrator**, and set soft-delete retention (7 to 90 days). The same in the CLI:

   ```bash
   az keyvault create --hsm-name mhsm-spiffe-1df7fd -g spiffe-rg -l centralus \
     --sku Standard_B1 --administrators $(az ad signed-in-user show --query id -o tsv) \
     --retention-days 7
   ```
2. Create three RSA key pairs for the security domain, on a machine your security team controls. Any two of the three (the quorum) can later recover the HSM, so store the `.key` files apart and offline.

   ```bash
   for i in 0 1 2; do
     openssl req -newkey rsa:2048 -nodes -keyout sd$i.key -x509 -days 3650 \
       -out sd$i.cer -subj "/CN=mhsm-security-domain-$i"
   done
   ```
3. Activate the HSM by downloading its security domain. In the portal: the HSM's **Overview** › **Download Security Domain**, upload the three `.cer` files and set the quorum to 2. The CLI:

   ```bash
   az keyvault security-domain download --hsm-name mhsm-spiffe-1df7fd \
     --sd-wrapping-keys sd0.cer sd1.cer sd2.cer --sd-quorum 2 \
     --security-domain-file mhsm-spiffe-1df7fd-security-domain.json
   ```
4. Wait until **Activation Status** on the Overview page shows **Active** (screenshot below). Keep the downloaded security-domain file with the `.key` files: without both, a lost HSM cannot be recovered.

![Managed HSM overview: Activation Status Active, with the Download Security Domain button in the toolbar](keyless-tls-hsm-activated.png)

*The Managed HSM after activation: Activation Status shows Active.*

## Step 2: Create the non-exportable TLS key

Create an RSA 2048 key inside the HSM that can only sign and verify. Keys created in Managed HSM are non-exportable unless you ask otherwise, so the private key can never be downloaded.

1. Give yourself key permissions. Managed HSM uses its own **local RBAC**, separate from Azure IAM, and the initial administrator role cannot create or use keys. In the portal: the HSM › **Settings** › **Local RBAC** › **Add**, role **Managed HSM Crypto User**, scope **All keys (/keys)**, member yourself. The CLI:

   ```bash
   az keyvault role assignment create --hsm-name mhsm-spiffe-1df7fd \
     --role "Managed HSM Crypto User" --scope /keys \
     --assignee-object-id $(az ad signed-in-user show --query id -o tsv) --assignee-principal-type User
   ```
2. Create the key. The role can take a minute to apply; retry if the first attempt is refused.

   ```bash
   az keyvault key create --hsm-name mhsm-spiffe-1df7fd -n spire-oidc-tls \
     --kty RSA-HSM --size 2048 --ops sign verify
   ```
3. Check it. Expect `exportable: false`, `kty: RSA-HSM` and only `sign` and `verify`:

   ```bash
   az keyvault key show --hsm-name mhsm-spiffe-1df7fd -n spire-oidc-tls \
     --query "{kid:key.kid,kty:key.kty,ops:key.keyOps,exportable:attributes.exportable}"
   ```

Note the key identifier without its version, `https://mhsm-spiffe-1df7fd.managedhsm.azure.net/keys/spire-oidc-tls`: it is the **Key URI** in step 5.

![Key version page: key type RSA-HSM, size 2048, Exportable false, Sign enabled](keyless-tls-hsm-key-properties.png)

*The key in the portal (HSM › Settings › Keys › key › version): RSA-HSM, 2048 bits, Exportable false.*

## Step 3: Get a certificate for the HSM key

Your CA signs a CSR whose public key is the HSM key; the CSR itself must be signed with that key, so the HSM has to sign it. Only public material leaves the HSM: the CSR and, later, the certificate.

1. Generate the CSR, signed in the HSM. With the Go tool from this repo (it uses your `az login`, needs Managed HSM Crypto User on the key, and calls the HSM's `sign` operation with RS256):

   ```bash
   cd tools/hsm-csr
   go run . -key https://mhsm-spiffe-1df7fd.managedhsm.azure.net/keys/spire-oidc-tls \
     -cn spiffe-agw-1df7fd.centralus.cloudapp.azure.com -out req.csr
   openssl req -in req.csr -noout -verify -subject   # expect: verify OK
   ```

   Microsoft's documented alternative is a Linux machine with OpenSSL 3.0.13 and the [Managed HSM TLS offload library](https://learn.microsoft.com/en-us/azure/key-vault/managed-hsm/tls-offload-library) (PKCS#11).
2. Submit `req.csr` to a public CA and download the issued certificate with its intermediate chain, as PEM. Any CA that accepts an external CSR works. Here, Let's Encrypt issued it through the ACME client lego (`lego run --csr req.csr --http ...`); lego received only the CSR and wrote no key file.
3. Confirm the certificate belongs to the HSM key: the two fingerprints must match.

   ```bash
   openssl x509 -in chain.pem -noout -pubkey | openssl pkey -pubin -outform DER | shasum -a 256
   openssl req  -in req.csr   -noout -pubkey | openssl pkey -pubin -outform DER | shasum -a 256
   ```

HTTP-01 validation needs the host name to answer on port 80, which a gateway with only an HTTPS listener does not. With your own domain, use DNS-01 validation or your CA's portal instead. In this test the DNS label was briefly moved to a temporary pod, which took the endpoint offline for about 2.5 minutes.

## Step 4: Let the gateway's identity sign with the key

Grant the gateway's user-assigned identity **Managed HSM Crypto User** on this one key only, not on `/keys`, so it can sign with nothing else in the HSM.

1. In the portal: the HSM › **Settings** › **Keys** › `spire-oidc-tls` › **Role assignments** › **Add**.
2. Set **Role** to Managed HSM Crypto User, keep **Scope** at *Single Key ("/keys/\<key-name>")* with **Key Name** `spire-oidc-tls`, and under **Security principal** pick the gateway's identity (`id-appgw-spiffe`). Select **Create**.
3. Check the list: the identity appears as a service principal with scope `/keys/spire-oidc-tls`. The HSM-level **Local RBAC** page lists only HSM-wide assignments, so look on the key itself.

![Role assignment form for one key: Role, Scope Single Key, Key Name spire-oidc-tls, Security principal](keyless-tls-key-role-assignment-form.png)

*The role assignment form, scoped to a single key.*

![Key role assignments: id-appgw-spiffe has Managed HSM Crypto User on /keys/spire-oidc-tls](keyless-tls-key-role-assignments.png)

*Result: the gateway's identity can use only `/keys/spire-oidc-tls`.*

The CLI equivalent:

```bash
az keyvault role assignment create --hsm-name mhsm-spiffe-1df7fd \
  --role "Managed HSM Crypto User" --scope /keys/spire-oidc-tls \
  --assignee-object-id $(az identity show -g spiffe-rg -n id-appgw-spiffe --query principalId -o tsv) \
  --assignee-principal-type ServicePrincipal
```

## Step 5: Point the listener certificate at the HSM key

The gateway's TLS certificate gets two values: the HSM key URI and the public certificate. The gateway must already have the user-assigned identity from step 4 attached (**Settings** › **Identity**).

**In the portal** (the **Managed HSM** type sits beside the two Key Vault types):

1. The gateway › **Settings** › **Listeners** › **Listener TLS certificates** › **Add certificate**.
2. Set **Type** to **Managed HSM**, then fill in **Certificate name**, **Certificate** (the issued certificate file from step 3), **Managed identity** (`id-appgw-spiffe`), **Managed HSM** (`mhsm-spiffe-1df7fd`) and **Key URI** (the key ID from step 2). Select **Save**.
3. Open the HTTPS listener and select this certificate, or use **Bulk update** to move listeners from an old certificate. The list then shows the certificate with **Type** Managed HSM.

![Add listener certificate panel with Type Managed HSM: certificate name, certificate file, managed identity, Managed HSM, Key URI](keyless-tls-appgw-add-hsm-certificate.png)

*Add listener certificate with Type set to Managed HSM.*

![Listener TLS certificates list: agw-spiffeSslCert, Type Managed HSM, key ID on mhsm-spiffe-1df7fd](keyless-tls-appgw-listener-certificates.png)

*Result: the listener's certificate has Type Managed HSM and points at the HSM key.*

**With the ARM API**, as done for this deployment (the CLI has no `--hsm` flag yet). The certificate's `hsm` block takes `keyId` and `publicCertData`, the PEM file base64-encoded once more. Fetch the gateway, replace `keyVaultSecretId` on the certificate with `hsm`, and send it back:

```bash
URL="https://management.azure.com/subscriptions/<sub>/resourceGroups/spiffe-rg/providers/Microsoft.Network/applicationGateways/agw-spiffe?api-version=2026-07-01"
az rest --method get --url "$URL" > agw.json
# in agw.json, for the listener's certificate:
#   remove properties.keyVaultSecretId and properties.publicCertData
#   add    properties.hsm = { "keyId": "https://mhsm-spiffe-1df7fd.managedhsm.azure.net/keys/spire-oidc-tls",
#                             "publicCertData": "$(base64 < chain.pem)" }
#   set every identity.userAssignedIdentities value to {}
az rest --method put --url "$URL" --body @agw.json
```

The update takes a few minutes; wait for `provisioningState` to return to Succeeded.

## Step 6: Verify

The proof that the HSM is signing: the certificate the gateway serves carries the HSM key's public key, and no other copy of that private key exists. On this deployment all checks passed on 2026-12-02.

| Check | Command | Result here |
| --- | --- | --- |
| Served key matches the HSM key | `openssl s_client -connect <host>:443 -servername <host> </dev/null \| openssl x509 -noout -pubkey \| openssl pkey -pubin -outform DER \| shasum -a 256` | `13f92a2a…`, same as the CSR |
| Gateway certificate references the HSM | `az rest --method get --url "$URL" --query "properties.sslCertificates[].properties.hsm.keyId"` | `…/keys/spire-oidc-tls` |
| Handshakes succeed | `curl -s -o /dev/null -w '%{http_code} %{time_appconnect}\n' https://<host>/` (10 in a row) | 10 × 200, mostly about 0.3 s |
| Backend still healthy | `az network application-gateway show-backend-health -g <rg> -n <gateway>` | Healthy |
| Key is non-exportable | `az keyvault key show --hsm-name <hsm> -n spire-oidc-tls --query attributes.exportable` | `false` |

After the switch, remove any role that let the gateway read an old Key Vault certificate, and delete that certificate if it has an exportable key: it can still impersonate the host until it expires.

## Renewal and rotation

Nothing renews automatically: the certificate here expires on 2 March 2027, and you replace it before then by repeating steps 3 and 5.

- **Renew the certificate, same key.** Generate a new CSR with the same key (step 3), get it signed, and update the certificate's public part: re-upload it on the listener certificate in the portal, or set a new `publicCertData` through the ARM call. The `keyId` stays the same.
- **Rotate the key.** Create a new key version or a new key (step 2), then issue a certificate for it and update `keyId` and `publicCertData` together. A certificate whose public key does not match the key would break handshakes.
- **Expiry.** Public certificates are now valid for at most 200 days, dropping to 100 days in March 2027, so plan for renewals two to four times a year.

Open question: Microsoft's keyless TLS page does not say whether a version-less `keyId` follows new key versions automatically. Update `keyId` and the certificate together until that is documented.

## Troubleshooting

The first five happened during the real setup; the last two are easy mistakes to avoid.

| Symptom | Cause | Fix |
| --- | --- | --- |
| `az keyvault key create` is refused right after the role assignment | Local RBAC takes a minute to apply | Retry after 15 to 60 seconds |
| Key creation refused even as the HSM's administrator | Managed HSM Administrator manages roles, not keys | Add Managed HSM Crypto User for yourself (step 2) |
| `PUT` returns `InvalidIdentityValues` | The GET returns identity details that a PUT does not accept | Set every `identity.userAssignedIdentities` value to `{}` |
| The HSM is provisioned but every key call fails | It is not activated | Download the security domain (step 1) and wait for **Active** |
| HTTP-01 validation times out | The host does not answer on port 80, or a load balancer probe has not yet marked the backend healthy | Use DNS-01, or start the challenge server earlier (`lego --http.delay 45s`) |
| `publicCertData` rejected or the listener breaks | The value must be the PEM text base64-encoded once more, on one line | On Linux use `base64 -w0 chain.pem`; macOS `base64` does not wrap |
| An Azure Key Vault certificate path says HSM certificates are unsupported | That page covers Key Vault certificates loaded as secrets, not keyless TLS | Use the Managed HSM type in step 5 |

## References

- [What is keyless TLS for Azure Application Gateway and Azure Key Vault Managed HSM?](https://learn.microsoft.com/en-us/azure/application-gateway/keyless-tls-overview) (Microsoft Learn, updated 19 October 2026)
- [Generally available: Keyless TLS on Application Gateway with Azure Key Vault Managed HSM](https://azure.microsoft.com/en-us/updates?id=577130) (Azure update AZ577130)
- [TLS termination with Azure Key Vault certificates](https://learn.microsoft.com/en-us/azure/application-gateway/key-vault-certs) (the non-keyless path, which requires exportable keys)
- [Managed HSM TLS offload library](https://learn.microsoft.com/en-us/azure/key-vault/managed-hsm/tls-offload-library)
- [New-AzApplicationGatewaySslCertificate](https://github.com/Azure/azure-powershell/blob/main/src/Network/Network/help/New-AzApplicationGatewaySslCertificate.md) (`-HsmKeyId`, `-HsmPublicCertData`)
- [REST API spec: Managed HSM support for Application Gateway, 2025-07-01](https://github.com/Azure/azure-rest-api-specs/pull/40852)
- [Azure CLI: add Managed HSM support to ssl-cert commands](https://github.com/Azure/azure-cli/issues/33263)
- [Azure retail prices API](https://prices.azure.com/api/retail/prices) (Managed HSM: Key Vault HSM Pool, Standard B1)
