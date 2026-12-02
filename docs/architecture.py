#!/usr/bin/env python3
"""Generates the architecture diagram of the deployed setup.

Usage: python3 docs/architecture.py docs/architecture.svg

Icons are embedded as data URIs so the SVG is self-contained (GitHub renders it as an image):
  docs/icons/azure  Microsoft Azure Architecture Icons (V25); entra-id.svg is the managed-identity
                    icon without its key overlay
  docs/icons/k8s    Kubernetes icons set (kubernetes/community), Apache-2.0 / CC-BY-4.0
Later edges are drawn over earlier ones with a white halo, so crossings show as jumps.
"""
import base64
import os
import sys
from xml.sax.saxutils import escape

HERE = os.path.dirname(os.path.abspath(__file__))
W, H = 1800, 1200
FONT = "-apple-system, 'Segoe UI', Helvetica, Arial, sans-serif"
out = []

C = {
    "w": "#0969da",  # workload -> Postgres (1-4)
    "s": "#bc4c00",  # SPIRE server -> Postgres (A, B, D)
    "v": "#1a7f37",  # Entra fetches issuer keys (3, C)
    "p": "#8250df",  # SPIRE internals
    "g": "#57606a",  # images, certificates, operations
}


def uri(path):
    with open(os.path.join(HERE, "icons", path), "rb") as f:
        return "data:image/svg+xml;base64," + base64.b64encode(f.read()).decode()


def icon(path, cx, cy, size=44):
    out.append(f'<image href="{uri(path)}" x="{cx - size / 2}" y="{cy - size / 2}" width="{size}" height="{size}"/>')


def t(x, y, s, size=11, weight="normal", color="#1f2328", anchor="start", halo=False, italic=False):
    h = ' stroke="#ffffff" stroke-width="4" paint-order="stroke" stroke-linejoin="round"' if halo else ""
    it = ' font-style="italic"' if italic else ""
    out.append(f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{color}" '
               f'text-anchor="{anchor}"{it}{h}>{escape(s)}</text>')


def node(path, cx, cy, name, details=(), size=44):
    """Icon with a centred label underneath (picture style)."""
    icon(path, cx, cy, size)
    y = cy + size / 2 + 15
    t(cx, y, name, size=12.5, weight="600", anchor="middle")
    for i, d in enumerate(details):
        t(cx, y + 14 + i * 13, d, size=10.5, color="#57606a", anchor="middle")


def region(x, y, w, h, fill, stroke, dash=None, rx=12, sw=1.5):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"{d}/>')


def edge(d, c, both=False):
    out.append(f'<path d="{d}" fill="none" stroke="#ffffff" stroke-width="7" stroke-linejoin="round"/>')
    ms = f' marker-start="url(#m-{c})"' if both else ""
    out.append(f'<path d="{d}" fill="none" stroke="{C[c]}" stroke-width="2" stroke-dasharray="3 4" '
               f'stroke-linecap="round" stroke-linejoin="round" marker-end="url(#m-{c})"{ms}/>')


def badge(x, y, s, c):
    out.append(f'<circle cx="{x}" cy="{y}" r="10" fill="{C[c]}" stroke="#ffffff" stroke-width="2"/>')
    t(x, y + 4, s, size=11, weight="700", color="#ffffff", anchor="middle")


# ------------------------------------------------------------------ canvas
out.append(f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
           f'font-family="{FONT}" role="img" aria-label="Architecture: SPIFFE/SPIRE on AKS with Azure Database '
           f'for PostgreSQL, using only Microsoft Entra workload identity federation">')
out.append("<defs>")
for k, col in C.items():
    out.append(f'<marker id="m-{k}" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" '
               f'orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" fill="{col}"/></marker>')
out.append("</defs>")
region(0, 0, W, H, "#ffffff", "#ffffff", rx=0)
t(32, 42, "SPIFFE/SPIRE on AKS → Azure Database for PostgreSQL", size=22, weight="700")
t(32, 66, "Microsoft Entra workload identity federation only · no passwords or client secrets · keyless TLS (key in Managed HSM)",
  size=13, color="#57606a")
region(16, 84, 1768, 1104, "#ffffff", "#1f2328", rx=18, sw=2)

# ------------------------------------------------------------------ regions
region(280, 108, 1110, 1062, "#fafbfc", "#8c959f", dash="6 4")
icon("azure/subscription.svg", 302, 126, 22)
icon("azure/resource-group.svg", 326, 126, 22)
t(344, 131, "Azure subscription · resource group spiffe-rg", size=12.5, weight="600", color="#424a53")

