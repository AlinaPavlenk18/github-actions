# Managed PostgreSQL (Amazon RDS): network map and access policy

The app's database moved from a Postgres container on the VM (M08) to Amazon RDS for PostgreSQL.

## Network map

```mermaid
flowchart LR
  subgraph Internet
    U[Users]
    L[Admin laptop]
  end

  subgraph VPC["AWS eu-central-1 · default VPC 172.31.0.0/16"]
    subgraph EC2["EC2 app host · SG sg-07a325f5861f0a18e"]
      APP[App container]
      TS[Tailscale subnet router]
    end
    subgraph DBNET["DB subnet group gha-ci-lab-db · subnet-012ba9602aed8e277, subnet-05a7edf94dec52564"]
      RDS[(RDS PostgreSQL 16<br/>gha-ci-lab-pg<br/>PubliclyAccessible = false<br/>SG sg-0e2f01352a42fb32d)]
    end
  end

  U -- "HTTPS 443" --> EC2
  APP -- "5432 · TLS verify-full · user notes_app" --> RDS
  L == "Tailscale (outbound only)" ==> TS
  TS == "5432 · TLS verify-full · ACL: DB subnets only" ==> RDS
  U -. "no route / no rule" .-x RDS
```

## Allowed sources

| Source | How it is allowed | Why |
|---|---|---|
| App host EC2 (`sg-07a325f5861f0a18e`) | RDS SG inbound `tcp 5432` from security group `sg-07a325f5861f0a18e` | The app container runs there; traffic leaves the host with the instance's private IP |
| Admin laptop | Tailscale → subnet router on the EC2 host → RDS. Covered by the same SG rule (the router source-NATs to the host IP). Tailscale ACL allows only `tcp:5432` to `172.31.16.0/20, 172.31.32.0/20` for tailnet members | Admin access without opening the DB to the internet |
| Anyone else | **Not allowed.** No public IP (`PubliclyAccessible=false`), no CIDR rules, RDS SG has no outbound rules | The database never needs to be reachable from outside the VPC |

Security groups are referenced by ID, not IP ranges, so rules survive IP changes.
Trade-off: at the SG level the admin path and the app share one rule because the Tailscale router runs on the app host. Separation comes from Tailscale ACLs and database roles. In production the router would be a separate instance with its own SG and its own RDS rule.

## TLS expectations

| Item | Setting |
|---|---|
| Server | `rds.force_ssl = 1` (default for RDS PostgreSQL 15+): non-TLS connections are rejected with `no pg_hba.conf entry … no encryption` |
| Server certificate CA | `rds-ca-rsa2048-g1` |
| App | `PGSSLMODE=verify-full`, CA bundle mounted at `/etc/ssl/rds/ca.pem` via `NODE_EXTRA_CA_CERTS` |
| Admin tools | psql `sslmode=verify-full sslrootcert=eu-central-1-bundle.pem`; DBeaver SSL mode verify-full with the same bundle |
| CA bundle source | `https://truststore.pki.rds.amazonaws.com/eu-central-1/eu-central-1-bundle.pem`, downloaded by the deploy workflow |

`verify-full` checks both the CA chain and that the certificate matches the endpoint hostname, which protects against man-in-the-middle attacks inside the network.

## Credentials and roles

| Role | Privileges | Secret |
|---|---|---|
| `dbadmin` (master) | Owner of the database objects; admin tasks only | SSM `/gha-ci-lab/admin/rds/master_password`. Outside `prod/*`, so the EC2 instance role cannot read it |
| `notes_app` | `CONNECT` on `notes`, `USAGE` on `public`, `SELECT` on `notes` | SSM `/gha-ci-lab/prod/rds/app_password`, fetched at deploy time (M09 flow) |

## Connection examples (secrets redacted)

App (environment of the container):

```
PGHOST=gha-ci-lab-pg.cbss64kkudtq.eu-central-1.rds.amazonaws.com
PGPORT=5432
PGDATABASE=notes
PGUSER=notes_app
PGPASSWORD_FILE=/run/secrets/db_app_password
PGSSLMODE=verify-full
NODE_EXTRA_CA_CERTS=/etc/ssl/rds/ca.pem
```

Admin (psql through Tailscale or from the VM):

```
psql "host=gha-ci-lab-pg.cbss64kkudtq.eu-central-1.rds.amazonaws.com port=5432 dbname=notes user=dbadmin sslmode=verify-full sslrootcert=eu-central-1-bundle.pem"
# password: from SSM /gha-ci-lab/admin/rds/master_password (never stored in files or history)
```

## Deployment switch and rollback

The DB target is configured with variables of the GitHub environment `production`:

| Variable | RDS | Local container (fallback) |
|---|---|---|
| `DB_HOST` | `gha-ci-lab-pg.cbss64kkudtq.eu-central-1.rds.amazonaws.com` | unset (defaults to `gha-postgres`) |
| `DB_SSLMODE` | `verify-full` | unset (defaults to `disable`; Docker network only) |
| `DB_SECRET_PARAM` | `/gha-ci-lab/prod/rds/app_password` | unset (defaults to `/gha-ci-lab/prod/db/app_password`) |

Rollback: delete the three variables and run *Deploy Production* again.

## Verification

| Check | Result |
|---|---|
| `nslookup gha-ci-lab-pg.cbss64kkudtq.eu-central-1.rds.amazonaws.com` | private IP `172.31.35.37` |
| App `/health/db` | `tls: true`, `managed: true`, `notes: 101`, `secret_version: "1"` |
| Data migration checksum (local vs RDS) | identical (`101 \| 380d37ade1ec3337b1764f9f7e06e874`) |
| Laptop with Tailscale → `gha-ci-lab-pg.cbss64kkudtq.eu-central-1.rds.amazonaws.com:5432` | open, `psql` connects with `verify-full` |
| Laptop without Tailscale | blocked |
| `sslmode=disable` | rejected by the server |
| `notes_app` `INSERT` | `permission denied for table notes` |

## Equivalent patterns on other clouds

| Cloud | Target state |
|---|---|
| DigitalOcean Managed PostgreSQL | Cluster in the same VPC as the app droplets; **trusted sources** limited to the app droplets / tag (and the VPN router droplet); connect via the private hostname; `sslmode=require` with the cluster CA |
| Azure SQL / Azure Database for PostgreSQL | **Private endpoint** in the app VNet with a private DNS zone; *Public network access: Disabled*; if public access is unavoidable, only specific firewall rules (no "Allow Azure services" broad rule); admins via Point-to-Site VPN into the VNet |