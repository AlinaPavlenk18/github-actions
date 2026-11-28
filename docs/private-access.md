# Private admin access: access map, VPN runbook, port policy

How operators reach the production VM and database without exposing admin ports to the internet.

## Access map

```mermaid
flowchart LR
  subgraph Internet
    U[Users / browsers]
    L[Operator laptop]
  end

  subgraph AWS["AWS eu-central-1 · default VPC 172.31.0.0/16"]
    direction TB
    CVPN[AWS Client VPN endpoint<br/>client CIDR 10.100.0.0/22<br/>split-tunnel, DNS 172.31.0.2]
    subgraph EC2["EC2 172.31.35.62 · EIP 3.67.65.83"]
      NGINX[NGINX :80 / :443]
      APP[App container 127.0.0.1:3000]
      PG[(Postgres :5432<br/>127.0.0.1 + 172.31.35.62)]
      SSH[sshd :22]
      TS[Tailscale subnet router<br/>advertises 172.31.0.0/16]
      RUN[GitHub self-hosted runner]
    end
  end

  GH[GitHub]
  TSC[Tailscale coordination / DERP]
  DNS[(DNS: app.alina-test.pp.ua → 3.67.65.83)]

  U -- "HTTPS 443 (HTTP 80 → redirect)" --> NGINX
  U -.-> DNS
  NGINX --> APP --> PG

  L == "Client VPN (OpenVPN, mTLS, UDP 443)" ==> CVPN
  CVPN == "22, 5432 (SG reference)" ==> SSH
  CVPN == "5432" ==> PG

  L == "Tailscale (WireGuard, outbound only)" ==> TSC
  TSC == "tunnel" ==> TS
  TS == "ACL: tcp 22, 5432 to 172.31.35.62 only" ==> SSH

  RUN -- "outbound HTTPS" --> GH
```

## Port exposure policy

| Port / service | Public internet | Via VPN / private path | Notes |
|---|---|---|---|
| 80, 443 (NGINX) | **Yes** | – | The only public ports. 80 redirects to 443 |
| 22 (SSH) | **No** | Client VPN (SG `sg-02411fde18fb7d840`), Tailscale (ACL) | Public rule for the admin IP removed |
| 5432 (Postgres) | **Never** | Client VPN, Tailscale | Bound to `127.0.0.1` and the private IP only, never `0.0.0.0` |
| 3000 (app) | Never | No | Loopback only; reached through NGINX |
| Tailscale | No inbound ports | – | The router connects out to Tailscale |
| GitHub runner | No inbound ports | – | Connects out to GitHub over HTTPS |

### Security group `sg-07a325f5861f0a18e` (after)

| Direction | Port | Source | Purpose |
|---|---|---|---|
| inbound | 80 | `0.0.0.0/0` | Public web (redirect) |
| inbound | 443 | `0.0.0.0/0` | Public web |
| inbound | 22 | `sg-02411fde18fb7d840` (SG reference) | SSH via Client VPN |
| inbound | 5432 | `sg-02411fde18fb7d840` (SG reference) | Postgres via Client VPN |

Client VPN source-NATs client traffic to its ENIs in the associated subnet, so rules reference the endpoint's security group, not the client CIDR.
Tailscale traffic terminates on the VM itself, so it needs no SG rule; Tailscale ACLs limit it instead.

## Path A: AWS Client VPN (managed)

| Item | Value |
|---|---|
| Endpoint | `cvpn-endpoint-0f141f78d81d91824`, OpenVPN over UDP 443 |
| Authentication | Mutual TLS; private CA (easy-rsa), server certificate in ACM, client certificate `alina.laptop` |
| Client CIDR | `10.100.0.0/22` (no overlap with VPC or home network) |
| Associated subnet | `subnet-05a7edf94dec52564` (subnet of the EC2 instance) |
| Routes | `172.31.0.0/16` → associated subnet |
| Authorization | `172.31.0.0/16`, all authenticated clients |
| Tunnel mode | Split tunnel: only VPC traffic goes through the VPN |
| DNS | VPC resolver `172.31.0.2` |
| Logging | CloudWatch Logs `/vpn/gha-ci-lab` (connection attempts, client CN) |

Connect: AWS VPN Client → profile `gha-ci-lab` → Connect. The `.ovpn` file contains the client private key and is never committed.

## Path B: Tailscale subnet router (DigitalOcean-friendly pattern)

| Item | Value |
|---|---|
| Router | `gha-ci-lab-router` on the EC2 instance (on DigitalOcean this would be a small router droplet in the VPC) |
| Advertised route | `172.31.0.0/16`, approved in the admin console |
| ACL | `autogroup:member` → `172.31.35.62` on `tcp:22`, `tcp:5432` only |
| Key expiry | Disabled for the router |
| Inbound ports | None |

## Verification (laptop)

| Check | No VPN | Client VPN | Tailscale |
|---|---|---|---|
| `3.67.65.83:22` | blocked | blocked | blocked |
| `3.67.65.83:5432` | blocked | blocked | blocked |
| `172.31.35.62:22` | no route | **open** | **open** |
| `172.31.35.62:5432` | no route | **open** | **open** |
| `172.31.35.62:80` | no route | open (SG allows 80) | **blocked by ACL** |
| `https://app.alina-test.pp.ua` | 200 | 200 | 200 |

`psql` connected to `172.31.35.62:5432` as `notes_app` through both paths.

## Choosing the access pattern

| Pattern | Use it when | Avoid it when |
|---|---|---|
| **Client-to-site VPN** (AWS Client VPN, Azure P2S, WireGuard, Tailscale) | Humans need network-level access to several private hosts and ports (SSH, DB tools, admin UIs) from laptops | Only one occasional SSH session is needed (a bastion or session manager is simpler) |
| **Site-to-site VPN** | Connecting a whole office or on-prem network to a VPC/VNet permanently | Individual remote operators |
| **Bastion / jump host** (or AWS SSM Session Manager, Azure Bastion) | Occasional shell access, strong per-session audit, no client software | DB GUIs and many ports; a bastion becomes a tunnel farm |
| **Private endpoints** (PrivateLink, Azure Private Endpoint, managed DB private networking) | Services inside the cloud must reach a managed service without the internet | Laptops outside the cloud (they still need a VPN to reach the private endpoint) |
| **Public IP allow list** | Short-lived, single fixed admin IP, nothing better available | Dynamic home IPs, teams, or anything sensitive: it breaks when IPs change and is easy to over-open |

Rule of thumb: public apps expose only 80/443; everything administrative sits behind an identity-aware private path. Managed databases should use private networking plus trusted sources, not broad public allow lists.

## Break-glass

If both VPN paths are unavailable: in the AWS Console temporarily add an inbound rule `22` from your current IP `/32` to `sg-07a325f5861f0a18e`, fix the issue, and remove the rule again.