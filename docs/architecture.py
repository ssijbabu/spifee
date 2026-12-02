#!/usr/bin/env python3
"""Generates the architecture diagram of the deployed setup.

Usage: python3 docs/architecture.py docs/architecture.svg
Later edges are drawn over earlier ones with a white halo, so crossings show as jumps.
"""
import sys
from xml.sax.saxutils import escape

W, H = 1720, 1300
out = []
FONT = "-apple-system, 'Segoe UI', Helvetica, Arial, sans-serif"

C = {
    "w": "#0969da",   # workload flow (1-4)
    "s": "#bc4c00",   # SPIRE server datastore flow (A, B, D)
    "v": "#1a7f37",   # Entra signature-verification fetches (3, C)
    "p": "#8250df",   # SPIRE internals
    "g": "#57606a",   # supply chain / ops
}


def t(x, y, s, size=11, weight="normal", color="#1f2328", anchor="start", halo=False, italic=False):
    extra = ' stroke="#ffffff" stroke-width="4" paint-order="stroke" stroke-linejoin="round"' if halo else ""
    st = ' font-style="italic"' if italic else ""
    out.append(
        f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{color}" '
        f'text-anchor="{anchor}"{st}{extra}>{escape(s)}</text>'
    )


def rect(x, y, w, h, fill, stroke, dash=False, rx=8, sw=1.2):
    d = ' stroke-dasharray="6 4"' if dash else ""
    out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"{d}/>')


def group(x, y, w, h, label, fill, stroke, dash=False, anchor="start", color=None):
    rect(x, y, w, h, fill, stroke, dash, rx=10, sw=1.4)
    lx = x + 12 if anchor == "start" else x + w - 12
    t(lx, y + 18, label, size=12, weight="600", color=color or stroke, anchor=anchor)


def box(x, y, w, h, title, lines=(), fill="#ffffff", stroke="#8c959f", tcolor="#1f2328", size=11):
    rect(x, y, w, h, fill, stroke)
    t(x + 10, y + 18, title, size=12.5, weight="600", color=tcolor)
    for i, ln in enumerate(lines):
        t(x + 10, y + 36 + i * 14, ln, size=size, color="#424a53")


def edge(d, c, dashed=False, both=False, width=2):
    out.append(f'<path d="{d}" fill="none" stroke="#ffffff" stroke-width="{width + 5}" stroke-linejoin="round"/>')
    da = ' stroke-dasharray="6 4"' if dashed else ""
    ms = f' marker-start="url(#s-{c})"' if both else ""
    out.append(
        f'<path d="{d}" fill="none" stroke="{C[c]}" stroke-width="{width}" stroke-linejoin="round"{da}'
        f' marker-end="url(#e-{c})"{ms}/>'
    )


def badge(x, y, s, c):
    out.append(f'<circle cx="{x}" cy="{y}" r="10" fill="{C[c]}" stroke="#ffffff" stroke-width="2"/>')
    t(x, y + 4, s, size=11, weight="700", color="#ffffff", anchor="middle")


# ---------------------------------------------------------------- canvas
out.append(
    f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
    f'font-family="{FONT}" role="img" aria-label="Architecture: SPIFFE/SPIRE on AKS with Azure PostgreSQL via Entra workload identity federation">'
)
out.append("<defs>")
for k, col in C.items():
    out.append(
        f'<marker id="e-{k}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
        f'<path d="M0,0 L10,5 L0,10 z" fill="{col}"/></marker>'
    )
    out.append(
        f'<marker id="s-{k}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
        f'<path d="M0,0 L10,5 L0,10 z" fill="{col}"/></marker>'
    )
out.append("</defs>")
rect(0, 0, W, H, "#ffffff", "#ffffff", rx=0)

t(20, 34, "SPIFFE/SPIRE on AKS → Azure Database for PostgreSQL · Microsoft Entra workload identity federation only",
  size=18, weight="700")
t(20, 56, "Actual deployment · subscription “Azure subscription 1” · no passwords, client secrets, storage keys or registry passwords",
  size=12.5, color="#57606a")

# ---------------------------------------------------------------- groups
group(20, 72, 1222, 1170, "Azure subscription · resource group spiffe-rg", "#f6f8fa", "#57606a")
group(40, 130, 840, 790,
      "AKS cluster spiffe-aks · centralus · Kubernetes 1.36 · system-assigned identity · OIDC issuer + workload identity enabled",
      "#f3f8ff", "#0969da")
