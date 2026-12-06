#!/usr/bin/env bash
# Read-only AWS cost audit for gha-ci-lab: lists billable leftovers in every enabled region.
# Safe to run at any time: it only calls Describe/List APIs (no Cost Explorer calls, which are paid).
# Usage (AWS CloudShell or any shell with AWS CLI v2 and admin read access):
#   ./cost-audit.sh | tee cost-audit-$(date +%F).txt
set -uo pipefail

FOUND=0
check() {   # check <region> <label> <aws cli args...>   prints only when something is found
  local region=$1 label=$2; shift 2
  local out
  out=$("$@" --region "$region" --output text 2>/dev/null | sed '/^None$/d;/^[[:space:]]*$/d')
  if [ -n "$out" ]; then
    printf '[%s] %s\n' "$region" "$label"
    sed 's/^/    /' <<<"$out"
    FOUND=1
  fi
}

echo "AWS cost audit · account $(aws sts get-caller-identity --query Account --output text) · $(date -u +%FT%TZ)"
REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text)

for r in $REGIONS; do
  check "$r" "EC2 instances (running/stopped; stopped still pay for EBS + IPs)" \
    aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
    --query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType,Tags[?Key==`Name`]|[0].Value,Tags[?Key==`Environment`]|[0].Value]'
  check "$r" "EBS volumes NOT attached (orphaned)" \
    aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].[VolumeId,Size,VolumeType,CreateTime]'
  check "$r" "Elastic IPs NOT associated (orphaned, billed hourly)" \
    aws ec2 describe-addresses --query 'Addresses[?AssociationId==`null`].[PublicIp,AllocationId]'
  check "$r" "Elastic IPs in use (public IPv4 is billed hourly)" \
    aws ec2 describe-addresses --query 'Addresses[?AssociationId!=`null`].[PublicIp,InstanceId]'
  check "$r" "EBS snapshots owned by this account" \
    aws ec2 describe-snapshots --owner-ids self --query 'Snapshots[].[SnapshotId,VolumeSize,StartTime,Description]'
  check "$r" "NAT gateways (hourly + per-GB)" \
    aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available --query 'NatGateways[].[NatGatewayId,State,SubnetId]'
  check "$r" "Load balancers (hourly)" \
    aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,Type,State.Code]'
  check "$r" "Client VPN endpoints (hourly per association + per connection)" \
    aws ec2 describe-client-vpn-endpoints --query 'ClientVpnEndpoints[?Status.Code!=`deleted`].[ClientVpnEndpointId,Status.Code]'
  check "$r" "RDS instances" \
    aws rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus,DBInstanceClass,AllocatedStorage]'
  check "$r" "RDS manual snapshots (kept until deleted)" \
    aws rds describe-db-snapshots --snapshot-type manual --query 'DBSnapshots[].[DBSnapshotIdentifier,AllocatedStorage,SnapshotCreateTime]'
  check "$r" "RDS retained automated backups (instance already deleted)" \
    aws rds describe-db-instance-automated-backups --query 'DBInstanceAutomatedBackups[?Status==`retained`].[DBInstanceIdentifier,Status]'
  check "$r" "ECS clusters" \
    aws ecs list-clusters --query 'clusterArns'
  check "$r" "ECR repositories" \
    aws ecr describe-repositories --query 'repositories[].repositoryName'
  check "$r" "CloudWatch log groups WITHOUT retention (stored forever)" \
    aws logs describe-log-groups --query 'logGroups[?retentionInDays==null].[logGroupName,storedBytes]'
done

echo
echo "== global =="
echo "S3 buckets:"
aws s3api list-buckets --query 'Buckets[].Name' --output text | tr '\t' '\n' | sed 's/^/    /'
echo "CloudFront distributions:"
aws cloudfront list-distributions --query 'DistributionList.Items[].[Id,DomainName,Enabled]' --output text 2>/dev/null | sed 's/^/    /'
echo "Route 53 hosted zones (0.50 USD/month each):"
aws route53 list-hosted-zones --query 'HostedZones[].[Name,ResourceRecordSetCount]' --output text | sed 's/^/    /'
echo "AWS Budgets:"
aws budgets describe-budgets --region us-east-1 --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --query 'Budgets[].[BudgetName,BudgetLimit.Amount,CalculatedSpend.ActualSpend.Amount]' --output text 2>/dev/null | sed 's/^/    /'

echo
[ "$FOUND" -eq 0 ] && echo "No regional billable resources found." || echo "Review every item above: keep (and tag) or delete."