region(300, 150, 760, 730, "#f5fbff", "#3b9ae1", dash="5 4")
icon("azure/aks.svg", 322, 176, 34)
t(346, 172, "Azure Kubernetes Service · spiffe-aks", size=13.5, weight="700")
t(346, 189, "centralus · Kubernetes 1.36 · 2× Standard_D2s_v4 · OIDC issuer + workload identity", size=10.5, color="#57606a")

region(320, 205, 720, 120, "#eaf5ff", "#3b9ae1", dash="3 3", rx=10, sw=1)
t(332, 221, "Control plane (Azure-managed)", size=11, weight="600", color="#0969da")

region(320, 360, 470, 505, "#ffffff", "#1f2328", rx=10, sw=1.4)
t(332, 856, "Namespace spire", size=12.5, weight="600")
region(810, 360, 230, 170, "#ffffff", "#1f2328", rx=10, sw=1.4)
t(822, 380, "Namespace demo-spiffe", size=12.5, weight="600")
region(810, 550, 230, 315, "#fffdf3", "#9a6700", dash="4 3", rx=10, sw=1.2)
t(822, 856, "Node host (every node)", size=11, weight="600", color="#9a6700")

region(300, 900, 500, 262, "#ffffff", "#8c959f", dash="6 4")
t(788, 918, "Node resource group MC_spiffe-rg_spiffe-aks_centralus", size=11, weight="600", color="#57606a", anchor="end")
region(820, 900, 240, 262, "#f6fbf7", "#1a7f37", dash="6 4")
t(832, 918, "vnet-appgw 10.240.0.0/24", size=11, weight="600", color="#1a7f37")
t(832, 932, "peered with aks-vnet", size=10, color="#57606a")

region(1110, 462, 265, 150, "#ffffff", "#8c959f", dash="4 3", rx=10, sw=1)
t(1120, 478, "User-assigned managed identities", size=11, weight="600", color="#57606a")

region(1420, 108, 345, 432, "#f6f0ff", "#8250df", rx=14, sw=1.6)
icon("azure/entra-id.svg", 1446, 134, 34)
t(1470, 140, "Microsoft Entra ID", size=14, weight="700")
region(1440, 180, 305, 130, "#ffffff", "#c8b6f2", rx=8, sw=1)
t(1452, 198, "Token endpoint", size=12.5, weight="600")
for i, s in enumerate(["login.microsoftonline.com/<tenant>/…/token",
                       "client_credentials + client_assertion (JWT)",
                       "→ access token for Postgres",
                       "   aud https://ossrdbms-aad.database.windows.net"]):
    t(1452, 216 + i * 14, s, size=10.5, color="#424a53")
region(1440, 325, 305, 200, "#ffffff", "#c8b6f2", rx=8, sw=1)
t(1452, 343, "Federated credential check", size=12.5, weight="600")
for i, s in enumerate(["match the assertion's iss · sub · aud to a",
                       "  federated credential on the managed identity",
                       "GET {iss}/.well-known/openid-configuration",
                       "GET jwks_uri (/keys) → verify RS256 signature",
                       "check exp",
                       "",
                       "SPIRE issuer https://abc.axy.com  (3)",
                       "AKS issuer: Azure-hosted  (C)"]):
    t(1452, 361 + i * 14, s, size=10.5, color="#424a53")

# ------------------------------------------------------------------ control plane
node("k8s/sa.svg", 420, 258, "Workload identity", ["webhook"], 40)
node("k8s/api.svg", 640, 258, "API server", ["TokenReview · ConfigMaps"], 40)
node("azure/globe.svg", 880, 258, "AKS OIDC issuer", ["public, Azure-hosted"], 40)

# ------------------------------------------------------------------ namespace spire
node("k8s/cm.svg", 370, 410, "ConfigMap", ["spire-bundle"])
node("k8s/sts.svg", 490, 410, "spire-server-0", ["StatefulSet", "RSA CA · 24 h", "PVC spire-data"])
node("k8s/svc.svg", 650, 410, "Service", ["spire-server :8081"])
node("k8s/ds.svg", 490, 600, "spire-agent", ["DaemonSet · k8s_psat"])
node("k8s/deploy.svg", 650, 600, "spire-oidc", ["OIDC discovery provider", "HTTP :8080 · set_key_use"])
node("k8s/svc.svg", 490, 770, "Service", ["spire-oidc", "internal LB :8080"])

# ------------------------------------------------------------------ demo namespace + node host
node("k8s/deploy.svg", 925, 420, "spiffe-pg-demo", ["SA demo-sa · Go app"])
node("k8s/vol.svg", 925, 680, "agent.sock", ["hostPath /run/spire/sockets"])
node("k8s/kubelet.svg", 925, 790, "kubelet", [":10250"], 40)

