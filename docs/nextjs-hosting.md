# Next.js hosting: choosing the target

The same Next.js 15 app (`nextjs-app/`) runs on three targets. This page explains which target fits which kind of Next.js project and why each was chosen here.

## The app and what it needs

| Route | Rendering | Needs a server at request time? |
| :--- | :--- | :--- |
| `/` | Static (SSG, built once) | No |
| `/isr` | ISR, `revalidate = 60` | Yes (background regeneration) |
| `/ssr` | SSR, `dynamic = 'force-dynamic'`, reads runtime env and request headers | Yes |
| `/api/health` | Route handler | Yes |
| `middleware.js` | Runs before `/ssr` and `/api/*`, sets `x-rendered-by` | Yes |

Because of `/ssr`, `/api/*` and middleware, this app cannot use static export: `NEXT_OUTPUT=export npm run build` fails (screenshot in evidence).

## Three ways to host Next.js

| Aspect | Static export (`output: 'export'`) | Managed SSR / hybrid (Amplify Hosting, Vercel, Azure SWA hybrid) | Container (`output: 'standalone'`) |
| :--- | :--- | :--- | :--- |
| **What is deployed** | HTML/CSS/JS files (`out/`) | Build output; the platform provisions compute for SSR, API routes, ISR, middleware | A Docker image with a minimal Node.js server |
| **Supports SSR, route handlers, middleware, ISR** | No | Yes (within platform limits) | Yes (full Node.js runtime) |
| **Where it runs** | S3 + CloudFront (M11), Azure Storage (M10), any CDN | Platform-managed (serverless) | Azure App Service, ECS/Fargate, a VM with Docker + NGINX, DO App Platform / Droplet, Kubernetes |
| **Ops effort** | Minimal | Minimal: connect the repo, builds on push | You own image, patching, scaling, TLS (or the platform does part of it) |
| **Cost shape** | Cheapest (storage + CDN) | Pay per build minute and request | Pay for always-on compute |
| **Lock-in** | None | Medium (platform build/runtime adapters, version support windows) | Low: the same image runs anywhere |
| **Watch out for** | Every route must be known at build time | Supported Next.js versions (Amplify: up to 15 at the time of writing), response size and edge-runtime limits | Memory on small VMs, image updates (CVEs), health checks and zero-downtime deploys are yours |

## Decision guide

1. **Is everything known at build time (no per-request data, no API routes, no middleware)?** → Static export to S3 + CloudFront or Azure Storage.
2. **Do you need SSR / API routes / ISR and want no servers to run?** → Managed SSR: AWS Amplify Hosting (check the supported Next.js version), Azure Static Web Apps hybrid (check region availability for your subscription), Vercel.
3. **Do you need full Node.js control, a specific Next.js version, long-running work, private networking to a DB, or one image for several clouds?** → Container (`standalone`) on App Service, ECS, DO App Platform or a VM.

## Targets in this lab

| Target | Type | Deploy | URL | Why chosen |
| :--- | :--- | :--- | :--- | :--- |
| **AWS Amplify Hosting** | Managed SSR | Automatic on every push to `main` (GitHub webhook); build spec `amplify.yml`, monorepo root `nextjs-app` | https://main.d2odj3vr5xjypp.amplifyapp.com | Required SSR target; zero servers, SSR + ISR + middleware supported for Next.js 12–15 |
| **Azure App Service (Linux, B1, `austriaeast`)** | Container | GitHub Actions: build → Trivy → GHCR → `azure/webapps-deploy` with OIDC (environment `azure-nextjs`) | https://gha-nextjs-ap18.azurewebsites.net | Azure Static Web Apps can only be created in 5 backend regions, none of which is allowed by the Azure for Students region policy (`RequestDisallowedByAzure`). App Service runs the standalone container in an allowed region |
| **EC2 VM + Docker + NGINX (prod host)** | Container | GitHub Actions → self-hosted runner → `docker compose up` | https://next.lab.alina-test.pp.ua | The "VM/container path" from the lab; architecturally the same as a DigitalOcean Droplet with Docker + NGINX. Reuses the existing TLS/NGINX/runner setup |
| **DigitalOcean** | – | n/a | – | No DigitalOcean account in this course. The DO equivalents are App Platform (managed container/buildpack, closest to Amplify + App Service) or a Droplet (identical to the VM path above) |

## Architecture

```text
GitHub (main)
 ├─ webhook ──────────────▶ AWS Amplify Hosting: build (amplify.yml) → managed SSR compute + CDN
 └─ Actions nextjs.yml
      build → Trivy → smoke (SSR + API) → GHCR ghcr.io/alinapavlenk18/gha-ci-lab-nextjs:sha-…
      ├─ deploy-vm    (self-hosted runner) → docker compose → 127.0.0.1:3100 ← NGINX + Let's Encrypt ← next.lab.alina-test.pp.ua
      └─ deploy-azure (OIDC)               → App Service (Linux container, WEBSITES_PORT=3000) ← *.azurewebsites.net
```

Runtime configuration differs per platform and is worth knowing:

| Platform | How `DEPLOY_TARGET` reaches the SSR runtime |
| :--- | :--- |
| **Amplify** | Console env var is build-time only → written to `.env.production` in `amplify.yml` |
| **Azure App Service** | App setting → container environment |
| **VM** | `environment:` in `nextjs-app/deploy/docker-compose.yml` |

## Evidence

| Item | Link / screenshot |
| :--- | :--- |
| **SSR works (time changes per request, runtime env shown)** | https://main.d2odj3vr5xjypp.amplifyapp.com/ssr · https://gha-nextjs-ap18.azurewebsites.net/ssr · https://next.lab.alina-test.pp.ua/ssr |
| **Route handler** | `.../api/health` on all three targets (`aws-amplify-hosting`, `azure-app-service`, `aws-ec2-container`) |
| **Middleware header** | `curl -sI <url>/ssr` → `x-rendered-by: nextjs-middleware` |
| **Automated from GitHub** | Amplify Deployments (auto build on push) · https://github.com/AlinaPavlenk18/github-actions/actions |
| **Static export fails for this app** | Screenshot of `NEXT_OUTPUT=export npm run build` failing on `force-dynamic` in `/api/health` |

## Cleanup

- **Azure:** `az group delete -n rg-gha-nextjs --yes`, then disable the `deploy-azure` job.
- **Amplify:** App settings → Delete app (or keep; idle cost is minimal).
- **VM:** `docker compose -f nextjs-app/deploy/docker-compose.yml down`, remove the NGINX site and the Route 53 record `next.lab.alina-test.pp.ua` (managed by hand, tagged in docs as `manual`).