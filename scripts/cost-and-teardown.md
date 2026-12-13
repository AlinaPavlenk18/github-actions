# Cost management and lab teardown

How spend is attributed, where alerts go, which traps this course hit, and how to clean up after every module.

## Tag scheme

| Key | Values | Purpose |
|---|---|---|
| `Project` | `gha-ci-lab` | Attribute spend to the project |
| `Environment` | `prod` · `staging` · `lab` · `shared` | Separate production from experiments and bootstrap |
| `Owner` | `alina.pavlenko` | Who to ask before deleting |
| `ManagedBy` | `terraform` · `manual` | Whether hand edits are allowed (never on `terraform`) |
| `ExpiresOn` | `YYYY-MM-DD` (staging/lab only) | Past this date the resource is a deletion candidate |

Where tags come from:

| Scope | How |
|---|---|
| Staging stack (`infra/staging`) | Terraform `default_tags` on the provider: every resource gets the full set automatically |
| Production (hand-built in M07–M16) | Applied once by CLI (`ec2 create-tags`, `resourcegroupstaggingapi tag-resources`, `route53 change-tags-for-resource`) |
| Azure (if any resource group exists) | `az group update --tags …` |

Cost allocation tags `Project`, `Environment`, `Owner` are activated in Billing, so Cost Explorer can group spend by them (effective for new spend, up to 24 h delay).
Untagged resources: Tag Editor → `eu-central-1`, `eu-west-1` → `Project: (not tagged)` (only default VPC networking objects remain untagged).

## Budgets and alerts

| Cloud | Budget | Alerts | Channel |
|---|---|---|---|
| AWS | `gha-ci-lab-monthly`, 10 USD/month, all services | Actual > 50 %, Actual > 80 %, **Forecast > 100 %** | Email + SNS `gha-ci-lab-alerts` (same topic as the 5xx alarm) |
| AWS | Free Tier usage alerts | AWS-defined thresholds | Email |
| AWS (optional) | Cost Anomaly Detection (`Default-Services-Monitor`, AWS services) | Active monitor, daily summary | Email |
| Azure | `gha-ci-lab-azure`, 10 USD/month on *Azure for Students* | Actual 50 %, 80 %, Forecast 100 % | Email |
| DigitalOcean | n/a: not used in this course | – | – |

Alert path tested on 2026-12-06 with a temporary 1 USD budget (`gha-ci-lab-alert-test`, threshold 1 %); email received `14:56 UTC`; test budget deleted.

## Cost traps met in this course

| Trap | Where we met it | How it was handled |
|---|---|---|
| **Load balancers** bill hourly even with no traffic | M11 ALB in front of ECS | Deleted after evidence; recreated only for M15 |
| **NAT gateway** (hourly + per GB) | M11 design | Avoided: tasks in public subnets with inbound blocked by SG |
| **Client VPN** (per subnet association hour + per connection hour) | M12 | Deleted the same day; Tailscale kept as free admin path |
| **Managed DB left running** | M13 RDS | Stopped/deleted when not needed; app can switch back to the local DB by variables |
| **Snapshots and cross-region copies** never expire | M14 drill snapshots (eu-central-1 + eu-west-1) | Deleted after the drill (this module) |
| **Public IPv4 addresses** bill hourly, attached or not | Prod EIP, M11 tasks/ALB, M17 staging EIP | Release unused EIPs; staging destroyed from code |
| **Idle VMs** | M17 staging stack | `ExpiresOn` tag + destroy via *Terraform Apply* |
| **Logs stored forever** | Log groups created without retention | Retention 7–14 days on every group |
| **Paid-per-call APIs** | Cost Explorer API | Use the console; the audit script uses only free Describe/List calls |
| **Egress / cross-region transfer** | M14 offsite copies to eu-west-1 | Small dumps only; avoid copying large data cross-region without need |
| **Azure App Service plan** bills even with apps stopped | M10 B1 plan | Delete the whole resource group |

## Lab teardown checklist (after every module)

Run before closing the module:

1. [x] Evidence collected (runs, screenshots, URLs): deleting first makes it impossible later.
2. [x] Module-specific cleanup done (table below).
3. [x] `./scripts/cost-audit.sh` in CloudShell shows only expected items (prod VM + its EIP, RDS if active, backups bucket, state bucket, hosted zones).
4. [x] Azure: `az group list -o table` shows no lab resource groups.
5. [x] GitHub: workflows pointing at deleted resources are **disabled** (Actions → workflow → Disable).
6. [x] Anything kept on purpose is tagged with `Owner` and, for labs, `ExpiresOn`.
7. [x] Budget page checked: forecast below the limit.

| Module | Delete after evidence | Keep |
|---|---|---|
| M10 Azure | Resource group `rg-gha-ci-lab` (B1 plan, apps, storage, identity) | – |
| M11 ECS / S3 + CloudFront | ECS service and cluster, ALB, target group, ECR repo, log group, SGs, CloudFront (disable then delete), static bucket, IAM roles | GitHub OIDC provider |
| M12 Client VPN | Endpoint (disassociate first), SG, ACM cert, log group | Tailscale |
| M13/M14 RDS | PITR/restored instances immediately; drill snapshots; main RDS when no longer needed (switch app back first) | S3 backups bucket + cron |
| M15 | ECS (if recreated); broken demo tag and image | Blue/green on the VM |
| M17 staging | *Terraform Apply* → `destroy` | State bucket, hosted zone, Terraform roles (until the end of the course) |

## Final course teardown (order matters)

1. Switch the app to the local DB (remove `DB_HOST`, `DB_SSLMODE`, `DB_SECRET_PARAM` in environment `production`, redeploy), then delete RDS and its snapshots.
2. `terraform destroy` for staging; then delete the hosted zone `lab.alina-test.pp.ua` and the 4 NS records in the parent zone `alina-test.pp.ua`.
3. If the production VM is retired: back up (M14 runbook), remove the self-hosted runner in GitHub Settings, terminate the instance, **release the Elastic IP**, remove the DNS A record `app`.
4. Delete remaining buckets (state, backups) only after exporting anything you need; versioned buckets need all versions deleted.
5. Delete IAM roles created for the course (`gha-ci-lab-*`), the GitHub OIDC provider, SSM parameters, SNS topic, alarms, dashboard, log groups.
6. Delete budgets last, after the final invoice shows no new spend.
7. Run `cost-audit.sh` one last time: only "No regional billable resources found."

## Before / after (this module)

| | Before | Action | After |
|---|---|---|---|
| Orphaned resource | 2 manual RDS snapshots, 20 GB each (`gha-ci-lab-pg-manual-20261129` in `eu-central-1` and `gha-ci-lab-pg-manual-20261129-euw1` in `eu-west-1`), created 2026-11-29 for the M14 drill | Deleted both snapshots (automated RDS backups with 7-day PITR remain; M14 DR note updated) | `RDS manual snapshots` section empty in `cost-audit-after.txt` (verified via `diff`) |
| Log retention | 0 log groups without retention (retention already set in earlier modules) | Verified via `aws logs describe-log-groups` | `Log groups without retention` section empty |
| Azure | `rg-gha-ci-lab` already deleted (`az group list` and `az resource list` returned empty) | Verified clean state; created `gha-ci-lab-azure` monthly budget (10 USD) | No lab resource groups; budget active |
| Staging stack (M17) | `i-01073b95c981d6931` (`t3.micro`) + EIP `3.70.75.179` running in `eu-central-1` | Destroyed via *Terraform Apply* (`action: destroy`) | Only prod VM (`i-01e5f9ba4a3e888f2` / `3.67.65.83`) remains in `eu-central-1` |