group(60, 162, 800, 98, "Control plane (Azure-managed)", "#ddf4ff", "#0969da", dash=True)
group(60, 278, 800, 628, "Node pool · 2× Standard_D2s_v4 · one spire-agent per node",
      "#ffffff", "#0969da", anchor="end")
group(75, 308, 500, 585, "namespace spire", "#fbf8ff", "#8250df", dash=True)
group(595, 308, 250, 235, "namespace demo-spiffe", "#f5faff", "#0969da", dash=True)
group(595, 560, 250, 333, "node host", "#fffbea", "#9a6700", dash=True)
group(40, 940, 840, 200, "Node resource group MC_spiffe-rg_spiffe-aks_centralus", "#ffffff", "#57606a", dash=True)
group(920, 470, 305, 310, "User-assigned managed identities", "#ffffff", "#57606a", dash=True)
group(1265, 72, 440, 345, "Microsoft Entra ID (tenant)", "#f6f0ff", "#8250df")

# ---------------------------------------------------------------- control plane
box(75, 188, 230, 60, "Workload identity webhook",
    ["mutates pods labelled", "azure.workload.identity/use=true"], fill="#ffffff", stroke="#0969da")
box(320, 188, 250, 60, "Kubernetes API server",
    ["TokenReview · pods · nodes · ConfigMaps", "(kubectl from operator)"], fill="#ffffff", stroke="#0969da")
box(585, 188, 260, 60, "AKS OIDC issuer (public, Azure-hosted)",
    ["centralus.oic.prod-aks.azure.com/…", "signs projected SA tokens"], fill="#ffffff", stroke="#0969da")

# ---------------------------------------------------------------- namespace spire
box(90, 338, 260, 235, "spire-server-0 (StatefulSet)", [
    "ghcr.io/spiffe/spire-server:1.16.0",
    "trust domain spiffe.internal",
    "CA + JWT keys rsa-2048 (RS256)",
    "jwt_issuer = https://spiffe-oidc-1df7fd.…",
    "ca_ttl 24h · X509-SVID 1h · JWT-SVID 5m",
    "NodeAttestor k8s_psat",
    "DataStore sql: azure_postgres",
    "  auth_type = workload_identity",
    "KeyManager disk · Notifier k8sbundle",
    "SA spire-server → id-spire-server",
    "env AZURE_CLIENT_ID / TENANT_ID /",
    "  FEDERATED_TOKEN_FILE (injected)",
], stroke="#8250df")
box(90, 588, 110, 44, "PVC spire-data", ["signing keys only"], fill="#fffbea", stroke="#9a6700")
box(90, 650, 260, 205, "spire-agent (DaemonSet)", [
    "ghcr.io/spiffe/spire-agent:1.16.0",
    "hostNetwork · hostPID · runs as root",
    "NodeAttestor k8s_psat",
    "  projected SA token, aud spire-server, 2h",
    "WorkloadAttestor k8s (kubelet :10250)",
    "KeyManager memory",
    "trust bundle ← ConfigMap spire-bundle",
    "serves Workload API on",
    "  /run/spire/sockets/agent.sock",
    "SPIFFE ID …/ns/spire/sa/spire-agent",
], stroke="#8250df")
box(370, 338, 190, 48, "Service spire-server", ["ClusterIP · TCP 8081"], stroke="#8250df")
box(370, 400, 190, 48, "ConfigMap spire-bundle", ["X.509 trust bundle"], stroke="#8250df")
box(370, 462, 190, 168, "spire-oidc (Deployment)", [
    "oidc-discovery-provider:1.16.0",
    "HTTPS :443 (uid 1000)",
    "serving_cert_source acme",
    "keys from Workload API",
    "set_key_use = true",
    "serves /.well-known/",
    "  openid-configuration, /keys",
    "SPIFFE ID …/oidc-discovery",
], stroke="#8250df")
box(370, 642, 190, 58, "Service spire-oidc", ["LoadBalancer · TCP 443", "dns label spiffe-oidc-1df7fd"], stroke="#8250df")
box(370, 712, 190, 40, "PVC oidc-acme-cache", ["ACME account + TLS cert"], fill="#fffbea", stroke="#9a6700", size=10.5)

