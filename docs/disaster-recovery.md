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