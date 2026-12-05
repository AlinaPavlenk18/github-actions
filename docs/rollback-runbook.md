# Rollback runbook and deployment strategies

How each production target is deployed, which gates protect it, and the exact steps to roll back.
Last practiced: `2026-12-05`.

## Strategy per target

| Target | Strategy | Zero downtime | Gates before users see a release | Automatic rollback |
|---|---|---|---|---|
| **VM** `app.alina-test.pp.ua` (self-hosted runner, Docker Compose, NGINX) | **Blue/green**: `blue` on 127.0.0.1:3001, `green` on 127.0.0.1:3002; NGINX upstream switched with a graceful reload | Yes (verified: `fail=0` during switch) | 1) Docker `HEALTHCHECK` healthy · 2) readiness `/health/db` · 3) smoke `/` on the candidate port · after switch: 4) public smoke via HTTPS | Gate 1–3 failure: candidate stopped, traffic never moves. Gate 4 failure: NGINX switched back |
| **ECS** `gha-ci-lab-svc` (Fargate behind ALB) | **Rolling**: min healthy 100 %, max 200 % | Yes (new task must pass ALB health check before the old one stops) | Task `healthCheck` (`/health`) · ALB target health · workflow smoke | Deployment circuit breaker with rollback; workflow step re-applies the previous task definition if deploy or smoke fails |
| **Azure App Service** (theory; Standard tier not available on the student subscription) | **Deployment slots**: deploy to `staging` slot, warm up, swap | Yes (swap after warm-up) | Slot health check / warm-up path, smoke on the slot URL | Swap back |

Liveness vs readiness: `/health` answers if the process is up (container `HEALTHCHECK`, ECS `healthCheck`); `/health/db` answers if the app can serve requests (database reachable) and is the readiness gate before traffic is switched.

## VM: roll back

### A. Instant: switch back to the previous colour (seconds)

Use when the previous colour is still running (after any successful deploy it is kept).

1. GitHub → Actions → **Rollback Production** → Run workflow → approve `production`.
2. The job checks the previous colour (health + readiness), switches NGINX, runs the public smoke test.
3. Verify: `curl -s https://app.alina-test.pp.ua/` shows the previous `version`.

Manual equivalent on the VM (user `deploy`, via Tailscale):

```bash
cd ~/_work/github-actions/github-actions/deploy   # or any checkout of the repo
./bluegreen.sh status
./bluegreen.sh rollback
```

### B. By image tag (minutes)

Use when the previous colour is gone or an older release is needed.

1. Find the tag: GHCR package `gha-ci-lab` versions or a previous successful *Deploy Production* run (input `image_tag`).
2. GitHub → Actions → **Deploy Production** → `image_tag` = previous tag (e.g. `sha-ebdb4ee`) → approve.
3. All gates run as for a normal deploy; traffic switches only if the old release passes them.

### C. Break-glass (pipeline unavailable)

On the VM as `deploy`:

```bash
printf 'server 127.0.0.1:%s;\n' 3001 > /etc/nginx/gha-ci-lab/active.conf   # 3001 = blue, 3002 = green
sudo -n /usr/sbin/nginx -t -q && sudo -n /usr/bin/systemctl reload nginx
curl -s [https://app.alina-test.pp.ua/](https://app.alina-test.pp.ua/)
```

## ECS: roll back

1. **Automatic:** the circuit breaker rolls back if new tasks fail to become healthy; the workflow re-applies the previous task definition if deploy or smoke fails.
2. **On demand:**
   ```bash
   aws ecs list-task-definitions --family-prefix gha-ci-lab --sort DESC --max-items 3
   aws ecs update-service --cluster gha-ci-lab --service gha-ci-lab-svc --task-definition gha-ci-lab:<N-1>
   aws ecs wait services-stable --cluster gha-ci-lab --services gha-ci-lab-svc
   curl -s http://<alb-dns>/
   ```
   No rebuild: the old revision still points to its immutable ECR tag.

## Azure App Service slots: roll back (reference)

1. Deploy to the `staging` slot, smoke-test `https://<app>-staging.azurewebsites.net`, then **Swap** staging → production.
2. Roll back: **Swap** again. The previous release is still in the `staging` slot after the swap.
   `az webapp deployment slot swap -g <rg> -n <app> --slot staging --target-slot production`

## Practice log

| Date | Target | Exercise | Result | Run |
|---|---|---|---|---|
| `2026-12-05` | VM | Migration legacy → blue (`sha-ebdb4ee`) | gates passed, legacy removed | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47545684739` |
| `2026-12-05` | VM | Zero-downtime deploy blue → green (`sha-97525fa`) under load probe | `fail=0` | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47547924888` |
| `2026-12-05` | VM | Deliberately broken release `v0.15.0-broken` (`/` returns 500) | blocked by candidate smoke test; traffic stayed on `green`; probe `fail=0` | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47548807458` |
| `2026-12-05` | VM | On-demand rollback via *Rollback Production* (`blue → green`) | previous version (`sha-97525fa`) served in 9s | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47549663736` |
| `2026-12-05` | ECS | Rolling deploy (`4120b51`, rev 5) under load probe | `fail=0`, service reached steady state | `https://github.com/AlinaPavlenk18/github-actions/actions/runs/47554161068` |

## Safety notes

- `deploy` can only write `/etc/nginx/gha-ci-lab/active.conf` and run `nginx -t -q` / `systemctl reload nginx` via sudo (`/etc/sudoers.d/deploy-nginx`).
- Deploy and rollback share the concurrency group `prod-vm`, so they never run at the same time.
- After a blocked deploy the idle colour is stopped; the next rollback must be by tag (B).