# ---------------------------------------------------------------- namespace demo-spiffe
box(610, 338, 220, 192, "spiffe-pg-demo (Deployment)", [
    "spiffeacr1df7fd.azurecr.io/",
    "  spiffe-pg-demo:v1 (Go, distroless)",
    "SA demo-sa (no SA token mounted)",
    "SPIFFE ID spiffe://spiffe.internal/",
    "  ns/demo-spiffe/sa/demo-sa",
    "go-spiffe → azidentity",
    "  ClientAssertionCredential → pgx",
    "every 30 s: INSERT INTO visits",
    "env: tenant, client ID, PG host/user/db",
], stroke="#0969da")

# ---------------------------------------------------------------- node host
box(610, 590, 220, 55, "hostPath /run/spire/sockets", ["agent.sock = SPIFFE Workload API"], fill="#ffffff", stroke="#9a6700")
box(610, 665, 220, 50, "kubelet :10250", ["pod metadata for k8s attestor"], fill="#ffffff", stroke="#9a6700")
t(610, 742, "socket mounted read-only into", size=10.5, color="#57606a", italic=True)
t(610, 756, "spire-oidc and spiffe-pg-demo", size=10.5, color="#57606a", italic=True)

# ---------------------------------------------------------------- node resource group
box(60, 972, 390, 150, "Azure Load Balancer (Standard)", [
    "Inbound · public IP 172.134.114.12",
    "  spiffe-oidc-1df7fd.centralus.cloudapp.azure.com",
    "  TCP 443 → Service spire-oidc → pod :443",
    "Outbound SNAT · public IP 172.170.149.93",
    "  all pod egress (Entra, Postgres, ACME, registries)",
    "  = the only IP allowed by the Postgres firewall",
])
box(470, 972, 190, 70, "VM scale set", ["2× Standard_D2s_v4", "aks-vnet 10.224.0.0/16", "CNI overlay · pods 10.244/16"])
box(470, 1052, 190, 70, "Managed disks", ["PVC spire-data (1 Gi)", "PVC oidc-acme-cache (1 Gi)", "(Azure Disk CSI)"])
box(680, 972, 180, 70, "Kubelet identity", ["user-assigned, AKS-managed", "AcrPull on spiffeacr1df7fd"])

# ---------------------------------------------------------------- right column (RG)
box(920, 140, 305, 310, "Azure Database for PostgreSQL", [
    "Flexible Server spiffepg1df7fda",
    "centralus · Burstable B1ms · PG 16 · 32 GiB",
    "Microsoft Entra auth: Enabled",
    "Password auth: Disabled",
    "Entra admin: signed-in user (setup only)",
    "Public access: firewall rules only",
    "  rule aks-egress = 172.170.149.93",
    "TLS required · port 5432",
], stroke="#0969da")
box(932, 330, 140, 108, "database appdb", [
    "role id-spiffe-workload",
    "(pgaadauth, service)",
    "CONNECT · USAGE +",
    "CREATE on public",
    "table visits",
], fill="#f5faff", stroke="#0969da", size=10.5)
box(1078, 330, 137, 108, "database spire", [
    "role id-spire-server",
    "(pgaadauth, service)",
    "CONNECT · USAGE +",
    "CREATE on public",
    "owns 13 SPIRE tables",
], fill="#fff8f2", stroke="#bc4c00", size=10.5)
box(932, 500, 281, 130, "id-spiffe-workload (eastus)", [
    "federated credential AccessUsingSpiffe",
    "issuer https://spiffe-oidc-1df7fd.",
    "  centralus.cloudapp.azure.com",
    "subject spiffe://spiffe.internal/",
    "  ns/demo-spiffe/sa/demo-sa",
    "audience api://AzureADTokenExchange",
], stroke="#0969da")
box(932, 640, 281, 130, "id-spire-server (centralus)", [
    "federated credential spire-server-aks",
    "issuer AKS OIDC issuer",
    "  centralus.oic.prod-aks.azure.com/…",
    "subject system:serviceaccount:",
    "  spire:spire-server",
    "audience api://AzureADTokenExchange",
], stroke="#bc4c00")
box(920, 795, 305, 95, "Azure Container Registry", [
    "spiffeacr1df7fd (eastus) · Basic",
    "admin user disabled · repo spiffe-pg-demo:v1",
    "pulled by kubelet identity (AcrPull)",
], stroke="#57606a")

