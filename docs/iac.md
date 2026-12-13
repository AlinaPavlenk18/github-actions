# Infrastructure as Code: scope, workflow and click-ops inventory

Terraform reproduces the M07 VM stack (VM + firewall + DNS) as a **staging** environment.
Code: [`infra/staging/`](../infra/staging/) · Workflows: [`terraform-plan.yml`](../.github/workflows/terraform-plan.yml), [`terraform-apply.yml`](../.github/workflows/terraform-apply.yml)

## What the code manages

| Resource | Terraform address | Notes |
|---|---|---|
| EC2 Ubuntu 24.04 (t3.micro) | `aws_instance.web` | user_data installs Docker + NGINX and runs `ghcr.io/alinapavlenk18/gha-ci-lab`; IMDSv2 required; encrypted gp3 root volume |
| Security group + rules | `aws_security_group.web`, `aws_vpc_security_group_*_rule.*` | In: 80, 443 from internet. Out: 80, 443. **No port 22** |
| Instance role + profile | `aws_iam_role.ec2`, `aws_iam_instance_profile.ec2` | Only `AmazonSSMManagedInstanceCore`; shell via `aws ssm start-session` |
| Elastic IP | `aws_eip.web`, `aws_eip_association.web` | Stable public IP while the stack exists |
| DNS A record | `aws_route53_record.web` | `staging.lab.alina-test.pp.ua` → EIP, TTL 60 |

Looked up, not managed: default VPC, latest Canonical Ubuntu AMI, hosted zone `lab.alina-test.pp.ua`.

## What is still click-ops, and why

| Item | Why not in this Terraform stack | Plan |
|---|---|---|
| **Production VM** `3.67.65.83` (M07–M16: NGINX, certbot, runner, Postgres, Tailscale, CloudWatch agent) | Hand-built and running prod; destroy/recreate tests must not take the site down. Importing it would also import years of manual changes as "intended" | Rebuild prod from this code (with TLS + runner bootstrap) and cut over DNS, rather than `terraform import` |
| **Bootstrap**: state bucket `gha-ci-lab-tfstate-880561240946`, hosted zone `lab.alina-test.pp.ua`, IAM roles `gha-ci-lab-tf-plan` / `-tf-apply`, GitHub OIDC provider | Chicken-and-egg: the state backend and the identity Terraform runs as must exist before Terraform can run. The zone is long-lived so its name servers (and the delegation) never change on destroy | Separate `infra/bootstrap` stack with local state migrated to S3 |
| **NS delegation** for `lab` in the parent Route 53 zone `alina-test.pp.ua` | Parent zone `alina-test.pp.ua` (delegated from NIC.UA) holds production DNS records and is intentionally outside the staging stack | Manage the parent zone and subzone delegation in a separate shared DNS/bootstrap Terraform stack |
| RDS, SSM parameters, CloudWatch dashboard/alarms, SNS, S3 backup bucket (M09–M16) | Created by CLI during earlier modules | Codify module by module; observability and backups first |
| Sentry, UptimeRobot | Third-party SaaS | Terraform providers exist for both |

**Rule:** a resource is either managed by Terraform or by hand, never both. If something in `infra/` must change, change the code and let the pipeline apply it.

## State

| Setting | Value |
|---|---|
| Backend | S3 `gha-ci-lab-tfstate-880561240946`, key `staging/vm-stack.tfstate`, region `eu-central-1` |
| Encryption | SSE at rest + `encrypt = true`; HTTPS-only bucket policy |
| History | Bucket versioning (restore a previous state version if a run corrupts it) |
| Locking | S3-native lock file `staging/vm-stack.tfstate.tflock` (`use_lockfile = true`) |
| Access | Plan role: read-only (`s3:GetObject`), plans run with `-lock=false`. Apply role: read/write on `staging/*` only. No AWS keys on any laptop |

## Pipeline

```
PR touching infra/**
 ├─ Checkov (IaC security scan)                   → required check
 └─ terraform fmt · init · validate · plan         → check + plan posted as PR comment
       (OIDC role gha-ci-lab-tf-plan, subject pull_request, read-only)

merge to main (infra/staging/**) or manual run (apply | destroy)
 └─ environment "iac" (required reviewer)
       → plan → apply → smoke check [http://staging.lab.alina-test.pp.ua/health](http://staging.lab.alina-test.pp.ua/health)
       (OIDC role gha-ci-lab-tf-apply, subject environment:iac)

daily 06:17 UTC
 └─ plan -detailed-exitcode → red run + email if drift
```

## IAM for Terraform

| Role | Trusted subject | Can do |
|---|---|---|
| `gha-ci-lab-tf-plan` | `…:pull_request`, `…:ref:refs/heads/main` | Describe EC2, read Route 53 and IAM metadata, read state. **Cannot** read SSM parameters or S3 data (that is why `ReadOnlyAccess` was not used) |
| `gha-ci-lab-tf-apply` | `…:environment:iac` | `ec2:*`; change records in the `lab` zone only; create roles/profiles named `gha-ci-lab-staging-*` and attach only `AmazonSSMManagedInstanceCore`; read/write state |

Known gap: `ec2:*` is broader than needed. Next step: tag-based conditions (`aws:RequestTag/Environment = staging`, `aws:ResourceTag/Environment = staging`) so the apply role cannot touch production instances.

## Drift

Observed during the lab:

| Manual change | What `terraform plan` showed | Lesson |
|---|---|---|
| Route 53 record TTL 60 → 300 in the console | `~ ttl = 300 -> 60` | Managed attributes are detected and reverted on the next apply |
| Extra inbound rule 22/tcp added to the managed security group | **No changes** | Rules defined as separate resources do not see unmanaged siblings: the hole exists but the code does not know about it |

Mixing click-ops and IaC on the same resources causes silent divergence, surprise reverts on the next apply, and reviews that no longer reflect reality.

## Reproducibility log

| Date | Action | Result | Duration | Run |
|---|---|---|---|---|
| 2026-12-06 | apply (first) | 12 added, smoke OK | 39 s (total 1m 54s) | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47644844960` |
| 2026-12-06 | destroy | 11 destroyed, DNS record gone | 37 s (job 58 s) | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47649405523` |
| 2026-12-06 | apply (recreate) | 12 added, new EIP, DNS updated, smoke OK | 36 s (job 2m 04s with smoke; total 2m 17s) | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47651648524` |

## Security scan

Checkov runs on every PR. Fixed in this module: `CKV_AWS_79` (IMDSv2 required) and `CKV_AWS_8` (encrypted root volume).
Accepted with justification in code: `CKV_AWS_260` (public web server needs HTTP from the internet), `CKV_AWS_126` (detailed monitoring is paid; basic metrics are enough for staging).