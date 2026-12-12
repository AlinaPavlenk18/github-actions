# Deployment visibility and release log

Every production deployment and rollback of `gha-ci-lab` is announced in Slack and recorded in Notion automatically.

## Pattern

| Channel | Purpose | Audience | Retention |
|---|---|---|---|
| Slack `#deployments` (incoming webhook) | "What just happened and what do I do?" One message per deploy/rollback, with status, version, links and a next step on failure | Everyone on the team, right now | Limited history on the free plan: not an audit record |
| Slack `#github` (GitHub for Slack app) | Workflow run cards, approval requests (approve from Slack), PRs, reviews, releases | Engineers | Same as above |
| Notion database **Deployment log** | Auditable record: who deployed what, where, when, with what result | Team, reviewers, incident reviews | Permanent |

Deployment log ≠ release notes: the log records **every attempt** on an environment (including failures and rollbacks); release notes describe **what changed for users** in a version. Release notes can link to log entries.

## What each entry contains

| Field | Slack | Notion property | Source |
|---|---|---|---|
| Kind (deploy / rollback) | ✓ | `Kind` (select) | caller workflow |
| Status (success / failure / cancelled) | ✓ (colour) | `Status` (select) | `needs.<job>.result` |
| Environment | ✓ | `Environment` (select) | input |
| Actor | ✓ | `Actor` (text) | `github.actor` |
| Image tag | ✓ | `Image tag` (text) | workflow input |
| Commit (link) | ✓ | `Commit` (URL) | from `sha-xxxxxxx` tag, else workflow SHA |
| Live version after the run | ✓ | `Live version` (text) | `GET https://app.alina-test.pp.ua/` → `version` |
| Duration | ✓ | `Duration (s)` (number) | job start → notify |
| Workflow run | button | `Run` (URL) | run URL |
| App URL | button | `App URL` (URL) | input |
| Time | message time | `Deployed at` (date) | UTC now |
| Notion entry | button "Deployment log" | – | Notion API response |

On failure the Slack message adds: which version production still serves and a link to the rollback runbook.

## How it is wired

```text
deploy-prod.yml / rollback-prod.yml
  deploy | rollback  (self-hosted runner, environment production, approval)
  notify  needs: deploy, if: always()
          uses: ./.github/workflows/notify-deploy.yml
            runs-on: ubuntu-latest, environment: notify
            1) facts (status, commit, duration, live version)
            2) Notion: POST /v1/pages (Notion-Version 2025-09-03, parent = data source of the database)
            3) Slack:  POST incoming webhook (Block Kit with colour attachment)
```

Design choices:

- Notifications run on a **GitHub-hosted runner**, so the Slack/Notion secrets never reach the production VM.
- Secrets live in environment **`notify`** (deployment branch `main` only, no reviewers): branches and PRs cannot read them, and notifying needs no second approval.
- Notify steps use `continue-on-error`: a Slack or Notion outage never changes the deployment result.
- No third-party actions: only `curl` and `jq`, so no extra supply-chain risk.

## Secrets

| Secret / variable | Where | Rotation |
|---|---|---|
| `SLACK_WEBHOOK_URL` | environment `notify`, secret | api.slack.com → app `gha-ci deploy bot` → Incoming Webhooks → remove and add a new webhook → update the secret |
| `NOTION_TOKEN` | environment `notify`, secret | notion.so/profile/integrations → `gha-ci pipeline` → refresh the secret → update the secret |
| `NOTION_DEPLOY_DB_ID` | environment `notify`, variable | Not secret; changes only if the database is recreated |

Notion integration capabilities: read + insert content only; it is connected to the Deployment log database and nothing else.
Push protection (M05) blocks commits containing Slack webhook URLs or Notion tokens.

## Using the log

| Question | Where to look |
|---|---|
| What is in production right now? | Latest `success` row for `production`, or `Live version` of the latest row |
| What changed before the incident? | Notion view sorted by `Deployed at`, filtered to the incident window |
| How often do deployments fail? | Notion view `Failures` (`Status = failure`) vs all rows |
| Who approved / deployed? | `Actor`; approvals are also visible in the GitHub run and the `#github` channel |
| How long do deploys take? | `Duration (s)`; useful together with RTO from `docs/disaster-recovery.md` |

## Links

- Slack: `#deployments`, `#github` in [`alina-devops-course`](https://alina-devops-course.slack.com)
- Notion: [Deployment log](https://app.notion.com/p/434d0f18f69480d8a5e5e134ded42d17?v=434d0f18f6948082bf90000cae1a5e3f&source=copy_link)
- Workflows: [`notify-deploy.yml`](https://github.com/AlinaPavlenk18/github-actions/blob/main/.github/workflows/notify-deploy.yml), [`deploy-prod.yml`](https://github.com/AlinaPavlenk18/github-actions/blob/main/.github/workflows/deploy-prod.yml), [`rollback-prod.yml`](https://github.com/AlinaPavlenk18/github-actions/blob/main/.github/workflows/rollback-prod.yml)


## Tests performed

| Date | Scenario | Slack | Notion |
|---|---|---|---|
| 2026-12-12 | Successful deploy `sha-0bb7a57` | green `DEPLOY SUCCESS` message with buttons | row `success` (`Live version = 0bb7a57`, `36 s`) |
| 2026-12-12 | Failing deploy `sha-0000000` (image does not exist) | red `DEPLOY FAILURE` message + `"Production keeps serving 0bb7a57"` + runbook link | row `failure`, live version unchanged (`0bb7a57`, `21 s`) |
| 2026-12-12 | Rollback Production (run #2) | green `ROLLBACK SUCCESS` message with buttons (`12 s`) | row `Kind = rollback`, `Status = success` (`0bb7a57`) |
| 2026-12-12 | Rejected deploy `latest` (run #15, rejected approval in `#github`) | rejection card in `#github` + failure alert in `#deployments` | row `Status = failure` (`0 s`), live version unchanged (`0bb7a57`) |