# ---------------------------------------------------------------- externals
box(1280, 104, 410, 118, "Token endpoint", [
    "login.microsoftonline.com/<tenant>/oauth2/v2.0/token",
    "grant_type=client_credentials",
    "client_assertion_type=jwt-bearer + client_assertion",
    "→ access token, aud https://ossrdbms-aad.database.windows.net",
    "(managed-identity access tokens live 24 h)",
], stroke="#8250df")
box(1280, 236, 410, 168, "Federated credential check", [
    "match iss + sub + aud of the assertion to a federated",
    "  credential on the managed identity (client_id)",
    "GET {iss}/.well-known/openid-configuration",
    "GET jwks_uri → verify RS256 signature (kid, use=sig)",
    "check exp / nbf",
    "3: issuer = SPIRE OIDC discovery (via LB public IP)",
    "C: issuer = AKS OIDC issuer",
], stroke="#8250df")
box(1265, 440, 440, 86, "Let's Encrypt (ACME v2)", [
    "issues + auto-renews the TLS cert for",
    "spiffe-oidc-1df7fd.centralus.cloudapp.azure.com",
    "challenge TLS-ALPN-01 on :443 · 90-day cert",
])
box(1265, 545, 440, 70, "Public container registries", [
    "ghcr.io/spiffe: spire-server · spire-agent · oidc-discovery-provider :1.16.0",
    "cgr.dev/chainguard/wait-for-it (agent init container)",
], size=10.5)
box(1265, 635, 440, 165, "Operator workstation (setup only)", [
    "az CLI signed in with Entra · kubectl · docker buildx",
    "scripts 01-infra → 02-federation → 03-postgres → 04-spire → 05-workload",
    "az acr login (Entra token) → docker push",
    "kubectl → AKS API: manifests, spire-server entry create",
    "admin SQL: psql in docker, Entra token as password, through",
    "  temporary firewall rule admin-tmp (deleted afterwards)",
    "is the Postgres Entra admin (pgaadauth_create_principal)",
], size=10.5)

# ---------------------------------------------------------------- edges (order matters: later edges bridge over earlier ones)
# channel verticals first
edge("M1280,380 H1256 V1180 H300 V1124", "v")                      # 3 Entra -> LB public IP
edge("M1265,495 H1246 V1200 H220 V1124", "g", dashed=True, both=True)  # Let's Encrypt <-> LB
edge("M1280,320 H1250 V100 H870 V218 H847", "v")                   # C Entra -> AKS OIDC issuer
edge("M335,338 V250", "p")                                          # TokenReview
edge("M832,353 H888 V120 H1278", "w", both=True)                    # 2 app <-> token endpoint
edge("M240,338 V266 H916 V136 H1278", "s", both=True)               # B spire-server <-> token endpoint
edge("M285,338 V272 H908 V460 H1146 V440", "s")                     # D spire-server -> spire db
edge("M832,480 H896 V400 H930", "w")                                # 4 app -> appdb
edge("M720,530 V588", "w")                                          # 1 app -> socket
edge("M205,248 V336", "s")                                          # A webhook -> spire-server
# inbound path to the OIDC provider
edge("M440,972 V770 H567 V671 H562", "v")                           # LB -> Service spire-oidc
edge("M465,642 V632", "v")                                          # Service -> pod
# SPIRE internals
edge("M290,650 V575", "p", both=True)                               # agent <-> server (attest, sync)
edge("M370,362 H352", "p")                                          # Service -> server
edge("M350,412 H368", "p")                                          # notifier -> ConfigMap
edge("M370,438 H362 V752 H352", "p")                                # ConfigMap -> agent
edge("M560,605 H608", "p")                                          # spire-oidc -> socket (JWKS)
edge("M350,800 H590 V618 H608", "p")                                # agent serves socket
edge("M350,828 H602 V690 H608", "p")                                # agent -> kubelet
# supply chain / ops
edge("M920,842 H872 V520 H832", "g", dashed=True)                   # ACR -> app image pull
edge("M860,1007 H1072 V892", "g", dashed=True)                      # kubelet identity -> ACR
edge("M1265,600 H1236 V905 H882", "g", dashed=True)                 # ghcr -> AKS nodes
edge("M1265,820 H1227", "g", dashed=True)                           # operator -> ACR push

