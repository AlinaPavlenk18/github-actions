# Pipeline speed and hardening (M21)

Where pipeline time goes, what was optimised, and which controls protect production releases.
Repos: `github-actions` (Node), [`github-ci-java`](https://github.com/AlinaPavlenk18/github-ci-java) (Maven, JDK 25 with `release 17`), [`github-ci-dotnet`](https://github.com/AlinaPavlenk18/github-ci-dotnet) (.NET 10).

## Before / after timings

Measured with [`scripts/workflow-timings.sh`](../scripts/workflow-timings.sh) on successful `main` runs:
"before" = last 10 runs before the change, "after" = 3 warm runs after the merge.
The first run after the merge fills the caches, so it is not counted.

| Repo · workflow | Before: avg wall (s) | After: avg wall (s) | Change | Main reason |
|---|---|---|---|---|
| github-actions · CI | 69 | 63 | −9 % | Postgres health check every 5 s instead of 10 s; npm cache; PR runs superseded by a new push are cancelled |
| github-actions · Docker Publish | 127 | 75 | −41 % | Image built **once** (was built twice); build stage no longer runs `npm ci`; scoped layer cache |
| github-ci-java · CI | 37 | 24 | −35 % | One job with `mvn -B -ntp verify` instead of `compile` + `test` (compiled twice) |
| github-ci-java · Docker Publish | 143 | 107 | −25 % | Image built once; scoped layer cache (−34 % without the one run that changed `pom.xml`) |
| github-ci-dotnet · CI | 57 | 32 | −44 % | One job: `restore --locked-mode` → `build --no-restore` → `test --no-build`; NuGet cache via `packages.lock.json` |
| github-ci-dotnet · Docker Publish | 181 | 66 | −64 % | Image built once; restore of App + Core only; scoped layer cache |

Run-to-run noise is about ±10 s, so the −6 s in Node CI is a trend; the Docker results are stable.

### Where the time was spent (before)

Share = time of the step / average wall time of its workflow.

| Repo | Step | Before | Approx. share | Fix |
|---|---|---|---|---|
| Node | Second `docker build` inside the push step | 56 s | 44 % of Docker Publish | Push the already loaded and scanned image (now 8 s) |
| Node | Image build for scanning | 14 s | 11 % | No `npm ci` in the build stage (it only copies files), scoped cache (now 7 s) |
| Node | Postgres service start (`Initialize containers`) | 22 s | 32 % of CI | `--health-interval 5s` (now 14 s) |
| Node | `npm ci` in 5 jobs | 2–3 s each | small | `cache: npm` for stability, not speed: few dependencies |
| Java | Compilation twice (`build` job, then `test` job) | 6 + 10 s | 44 % of CI | One `mvn verify` (now 9 s) |
| .NET | `dotnet restore` twice, `test` rebuilding | 8 + 8 + 11 s | 49 % of CI | Restore once, `--no-build` (now 3 + 2 s) |
| .NET | Second image build for the push | 62 s | 34 % of Docker Publish | Push the scanned image (now 8 s) |
| All | Trivy DB download and scan, SBOM | 31–71 s | 23–50 % | Kept on purpose: security gate. Now the longest part; next step is one Trivy run with a cached DB |
| Node | Job start-up (runner, checkout, setup-node) | ~6 s per job | – | Accepted: the Node jobs stay separate because they are required status checks |

## Caching

| Repo | Dependencies | Docker layers |
|---|---|---|
| Node | `actions/setup-node` `cache: npm` (key = `package-lock.json` hash) | `cache-from/to: type=gha,scope=gha-ci-lab,mode=max`; Dockerfile copies `package*.json` before sources |
| Next.js app | – | `type=gha,scope=nextjs` |
| Java | `actions/setup-java` `cache: maven` (~19 MB restored) | `scope=java`; Dockerfile runs `mvn dependency:go-offline` before `COPY src` |
| .NET | `actions/setup-dotnet` `cache: true` keyed on `packages.lock.json` (`RestorePackagesWithLockFile`), `restore --locked-mode` | `scope=dotnet`; Dockerfile restores App + Core from `*.csproj` + lock files before `COPY src/` |

Separate `scope`s keep images from evicting each other's cache. GitHub Actions cache storage is limited per repository; old entries are evicted automatically and can be removed under Actions → Caches.
Signs that a cache worked: `Cache restored from key: …` in the setup step, `importing cache manifest from gha` and `CACHED` layers in the image build.

## Build once, deploy many

```
PR / main push ─▶ Docker Publish: build once ─▶ smoke test (Java, .NET) ─▶ SBOM + Trivy gate ─▶ push the same image (sha-xxxxxxx, digest in summary)
workflow_dispatch Deploy Production(image_tag)
  preflight (GitHub-hosted, no secrets): tag must be sha-…/vX.Y.Z, commit must be on main, image must exist → resolve digest
  [approval: environment production]
  deploy (self-hosted): blue/green with image tag@digest  → exactly the bytes that were scanned
  notify (Slack + Notion)
```

The production deploy never rebuilds. Mutable tags (`latest`) are rejected.

### Why the image must also be run, not only scanned

In `github-ci-dotnet` the projects targeted `net8.0`, while the image was built on `sdk:10.0` and ran on `runtime:10.0`.
SDK 10 builds a `net8.0` project without errors, so the pipeline was green, but the published image did not start:
`You must install or update .NET to run this application` (exit code 150). Scanners check packages, not whether the app starts.
The fix moved the projects to `net10.0`; the new smoke test (`docker run --rm` + `grep -F` of the expected output) runs right after the build and before the push.
[PR #27](https://github.com/AlinaPavlenk18/github-ci-dotnet/pull/27) proves it: with the App set back to `net8.0` the run fails on the smoke step and nothing is pushed.
In `github-ci-java` the same kind of drift existed (tests on JDK 17, image built on 24, run on 25); CI, build and runtime now all use JDK 25 LTS.

## Release controls

| Control | Where | Effect |
|---|---|---|
| Ruleset on `main` | Settings → Rules | PR required, no force push, no deletion, no bypass, branch up to date. Required checks (Node): `lint`, `build`, `test (20)`, `test (22)`, `integration-test`, `docker-build-push`, `dependency-review`; (Java, .NET): `build`, `docker-build-push` |
| Ruleset on tags `v*` | Settings → Rules | Only repository admins can create, update or delete release tags |
| Environment `production` | Settings → Environments | Required reviewer, deployment branch `main` only, admins cannot bypass |
| Concurrency `prod-vm` | `deploy-prod.yml`, `rollback-prod.yml` | One production change at a time; never cancelled mid-flight |
| Concurrency per ref | `ci.yml`, `docker-publish.yml` | Superseded PR runs are cancelled; `main` runs always finish |
| Preflight | `deploy-prod.yml` | Rejects mutable tags, images not built from `main`, missing images, before anyone is asked to approve |
| Smoke test | `docker-publish.yml` (Java, .NET) | An image that does not start is never pushed |
| Timeouts | all jobs | A hung job cannot block the queue for 6 h |

The classic branch protection rule from M02 was deleted: it required a check named `test`, which no longer exists, and an approval that a single maintainer cannot give.
Rulesets are not available for private repos on the Free plan, so `github-ci-java` and `github-ci-dotnet` were made public.

## Secure GitHub Actions usage

| Practice | Status |
|---|---|
| Third-party actions pinned to full commit SHA (`# vX` comment kept); Dependabot updates the pins in one grouped PR | `scripts/pin-actions.sh` applied to all workflows (73 references in 15 files here) |
| `GITHUB_TOKEN` read-only by default; workflows declare `permissions:`; write only where needed (`packages: write`, `id-token: write`, `pull-requests: write`) | Done |
| `persist-credentials: false` on checkouts that do not push | Done |
| User input (`workflow_dispatch` inputs) passed through `env:` and validated by regex, never interpolated into shell code | Done in `deploy-prod.yml` |
| No secrets passed into image builds | `DOCKERHUB_TOKEN` removed from the build step |
| Secrets masked (`::add-mask::` for values fetched at runtime), never echoed, notify secrets only in environment `notify` | M09, M20 |
| Cloud access via OIDC, no long-lived cloud keys: AWS (M11, M17), Azure (M10, M19); VM uses an instance role (M09) | Done |
| Remaining long-lived secrets | `DOCKERHUB_TOKEN` (scoped access token), `SLACK_WEBHOOK_URL`, `NOTION_TOKEN`: rotation steps in `docs/release-log.md` |
| Workflows started by Dependabot get no Actions secrets | `github-ci-java`: the Docker Hub image is skipped when the secret is empty, so Dependabot PRs stay green |
| Actions cannot create or approve PRs; fork PRs need approval before workflows run | Settings → Actions → General |

## Verification log

| Date | Check | Result |
|---|---|---|
| 2026-12-12 | Direct push to `main` | Rejected by ruleset: `GH013`, 7 of 7 required checks expected |
| 2026-12-12 | PR with a failing required check ([#85](https://github.com/AlinaPavlenk18/github-actions/pull/85), broken lint) | Merge button blocked |
| 2026-12-12 | Deploy Production with `latest` | Preflight failed before approval; run [49028994697](https://github.com/AlinaPavlenk18/github-actions/actions/runs/49028994697) |
| 2026-12-12 | Deploy Production run from a feature branch | Blocked by environment branch rule; run [49029195828](https://github.com/AlinaPavlenk18/github-actions/actions/runs/49029195828) |
| 2026-12-12 | Deploy Production with `sha-3ee3098` from main | Preflight OK → approval → deploy 38 s → Slack + Notion; run [49029413334](https://github.com/AlinaPavlenk18/github-actions/actions/runs/49029413334) |
| 2026-12-12 | Two Deploy Production runs started together | Second waited (`prod-vm`), no overlap; runs [49029776923](https://github.com/AlinaPavlenk18/github-actions/actions/runs/49029776923), [49029790095](https://github.com/AlinaPavlenk18/github-actions/actions/runs/49029790095) |
| 2026-12-12 | `github-ci-dotnet`: direct push / PR with a broken test ([#26](https://github.com/AlinaPavlenk18/github-ci-dotnet/pull/26)) | Rejected / merge blocked |
| 2026-12-12 | `github-ci-dotnet`: App back on `net8.0` ([#27](https://github.com/AlinaPavlenk18/github-ci-dotnet/pull/27)) | Smoke test failed, image not pushed |
| 2026-12-13 | `github-ci-java`: direct push / PR with a broken test ([#21](https://github.com/AlinaPavlenk18/github-ci-java/pull/21)) | Rejected / merge blocked |
| 2026-12-13 | `github-ci-java`: broken `CMD` ([#22](https://github.com/AlinaPavlenk18/github-ci-java/pull/22)) | Smoke test failed, image not pushed |
