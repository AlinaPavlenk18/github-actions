# Disaster recovery: gha-ci-lab databases

One-page DR note. Last drill: `2026-11-29` · Owner: Alina Pavlenko · Review: after every drill and at least quarterly.

## Summary

| Database | Role | RPO (max data loss) | RTO (measured) | Backups live in | Retention |
|---|---|---|---|---|---|
| **RDS PostgreSQL** `gha-ci-lab-pg` (eu-central-1) | Production data for the app | **≈ 5 min** (PITR, transaction logs) | **≈ 30 min** (PITR to new instance 24 min + verify 1 min + app switch ≈ 5 min est.) | RDS automated backups (eu-central-1); manual snapshot copy in **eu-west-1** | Automated: 1 day PITR (AWS Free Tier limit; 7 days in prod). Manual snapshot: until the next drill |
| **VM PostgreSQL** (Docker, M08) on the prod EC2 | Fallback / pre-RDS data | **≤ 6 h** (cron every 6 h) | **123 s** (from S3 file to verified DB in a fresh container) | Local `~/db/backups` (same VM) + **S3 `gha-ci-lab-backups-880561240946-euw1` in eu-west-1** | Local: 7 days. S3: 30 days (+7 days for overwritten versions) |

RPO and RTO are measured values from the last drill, not targets. Re-measure after any change to size, instance class or process.

## Where backups live and who can touch them

| Copy | Location | Separate from primary? | Write access | Delete access |
|---|---|---|---|---|
| VM dumps (local) | `/home/deploy/db/backups` on the prod EC2 | No (same VM) | `backup.sh` (cron, user `deploy`) | `backup.sh` (local retention) |
| VM dumps (offsite) | S3 `s3://gha-ci-lab-backups-880561240946-euw1/vm-postgres/` | **Yes**: other region, other service | EC2 role: `s3:PutObject` on this prefix only | Admin only; versioning + lifecycle |
| RDS automated backups | RDS, eu-central-1 | Separate storage, same region | AWS | Removed when the instance is deleted with `--delete-automated-backups` |
| RDS manual snapshot | eu-central-1 + copy in **eu-west-1** | **Yes** (copy) | Admin | Admin |

Integrity: every VM dump is checked with `pg_restore -l` right after creation and uploaded with its SHA-256 in object metadata.

## Restore runbook A: RDS point-in-time restore

1. Pick the restore time (UTC) just before the incident. It must be ≤ `LatestRestorableTime`:
   `aws rds describe-db-instances --db-instance-identifier gha-ci-lab-pg --query "DBInstances[0].LatestRestorableTime"`
2. Restore to a **new** instance (the original is never overwritten):
   ```bash
   aws rds restore-db-instance-to-point-in-time \
     --source-db-instance-identifier gha-ci-lab-pg --target-db-instance-identifier gha-ci-lab-pg-restore \
     --restore-time <YYYY-MM-DDTHH:MM:SSZ> --db-instance-class db.t4g.micro \
     --db-subnet-group-name gha-ci-lab-db --vpc-security-group-ids sg-0e2f01352a42fb32d --no-publicly-accessible
   aws rds wait db-instance-available --db-instance-identifier gha-ci-lab-pg-restore
   ```
   If the source instance is gone, use `--source-dbi-resource-id` (automated backups retained) or restore from the latest snapshot (`restore-db-instance-from-db-snapshot`, also possible in eu-west-1 from the copy).
3. Verify from the VM (TLS verify-full): row count and checksum of `notes`, plus the data that was lost.
4. Switch the app: GitHub → Environments → `production` → `DB_HOST` = new endpoint → run *Deploy Production* (approval) → `/health/db` shows `status: ok`, `managed: true`.
5. After the incident: rename or delete the old instance, re-enable backups on the new one (7 days on a paid plan; 1 day on Free Tier), update `/gha-ci-lab/prod/rds/endpoint` in SSM.

## Restore runbook B: VM Postgres from the offsite dump

Needs only the S3 object; works on any machine with Docker.

1. Find the latest dump and its checksum (admin, CloudShell):
   ```bash
   aws s3 ls s3://gha-ci-lab-backups-880561240946-euw1/vm-postgres/ --recursive --region eu-west-1 | sort | tail -1
   aws s3api head-object --bucket gha-ci-lab-backups-880561240946-euw1 --key <key> --region eu-west-1 --query Metadata.sha256
   aws s3 presign s3://gha-ci-lab-backups-880561240946-euw1/<key> --expires-in 900 --region eu-west-1
   ```
2. Download, verify SHA-256, start a fresh `postgres:16-alpine` (user `app`, database `notes`), wait for `pg_isready`.
3. `pg_restore -U app -d notes --no-owner --exit-on-error <dump>`.
4. Verify: `SELECT count(*), md5(string_agg(id || ':' || body, ',' ORDER BY id)) FROM notes;` equals the value recorded before the incident (`101 | 380d37ade1ec3337b1764f9f7e06e874`).
5. On a rebuilt VM: restore into the Compose stack from M08 (`~/db`), recreate role `notes_app` from SSM, redeploy the app.

## Drill log

| Date | Drill | Result | Measured |
|---|---|---|---|
| `2026-11-29` | VM DB: S3 dump → fresh container on a laptop | 101 rows, checksum `380d37ade1ec3337b1764f9f7e06e874` matches, SHA-256 matches | RTO `123 s` (includes Docker Desktop start) |
| `2026-11-29` | RDS PITR to `2026-11-29T11:26:00Z` after `DROP TABLE dr_drill` (`11:27:46Z`) | Both `dr_drill` rows back, `notes` checksum matches (`101` rows) | Provisioning `23 min 55 s` (until `available`); total RTO `≈ 30 min` (incl. ~5 min est. app switch) |

## Known gaps

- VM database RPO is 6 h; continuous WAL archiving (pgBackRest, M08 + S3) would bring it to minutes.
- RDS automated backup retention is capped at 1 day by the AWS Free Tier; upgrading the account plan allows the standard 7-day window.
- RDS automated backups are in one region; the cross-region copy is a manual snapshot. For automatic offsite: RDS cross-region automated backup replication or AWS Backup copy jobs.
- Restores require the RDS master password from SSM `/gha-ci-lab/admin/...`. If SSM is unavailable, use `aws rds modify-db-instance --master-user-password` on the restored instance.