# ---------------------------------------------------------------- edge labels
t(1000, 96, "C  Entra GETs AKS issuer discovery + JWKS", size=10.5, color=C["v"], halo=True)
t(940, 116, "2  client_assertion = JWT-SVID → access token", size=10.5, color=C["w"], halo=True)
t(940, 132, "B  client_assertion = SA token → access token", size=10.5, color=C["s"], halo=True)
t(341, 318, "TokenReview", size=10, color=C["p"], halo=True)
t(284, 598, "node attest", size=10, color=C["p"], halo=True, anchor="end")
t(284, 611, "(k8s_psat)", size=10, color=C["p"], halo=True, anchor="end")
t(284, 624, "mTLS :8081", size=10, color=C["p"], halo=True, anchor="end")
t(470, 795, "serves Workload API", size=10, color=C["p"], halo=True)
t(452, 843, "workload attestation", size=10, color=C["p"], halo=True)
t(448, 884, "inbound HTTPS :443", size=10, color=C["v"], halo=True)
t(704, 555, "fetch JWT-SVID", size=10, color=C["w"], halo=True, anchor="end")
t(600, 1174, "3  Entra GETs https://spiffe-oidc-1df7fd…/.well-known/openid-configuration and /keys", size=10.5, color=C["v"], halo=True)
t(600, 1216, "ACME order + TLS-ALPN-01 validation (:443)", size=10.5, color=C["g"], halo=True)
t(960, 920, "SPIRE image pulls", size=10, color=C["g"], halo=True)
t(1229, 813, "push", size=10, color=C["g"], halo=True, anchor="end")

# ---------------------------------------------------------------- badges
badge(720, 551, "1", "w")
badge(888, 180, "2", "w")
badge(1256, 700, "3", "v")
badge(864, 480, "4", "w")
badge(205, 286, "A", "s")
badge(916, 210, "B", "s")
badge(1250, 220, "C", "v")
badge(1000, 460, "D", "s")

# ---------------------------------------------------------------- legend
group(1265, 820, 440, 420, "Legend", "#ffffff", "#57606a")
ly = 850


def leg(color, title, items, dashed=False):
    global ly
    da = ' stroke-dasharray="6 4"' if dashed else ""
    out.append(f'<line x1="1280" y1="{ly - 4}" x2="1310" y2="{ly - 4}" stroke="{C[color]}" stroke-width="2.5"{da}/>')
    t(1318, ly, title, size=11.5, weight="600", color=C[color])
    ly += 15
    for it in items:
        t(1290, ly, it, size=10.5, color="#424a53")
        ly += 13.5
    ly += 7


leg("w", "Workload → Postgres (SPIRE federation)", [
    "1  fetch JWT-SVID, aud api://AzureADTokenExchange, RS256, 5 min",
    "2  exchange at Entra: client_assertion = JWT-SVID,",
    "    client_id = id-spiffe-workload, scope ossrdbms-aad/.default",
    "4  TLS 5432 to appdb as id-spiffe-workload, password = token",
])
leg("s", "SPIRE server → Postgres (AKS workload identity)", [
    "A  webhook injects AZURE_* env + projected SA token (1 h)",
    "B  exchange at Entra: client_assertion = SA token,",
    "    client_id = id-spire-server",
    "D  azure_postgres datastore → database spire",
])
leg("v", "Entra verifies the assertion's signature", [
    "3  SPIRE OIDC discovery + /keys via LB public IP :443",
    "C  AKS OIDC issuer discovery + JWKS",
])
leg("p", "SPIRE internals", [
    "node attestation, SVID sync, TokenReview, trust bundle,",
    "workload attestation, Workload API socket, JWKS for spire-oidc",
])
leg("g", "Supply chain and operations", [
    "image pulls, ACR push, ACME certificate",
], dashed=True)
t(1280, ly + 2, "All pod egress leaves via LB outbound IP 172.170.149.93.", size=10.5, color="#57606a", italic=True)
t(1280, ly + 16, "No passwords, client secrets or long-lived certs anywhere.", size=10.5, color="#57606a", italic=True)
t(1280, ly + 30, "Lines that cross jump over each other (white gap).", size=10.5, color="#57606a", italic=True)

out.append("</svg>")
open(sys.argv[1], "w").write("\n".join(out) + "\n")
