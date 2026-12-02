#!/usr/bin/env python3
"""Make an Application Gateway terminate TLS with a Managed HSM key (keyless TLS).

Reads the gateway JSON (from `az rest --method get`, API 2025-07-01 or later), and writes the JSON to
PUT back when something must change:
  - certificate CERT_NAME = {"hsm": {"keyId": KEY_URI, "publicCertData": base64(PEM chain)}}
  - the first listener: protocol Https, using CERT_NAME
  - certificates no listener uses are dropped (e.g. an older Key Vault certificate)
  - identity.userAssignedIdentities values set to {} (a PUT rejects the values a GET returns)

Usage: appgw-keyless.py <gateway.json> <cert-name> <key-uri> <chain.pem> <out.json>
Prints "changed" or "unchanged".
"""
import base64
import json
import sys

src, cert_name, key_uri, chain_path, out = sys.argv[1:6]
gw = json.load(open(src))
props = gw["properties"]
gw_id = gw["id"]
cert_id = f"{gw_id}/sslCertificates/{cert_name}"
public_cert = base64.b64encode(open(chain_path, "rb").read()).decode()
want_hsm = {"keyId": key_uri, "publicCertData": public_cert}

changed = False

# 1. the keyless certificate
certs = props.setdefault("sslCertificates", [])
cert = next((c for c in certs if c["name"] == cert_name), None)
if cert is None:
    certs.append({"name": cert_name, "properties": {"hsm": want_hsm}})
    changed = True
else:
    p = cert["properties"]
    have = p.get("hsm") or {}
    if have.get("keyId") != key_uri or have.get("publicCertData") != public_cert:
        changed = True
    for k in ("keyVaultSecretId", "publicCertData", "data", "password", "hsm"):
        p.pop(k, None)
    p["hsm"] = want_hsm

# 2. the listener uses it over HTTPS
listener = props["httpListeners"][0]["properties"]
if listener.get("protocol") != "Https" or (listener.get("sslCertificate") or {}).get("id", "").lower() != cert_id.lower():
    listener["protocol"] = "Https"
    listener["sslCertificate"] = {"id": cert_id}
    changed = True

# 3. drop certificates no listener references
used = {(l["properties"].get("sslCertificate") or {}).get("id", "").lower() for l in props["httpListeners"]}
kept = [c for c in certs if f"{gw_id}/sslCertificates/{c['name']}".lower() in used]
if len(kept) != len(certs):
    props["sslCertificates"] = kept
    changed = True

# 4. identities in PUT form
for k in (gw.get("identity") or {}).get("userAssignedIdentities", {}) or {}:
    gw["identity"]["userAssignedIdentities"][k] = {}
gw.pop("etag", None)

json.dump(gw, open(out, "w"))
print("changed" if changed else "unchanged")