# ------------------------------------------------------------------ node resource group
node("azure/load-balancer.svg", 370, 960, "Load Balancer", ["internal 10.224.255.200", "+ outbound SNAT"], 44)
node("azure/public-ip.svg", 530, 960, "Public IP (egress)", ["172.170.149.93", "SNAT for all pods"], 44)
node("azure/vmss.svg", 690, 960, "VM scale set", ["2× Standard_D2s_v4"], 44)
node("azure/vnet.svg", 370, 1070, "aks-vnet", ["10.224.0.0/16", "pods 10.244/16"], 44)
node("azure/disks.svg", 530, 1070, "Managed disks", ["PVC spire-data (1 GiB)"], 44)
node("azure/managed-identity.svg", 690, 1070, "Kubelet identity", ["AcrPull"], 44)
node("azure/app-gateway.svg", 940, 980, "Application Gateway", ["Standard_v2 · keyless TLS", "public IP spiffe-agw-1df7fd…", "← CNAME abc.axy.com", "only the 2 OIDC paths"], 48)

# ------------------------------------------------------------------ right column (resource group)
node("azure/postgresql.svg", 1240, 215, "Azure Database for PostgreSQL",
     ["spiffepg1df7fda · B1ms · PG 16", "Entra auth only · password auth off"], 52)
region(1150, 312, 220, 36, "#f0f7ff", "#0969da", rx=6, sw=1)
t(1162, 334, "appdb · role id-spiffe-workload", size=11, weight="600", color="#0969da")
region(1150, 367, 220, 36, "#fff6ef", "#bc4c00", rx=6, sw=1)
t(1162, 389, "spire · role id-spire-server", size=11, weight="600", color="#bc4c00")
t(1150, 425, "Firewall: allow 172.170.149.93 only", size=10.5, color="#57606a", italic=True)
node("azure/managed-identity.svg", 1175, 515, "id-spiffe-workload",
     ["issuer: abc.axy.com", "sub: workload SPIFFE ID"], 40)
node("azure/managed-identity.svg", 1305, 515, "id-spire-server",
     ["issuer: AKS OIDC", "sub: SA spire-server"], 40)
node("azure/key-vault.svg", 1175, 690, "Managed HSM", ["mhsm-spiffe-1df7fd", "TLS key, non-exportable"], 44)
node("azure/managed-identity.svg", 1305, 690, "id-appgw-spiffe", ["HSM Crypto User", "on that one key"], 40)
node("azure/acr.svg", 1240, 850, "Container Registry", ["spiffeacr1df7fd · admin off", "spiffe-pg-demo:v1"], 48)

# ------------------------------------------------------------------ external, left
node("azure/dns.svg", 135, 300, "Public DNS (axy.com)", ["abc.axy.com CNAME", "spiffe-agw-1df7fd.centralus.", "cloudapp.azure.com"], 48)
node("azure/acr.svg", 135, 540, "ghcr.io · cgr.dev", ["public SPIRE images"], 44)
node("azure/user.svg", 135, 820, "Operator", ["az · kubectl · docker", "(setup only)"], 44)

# ------------------------------------------------------------------ edges (order = draw order; later ones bridge)
edge("M1520,108 V100 H880 V236", "v")                                   # C
edge("M1440,505 H1400 V968 H966", "v")                                   # 3 Entra -> App Gateway
edge("M111,300 H60 V1150 H940 V1086", "g")                                  # DNS CNAME -> App Gateway
edge("M514,408 H560 V258 H618", "p")                                    # TokenReview
edge("M947,410 H1074 V155 H1420 V262 H1438", "w", both=True)            # 2
edge("M514,392 H530 V332 H1066 V140 H1430 V222 H1438", "s", both=True)  # B
edge("M514,400 H545 V346 H1090 V385 H1148", "s")                        # D
edge("M947,424 H1082 V330 H1148", "w")                                  # 4
edge("M444,258 H490 V386", "s")                                         # A
edge("M925,490 V656", "w")                                              # 1
edge("M626,428 H516", "p")                                              # Service -> server
edge("M466,404 H394", "p")                                              # notifier -> ConfigMap
edge("M466,424 H425 V590 H466", "p", both=True)                         # node attestation + SVID sync
edge("M370,480 V612 H466", "p")                                         # ConfigMap -> agent (trust bundle)
edge("M916,980 H810 V890 H540 V770 H514", "v")                           # App Gateway -> internal LB -> Service
edge("M512,760 H740 V600 H674", "v")                                    # Service -> spire-oidc pod
edge("M650,578 V560 H860 V668 H901", "p")                                    # spire-oidc reads JWKS via socket
edge("M514,606 H560 V692 H901", "p")                                    # agent serves socket
edge("M514,618 H572 V800 H903", "p")                                    # agent -> kubelet (attest pods)
edge("M1214,850 H1050 V438 H949", "g")                              # image pull
edge("M966,992 H1080 V700 H1151", "g")                               # App Gateway -> Managed HSM: sign each handshake
edge("M714,1070 H805 V1120 H1360 V850 H1266", "g")                      # kubelet identity -> ACR
edge("M163,540 H298", "g")                                              # public images
edge("M163,820 H278", "g")                                              # operator

