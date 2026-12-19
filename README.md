# devops-platform-30

A 30-day build of a production-shaped platform on AWS: a small service, its
infrastructure written in Terraform, delivery to Kubernetes through a real
pipeline, and Prometheus and Grafana on top of it.

**Status: day 2 of 30 (19 December 2026).** The service, its tests and the CI
workflow are in place, and the pipeline now lints the Dockerfile, scans the
image and publishes it to GHCR. Everything else in the plan below is still to
come.

## Why this repo

My day job is building and testing a web platform, and I am an AWS Certified
Solutions Architect Associate, so the cloud side is familiar ground. The gaps I
want to close are the ones an interviewer asks about next: infrastructure as
code, a pipeline that actually deploys, Kubernetes operations, and knowing what
the system is doing at 3am. So this is one project, built a piece a day for 30
days, where every piece has to leave the repository working.

## What runs today

| Endpoint | Purpose |
| --- | --- |
| `GET /healthz` | Liveness. No dependencies, always cheap. |
| `GET /readyz` | Readiness. Today there is nothing external to check. |
| `GET /api/v1/info` | Service name, version, Node version, uptime. |
| `GET /api/v1/tasks` | List tasks. |
| `POST /api/v1/tasks` | Create a task from `{"title": "..."}`. |
| `GET /api/v1/tasks/{id}` | Read one task. |

The service is plain Node 22 with no runtime dependencies. Every response
carries a request id, every request writes one JSON log line, and the process
shuts down cleanly on `SIGTERM` because a container orchestrator will send one.

## Image and supply chain

The runtime image is `gcr.io/distroless/nodejs22-debian13:nonroot`: Node 22 on
Debian 13 with no shell, no package manager and no npm tree, running as uid
65532. I chose it by scanning the candidates before writing the gate, because
the base image decides most of the findings. Fixable HIGH and CRITICAL counts
were 1 and 37 for `node:22-alpine`, 1 and 7 for distroless on Debian 12, and
zero and zero for distroless on Debian 13.

The pipeline enforces that on every push and pull request:

| Gate | Tool | Fails the build when |
| --- | --- | --- |
| Dockerfile rules | hadolint | anything at warning level or above |
| Image vulnerabilities | Trivy | a fixable HIGH or CRITICAL is found |

On a push to `main` the image is published to
`ghcr.io/marioawney/devops-platform-30` with a single tag, `sha-<commit>`. There
is no `latest` and no floating tag, so a deployment always names the exact
commit it runs, and the publish job prints the image digest for anything that
wants to pin by digest instead.

## Quick start

```bash
node --version        # 22 or newer
npm test              # 12 tests
npm start             # listens on 0.0.0.0:8080
curl -s localhost:8080/healthz
curl -s -X POST localhost:8080/api/v1/tasks \
  -H 'content-type: application/json' -d '{"title":"first task"}'
```

With Docker:

```bash
make image            # docker build -t devops-platform-30:local .
make image-run        # docker run --rm -p 8080:8080 devops-platform-30:local
```

Configuration is environment variables only: `PORT`, `HOST`, `SERVICE_NAME`,
`SERVICE_VERSION`, `LOG_LEVEL`, `MAX_BODY_BYTES`, `SHUTDOWN_TIMEOUT_MS`.

## Architecture today

Solid lines exist in this repository now. Dashed lines are scheduled work.

```mermaid
flowchart LR
    client["Client"] --> svc["task-service<br/>/healthz /readyz /api/v1/tasks"]
    push["Push to main"] --> ci["GitHub Actions<br/>syntax check, tests, image build"]
    ci --> image["Container image"]
    image -. "day 5: push to ECR" .-> ecr["Amazon ECR"]
    ecr -. "day 6: deploy" .-> k3s["k3s on EC2"]
    k3s -. "day 14: scrape and chart" .-> obs["Prometheus + Grafana"]
```

## Repository layout

```
src/            the service: config, logging, task store, routes, entrypoint
test/           node:test suites, one server per test
.github/        the CI workflow
Dockerfile      node:22-alpine, non-root, no build step needed yet
Makefile        run, test, check, image
PROGRESS.md     one entry per day: what it added and why
```