# ------------------------------------------------------------------ edge labels
t(1000, 96, "C  Entra fetches AKS issuer discovery + JWKS", size=10.5, color=C["v"], halo=True)
t(1150, 136, "B  SA token → access token", size=10.5, color=C["s"], halo=True)
t(1150, 151, "2  JWT-SVID → access token", size=10.5, color=C["w"], halo=True)
t(431, 540, "attest · :8081", size=10, color=C["p"], halo=True)
t(662, 552, "JWKS via Workload API", size=10, color=C["p"], halo=True)
t(700, 686, "Workload API", size=10, color=C["p"], halo=True)
t(588, 796, "workload attestation", size=10, color=C["p"], halo=True)
t(546, 848, "HTTP :8080 from App Gateway", size=10, color=C["v"], halo=True)
t(1090, 844, "image pull (kubelet identity)", size=10, color=C["g"], halo=True)
t(1086, 800, "signs TLS handshakes", size=10, color=C["g"], halo=True)
t(170, 532, "SPIRE images", size=10, color=C["g"], halo=True)
t(1395, 962, "3  Entra → https://abc.axy.com/… (HTTPS)",
  size=10.5, color=C["v"], halo=True, anchor="end")
t(80, 1145, "abc.axy.com resolves to the Application Gateway public IP", size=10.5, color=C["g"], halo=True)

# ------------------------------------------------------------------ badges
badge(925, 600, "1", "w")
badge(1074, 250, "2", "w")
badge(1400, 820, "3", "v")
badge(1082, 400, "4", "w")
badge(490, 345, "A", "s")
badge(760, 332, "B", "s")
badge(880, 140, "C", "v")
badge(960, 346, "D", "s")

# ------------------------------------------------------------------ legend
region(1420, 560, 345, 470, "#ffffff", "#8c959f", rx=14, sw=1.2)
t(1436, 584, "How the pieces talk", size=14, weight="700")
ly = 612


def leg(c, title, rows):
    global ly
    out.append(f'<line x1="1436" y1="{ly - 4}" x2="1466" y2="{ly - 4}" stroke="{C[c]}" stroke-width="2.5" '
               f'stroke-dasharray="3 4" stroke-linecap="round"/>')
    t(1474, ly, title, size=12, weight="700", color=C[c])
    ly += 18
    for b, s in rows:
        if b:
            badge(1446, ly - 4, b, c)
        for i, line in enumerate(s.split("\n")):
            t(1462, ly + i * 13, line, size=10.5, color="#424a53")
        ly += 13 * len(s.split("\n")) + 6
    ly += 8


leg("w", "Workload → Postgres (via SPIRE)", [
    ("1", "app gets a JWT-SVID from the agent socket\naud api://AzureADTokenExchange · RS256 · 5 min"),
    ("2", "exchanges it at Entra as client_assertion\nfor id-spiffe-workload"),
    ("4", "connects to appdb (TLS 5432)\nas id-spiffe-workload, token = password"),
])
leg("s", "SPIRE server → Postgres (via AKS)", [
    ("A", "webhook injects AZURE_* env + projected\nservice-account token (1 h)"),
    ("B", "azure_postgres datastore exchanges it\nat Entra for id-spire-server"),
    ("D", "connects to database spire"),
])
leg("v", "Entra verifies the signature", [
    ("3", "SPIRE discovery doc + /keys via App Gateway"),
    ("C", "AKS issuer discovery doc + JWKS"),
])
leg("p", "SPIRE internals", [
    ("", "node attestation, SVID sync, TokenReview,\ntrust bundle, workload attestation, Workload API"),
])
leg("g", "Images, certificate, operations", [
    ("", "image pulls, ACR push, Managed HSM signs each\nTLS handshake, DNS CNAME abc.axy.com → App Gateway"),
])

t(32, 1180, "Icons: Microsoft Azure Architecture Icons · Kubernetes icons set (CC BY 4.0)",
  size=10, color="#8c959f")
out.append("</svg>")

with open(sys.argv[1], "w") as f:
    f.write("\n".join(out) + "\n")