## The 30-day plan

One task a day, one commit a day, in this order. A day is done only when the
repository still works and the change is verifiable.

| Day | Focus | Deliverable | Status |
| --- | --- | --- | --- |
| 1 | Service skeleton | HTTP service with health and readiness endpoints, task API, 12 tests, Dockerfile, CI that tests and builds | done |
| 2 | Image supply chain | Trivy image scan and a Dockerfile linter in CI, image published to GHCR with immutable tags | done |
| 3 | Terraform state | Bootstrap module for the S3 state bucket and DynamoDB lock, remote backend wired for every environment | planned |
| 4 | Network as code | VPC module: subnets, route tables, security groups, outputs, validated in CI. NAT optional and off, because it costs money | planned |
| 5 | Registry and identity | ECR module and a GitHub Actions OIDC role, so no long lived AWS keys exist | planned |
| 6 | Compute as code | One EC2 instance running k3s, provisioned by Terraform with cloud-init, reachable through SSM, no SSH port open | planned |
| 7 | Kubernetes manifests | Deployment, Service, ConfigMap, probes, resource requests and limits, checked with kubeconform | planned |
| 8 | Kustomize overlays | dev and staging overlays with pinned image tags and replica counts | planned |
| 9 | Helm chart | Chart for the service with per-environment values, `helm lint` and `helm template` in CI | planned |
| 10 | Local cluster | kind cluster script and a smoke test against it in CI | planned |
| 11 | Deploy pipeline | Build, scan, push, roll out to k3s from Actions, gated on `kubectl rollout status` | planned |
| 12 | Safe rollouts | Rolling update settings, PodDisruptionBudget, readiness gates, a rehearsed rollback | planned |
| 13 | Secrets | Sealed secrets for the service configuration, nothing plain in git | planned |
| 14 | Metrics | RED metrics with prom-client and a Prometheus scrape configuration | planned |
| 15 | Dashboards | Grafana dashboard JSON kept in the repository and provisioned automatically | planned |
| 16 | Alerts | PrometheusRule alerts routed through Alertmanager to a webhook | planned |
| 17 | SLOs | SLI recording rules, an error budget and multi window burn rate alerts | planned |
| 18 | Logs | The JSON logs shipped to Loki with a queryable dashboard | planned |
| 19 | Traces | OpenTelemetry instrumentation exported to a collector | planned |
| 20 | Synthetic checks | blackbox exporter probes and an uptime dashboard | planned |
| 21 | Load testing | k6 scenarios in the repository, results recorded, HPA tuned from them | planned |
| 22 | Data protection | Postgres CronJob backups to S3 plus a restore script | planned |
| 23 | Restore drill | A restore run against a scratch cluster, timings written into the runbook | planned |
| 24 | Hardening | NetworkPolicies, least privilege RBAC, restricted pod security, config scanning in CI | planned |
| 25 | Cost control | Infracost estimate on pull requests, a budget alarm, one command teardown | planned |
| 26 | GitOps | Argo CD syncing the app from this repository, drift introduced and corrected | planned |
| 27 | Releases | Tag driven release workflow, changelog from commits, promotion between environments by pull request | planned |
| 28 | Runbooks | Incident runbooks, a postmortem template, one simulated incident written up | planned |
| 29 | Resilience test | Pod kill, node drain and dependency failure drills, findings and fixes recorded | planned |
| 30 | Wrap up | Architecture diagram, a table of verified evidence, demo script, what I would do next | planned |

## Cost

The target is zero. Kubernetes runs in kind locally or on a single EC2
`t3.micro`, which is inside the free tier for the first 12 months. Anything that
bills by the hour (NAT gateway, EKS control plane, load balancer) is either
disabled by default or documented with its price before it is created, and the
teardown command comes before the apply command in every runbook.

## What is not here yet

Terraform, Kubernetes, the deployment pipeline and monitoring arrive on days 3
to 20. Nothing in this README claims otherwise, and the plan table is updated
the day a piece lands, not before.

## Author

Mario Awney, [marioawney@gmail.com](mailto:marioawney@gmail.com).
