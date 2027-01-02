# devops-platform-30

A 30-day build of a production-shaped platform on AWS: a small service, its
infrastructure written in Terraform, delivery to Kubernetes through a real
pipeline, and Prometheus and Grafana on top of it.

**Status: day 9 of 30 (24 December 2026).** The service, its tests and the CI
workflow are in place, the pipeline lints the Dockerfile, scans the image and
publishes it to GHCR, the Terraform for remote state and for the network is
written and tested, the Kubernetes manifests are a kustomize base with dev and
staging overlays, and the same service is packaged as a Helm chart with values
per environment. Nothing has been applied to a cloud account yet: the Terraform
here is a reference implementation you run yourself. Day 5, the registry and the
OIDC role, is waiting on one decision, and the plan table says so.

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
make image            # docker build -t devops-platform-30:0.1.0 .
make image-run        # docker run --rm -p 8080:8080 devops-platform-30:0.1.0
```

Configuration is environment variables only: `PORT`, `HOST`, `SERVICE_NAME`,
`SERVICE_VERSION`, `LOG_LEVEL`, `MAX_BODY_BYTES`, `SHUTDOWN_TIMEOUT_MS`.

## Run it in a cluster

```bash
make kind-smoke
```

That builds `devops-platform-30:<package.json version>`, creates a kind cluster,
loads the image into it, applies `k8s/dev`, waits for the rollout, port-forwards
the service and checks `/healthz`, `/readyz`, then creates a task through the
service and reads it back. It deletes the cluster on exit, including on failure.

The tag is the part that bites. The manifests pin `devops-platform-30:0.1.0`,
so the script reads the version from `package.json`, builds exactly that tag and
fails with a clear message if the rendered manifests ask for something else.
`imagePullPolicy: IfNotPresent` is what lets a locally loaded image satisfy the
pod; with `Always` the kubelet would try a registry that does not have this tag.

The CI job `kind` runs the same script on every push, so the manifests are
exercised against a real API server rather than only validated against schemas.

## Deploy pipeline

```bash
make deploy-check IMAGE_REF=ghcr.io/marioawney/devops-platform-30:sha-<commit>
```

The pipeline is two workflows. `ci` builds, scans and, on `main`, pushes
`ghcr.io/marioawney/devops-platform-30:sha-<commit>`. `deploy` is triggered by
`ci` finishing and only runs when `ci` concluded successfully, so a commit that
failed a check never reaches a cluster. It checks out that same sha, logs in to
GHCR with the workflow token, and runs `deploy.sh`.

`deploy.sh` does the part that is easy to fake: it waits for the pushed artifact
to exist, creates a cluster, applies `k8s/dev`, points the deployment at the sha
tag with a pull secret, then waits on `kubectl rollout status`. After the gate it
compares the deployment's image to the one it asked for and fails if they differ,
so "deployed" means the new pods are serving and they are the right pods. Then
it port-forwards the service and checks `/healthz`, `/readyz` and a task round
trip, and prints the image ID the pods actually pulled.

Two deliberate limits. The cluster is kind, not k3s on a cloud instance: there is
no cloud account to deploy into yet, so the pipeline proves the mechanism rather
than a hosting decision. And the registry is GHCR, which is free for a public
repository, rather than ECR or ACR, which would need the cloud choice Mario has
not made.

## Safe rollouts

```bash
make rollout-drill
```

The deployment rolls one pod at a time and never drops below the desired count
(`maxUnavailable: 0`, `maxSurge: 1`), waits `minReadySeconds: 5` before a pod
counts as ready, and gives up on a stuck rollout after `progressDeadlineSeconds:
120` instead of waiting forever. The readiness probe is the gate: a pod that
cannot serve is not added to the Service.

A PodDisruptionBudget of `minAvailable: 1` covers voluntary disruption. In dev,
with a single replica, that means `disruptionsAllowed` is zero: a node drain
waits for the pod rather than taking the only one.

`rollout-drill.sh` rehearses the failure rather than describing it. It brings up
a cluster, applies `k8s/dev`, then deploys an image tag that cannot be pulled. It
asserts three things: the rollout gate refuses to report success, the pods that
were already serving stay ready, and a request loop running throughout the failed
rollout sees zero failures. Then it rolls back with `kubectl rollout undo`,
confirms the deployment runs the original image again, and prints the revision
history. The drill fails the build if any of that is untrue, so the claim is
tested on every push rather than asserted in prose.

## Secrets

```bash
# once, with kubectl pointed at the cluster
bash seal-secret.sh devops-platform task-service-secrets API_TOKEN=... > task-service-secrets.sealed.yaml
kubectl apply -f task-service-secrets.sealed.yaml
make sealed-secrets-drill     # the rehearsal, in a throwaway cluster
```

The service has one thing worth hiding: `API_TOKEN`. When it is set, `POST
/api/v1/tasks` requires `Authorization: Bearer <token>` and answers 401 without
it. Reads stay open. With no token set the endpoint behaves as it did before, so
local development and the existing tests are unchanged.

The token never appears in a manifest. `seal-secret.sh` builds the Secret with
`kubectl create secret --dry-run` and pipes it straight into `kubeseal`, which
encrypts it against the public key of the cluster's sealed-secrets controller.
What you get back is safe to commit: only that cluster's private key can decrypt
it, and the private key never leaves the cluster.

`sealed-secrets-drill.sh` proves the whole path on every push. It installs the
controller, applies `k8s/dev` with no secret present and checks writes are open,
seals a freshly generated token, applies the sealed file, restarts the
deployment, then asserts the API answers 401 without the token and 201 with it,
that reads still work, that the plain token is absent from the sealed file, and
that it appears in no file in the repository. Any of those false fails the build.

The deployment reads the secret as `optional: true`, so a cluster that has not
had it sealed yet still runs, with writes open. That is a deliberate trade for a
dev environment, and it is the reason the drill checks both states rather than
only the sealed one.

## Metrics

```bash
curl -s localhost:8080/metrics | head          # the endpoint, in Prometheus text format
make monitoring-drill                          # service, Prometheus, and a query
kubectl kustomize monitoring | kubectl apply -f -
```

The service exports three things that answer the RED questions: `http_requests_total`
(rate, split by method, route and status), `http_request_duration_seconds` (a
histogram, so duration has quantiles), and the default process metrics from
prom-client, which say whether the process itself is healthy. The route label is
normalised before it is recorded, so `/api/v1/tasks/<id>` is one series rather
than one per task, and anything unrecognised collapses into `unmatched`. A label
that grows with traffic is how a metrics endpoint takes Prometheus down with it.

`monitoring/` holds the scrape configuration and a single-replica Prometheus with
no cluster permissions: one static target, the dev service, resolved through the
cluster DNS name. Service discovery replaces that when there is more than one
service to scrape.

`monitoring-drill.sh` runs in CI. It brings up the cluster, applies the app,
generates traffic, applies the monitoring overlay, waits for the target to report
`up{job="task-service"} == 1`, then queries Prometheus for the POST the drill made
and for the latency buckets, and fails if either is missing. It proves the metric
travelled from the process to the query result, not just that a config file
exists.

## Dashboards

```bash
kubectl kustomize monitoring | kubectl apply -f -
kubectl -n devops-platform port-forward svc/dev-prometheus 9090:9090   # Grafana is on svc/dev-grafana 3000
```

Grafana runs from the same overlay as Prometheus, with everything provisioned
from files: the Prometheus datasource, the dashboard provider, and the dashboard
itself. The JSON lives at `monitoring/grafana/dashboards/task-service.json` and
kustomize turns it into a ConfigMap, so the file in git is the only copy that
matters. `allowUiUpdates: false` and `disableDeletion: true` mean a change made
in the UI is lost on the next restart, which is the point: a dashboard nobody can
reproduce is a dashboard nobody can review.

The dashboard is the RED view of the service: request rate by route, error ratio,
p95 latency by route, responses by status, and whether the scrape target is up.
Every panel reads its datasource from a dashboard variable rather than pinning
one, so the same JSON works against any Prometheus.

The dashboard is also tested. `test/dashboard.test.js` parses the JSON and fails
if a panel queries a metric the service does not export, or if a panel pins a
datasource instead of using the variable. A typo in a metric name is otherwise a
blank panel that nobody notices until an incident. `monitoring-drill.sh` goes
further and reads the dashboard back out of a running Grafana, asserting the uid,
the panel count and that Grafana marks it provisioned.

Grafana allows anonymous read access in this overlay so the drill can read the
dashboard without a login, and the admin password comes from a `grafana-admin`
secret when one exists rather than from a default.

## Alerts

```bash
kubectl kustomize monitoring | kubectl apply -f -
make alerting-check     # fires a real alert and follows it end to end
```

Three rules, each asking a question the service's own metrics can answer:
`TaskServiceDown` when the scrape target disappears for a minute,
`TaskServiceHighErrorRate` when more than five percent of responses are 5xx over
five minutes, and `TaskServiceSlowRequests` when the p95 latency passes half a
second for five minutes. The `for` durations are the point: a rule that fires on a
single slow scrape teaches people to ignore alerts.

Alertmanager routes everything to one webhook receiver, which is
`alert-sink.js` at the root of this repository: a few lines of Node that store what
Alertmanager sends and serve it back on `GET /alerts`. It runs from the same
image as the service with a different entry point, so there is no second build and
no external service, and the whole path can be checked in CI without anyone's
inbox. A real environment swaps that receiver for PagerDuty or Slack and leaves
the routes alone.

`alerting-check.sh` does not check that a rule exists. It scales the deployment to
zero so the target really does disappear, waits for Prometheus to report
`TaskServiceDown` as firing, then waits for Alertmanager to receive it, then waits
for the receiver to record it, and prints what arrived. If any of those three
steps fails, the build fails, because an alert that never leaves Prometheus is
indistinguishable from no alert at all.

## SLOs

The objective is 99.5% of requests answered without a 5xx over 30 days, which
leaves an error budget of 0.5%. `monitoring/slo-rules.yml` records the availability
ratio over 5 minutes, 1 hour and 6 hours, then derives the burn rate for each
window: how many times faster than the budget allows errors are arriving. One is
exactly on budget, 14.4 spends it in about two days.

Two burn rate alerts, each on two windows. `TaskServiceErrorBudgetFastBurn` needs
both the 5 minute and the 1 hour rate above 14.4, and `TaskServiceErrorBudgetSlowBurn`
needs the 1 hour and 6 hour rates above 6. A single short window fires on a blip;
a single long one tells you hours after the budget is gone. Requiring both is what
keeps the alert worth reading.

`slo-check.sh` runs in CI. It generates traffic, waits for the recording rules to
evaluate, and asserts that the availability ratio and burn rate series exist with
the values the traffic implies, and that both alerts are loaded. A recording rule
with a broken expression produces no series at all, which is exactly the failure a
dashboard would hide.

## Logs

```bash
kubectl kustomize monitoring | kubectl apply -f -   # Loki, Grafana, Prometheus
kubectl kustomize logging    | kubectl apply -f -   # promtail, in its own namespace
```

promtail gets a namespace of its own, `devops-logging`, enforcing the `privileged`
pod security profile. It reads the node's pod logs through a hostPath, and both
the `baseline` and `restricted` profiles forbid hostPath volumes, so there is no
stricter level that admits it. The application namespace keeps `restricted`; the
exemption is limited to the one namespace whose whole job is reading node logs.

Loki runs as a single binary on filesystem storage with 24 hour retention, and
promtail runs as a DaemonSet reading the pod logs from the node it is on. The
labels are the query surface: `app`, `namespace`, `pod` and `container`, taken from
Kubernetes metadata rather than parsed out of the line. Grafana gets a Loki
datasource provisioned the same way the Prometheus one is, plus a logs dashboard
with the raw lines for `{app="task-service"}` and a count of lines per minute.

`logs-check.sh` is the part that matters. It brings up the stack, generates
traffic, then queries Loki's API for lines with `app="task-service"` and fails if
none arrive. It also asserts the line looks like the service's JSON log rather
than some other container's output, and prints the stream labels it matched. "Loki
started" and "the pipeline runs but nothing arrives" look identical from a pod
listing, which is why the check queries for content.

## Infrastructure state

Terraform's state is the record of what exists, and losing it means losing the
ability to change anything safely. The bootstrap module in `terraform/bootstrap`
creates the bucket that holds it:

| Setting | Why |
| --- | --- |
| Versioning on | An old state version is the only way back from a bad apply |
| Public access blocked, ownership enforced | State holds resource ids, addresses and sometimes secrets |
| AES256 default encryption | Cheap, and it removes a whole class of mistakes |
| Old versions expire after 90 days | Versioning without expiry grows forever |

Locking is S3 native: the backend sets `use_lockfile = true`, so a second
`apply` on the same state waits instead of racing it. HashiCorp deprecated
DynamoDB-based locking and will remove it in a future minor version, so this
module deliberately creates no lock table.

What I did not do: apply it. Nothing in this repository has touched an AWS
account. The module is a reference implementation with the steps written down,
and the first apply is yours to run:

```bash
cd terraform/bootstrap
cp terraform.tfvars.example terraform.tfvars   # set bucket_name and region
terraform init
terraform plan
terraform apply
terraform output -raw backend_block           # paste into terraform/backend.tf
```

The bootstrap module keeps local state on purpose: the bucket cannot hold its
own state before it exists. That one local file is gitignored.

Both properties above are checked without credentials. `terraform test` runs the
module against a mocked AWS provider and asserts the plan, so CI catches a
public access block being switched off or a lock table creeping back in.

## Network

`terraform/modules/network` is a VPC module with two public and two private
subnets across two availability zones, one internet gateway, one route table per
tier, a gateway endpoint for S3, and a security group for the application that
opens only 80 and 443.

Two decisions are worth stating out loud, because they are the ones a reviewer
checks:

- **NAT is off by default.** A NAT gateway bills by the hour and by the
  gigabyte, and this project has no production traffic. With it off, the private
  subnets have no default route at all, which is honest: they are private. Flip
  `enable_nat_gateway = true` when a private instance actually needs to reach
  the internet, and the module creates one gateway, one address, and the route.
- **The default security group allows nothing.** It is the group everyone
  forgets, and its default is to allow all traffic between members. Here it is
  emptied, so a resource that lands in it by accident is not quietly open.

The S3 gateway endpoint costs nothing and keeps image layers and state reads off
the NAT gateway, which is the only part of this design that bills by traffic.

## Kubernetes

`k8s/` holds the Deployment, Service, ConfigMap and Namespace for the service,
written to be plain Kubernetes: nothing in them names a cloud provider, a
registry or a load balancer, because that choice is still open.

| Decision | Why |
| --- | --- |
| Liveness probes `/healthz`, readiness probes `/readyz` | Liveness asks a question the process can answer alone, so a dependency outage never restarts a healthy pod. Readiness is where the dependency check will go |
| `maxUnavailable: 0`, `maxSurge: 1` | One pod at a time, never below the desired count, with readiness deciding when the new one takes traffic |
| Requests and limits on cpu and memory | Without requests the scheduler guesses, and without limits one bad request takes the node |
| Non-root, read-only root filesystem, all capabilities dropped, `RuntimeDefault` seccomp | The namespace enforces the restricted pod security profile, so a pod that stops meeting it is rejected rather than quietly allowed |
| `ClusterIP` service | How traffic reaches the cluster is a cloud decision and it is still open |
| `automountServiceAccountToken: false` | The pod does not talk to the API server, so it has no reason to carry a token |

Two checks keep the manifests honest. `kubeconform -strict` validates them
against the Kubernetes schemas in CI, and a node test reads the probe paths out
of `deployment.yaml`, starts the real service and asserts every one of those
paths answers 200, so renaming an endpoint cannot leave a Deployment probing a
path that no longer exists.

The manifests are a kustomize base with one overlay per environment:

| Overlay | Replicas | Log level | Object prefix | Image |
| --- | --- | --- | --- | --- |
| `k8s/dev` | 1 | debug | `dev-` | pinned tag `0.1.0` |
| `k8s/staging` | 2 | info | `staging-` | pinned tag `0.1.0` |

`k8s/staging` is the same shape with two replicas, the `staging-` prefix and
info logging. Both overlays render and validate in CI.

The base deliberately leaves the image tag at the local build tag. The overlay
pins the tag, so the environment, not the base, decides which image runs, and
the name prefix means a dev object can never collide with a staging one in the
same cluster. Both overlays render to valid manifests in CI, which is also where
a broken patch would show up before anyone applies it.

## Helm chart

`charts/task-service` packages the same service for anyone who wants to install
it: `helm install` on any cluster, no knowledge of this repository's layout.

| File | What it holds |
| --- | --- |
| `values.yaml` | The smallest thing that runs: one replica, image tag `0.1.0`, info logging, requests and limits |
| `values-dev.yaml` | One replica and debug logging |
| `values-staging.yaml` | Two replicas, info logging, more room |
| `templates/` | Deployment, Service, ConfigMap and NOTES, all driven by the values |

Two things the chart does on purpose. It refuses to run an unpinned image: the
tag is a value with no `latest` default, because an install should name the
image it runs. And it carries the same restricted security context as the
kustomize base, so installing the chart into a namespace that enforces the
restricted profile works rather than getting rejected.

Kustomize overlays and the chart exist side by side, and that is a deliberate
split rather than an accident:

| Use | Tool | Why |
| --- | --- | --- |
| This repository's own dev and staging environments | kustomize overlays | The environment differences stay next to the manifests and review as a small diff |
| Handing the service to another cluster or another team | Helm chart | One versioned artifact with values, installable without this repository |

CI lints the chart and renders it three times, once per values file, then
validates every rendered object with kubeconform. A template that breaks, or a
render that comes out empty, fails the build.

## Architecture today

Solid lines exist in this repository now. Dashed lines are scheduled work.

```mermaid
flowchart LR
    client["Client"] --> svc["task-service<br/>/healthz /readyz /api/v1/tasks"]
    push["Push to main"] --> ci["GitHub Actions<br/>syntax check, tests, image build"]
    ci --> image["Container image"]
    image -. "registry, pending the cloud choice" .-> registry["Container registry"]
    registry -. "cluster, local kind first" .-> k3s["Kubernetes cluster"]
    k3s -. "day 14: scrape and chart" .-> obs["Prometheus + Grafana"]
```

## Repository layout

```
src/            the service: config, logging, task store, routes, entrypoint
test/           node:test suites, one server per test
terraform/      bootstrap for remote state, modules/network for the VPC, backend example
k8s/base/       plain Kubernetes manifests, the kustomize base
k8s/dev/        the development overlay
charts/         the Helm chart for the service, with values per environment
.github/        the CI workflows
Dockerfile      distroless Node 22 on Debian 13, numeric non-root user
Makefile        run, test, check, image, tf-check
PROGRESS.md     one entry per day: what it added and why
```

## The 30-day plan

One task a day, one commit a day, in this order. A day is done only when the
repository still works and the change is verifiable.

| Day | Focus | Deliverable | Status |
| --- | --- | --- | --- |
| 1 | Service skeleton | HTTP service with health and readiness endpoints, task API, 12 tests, Dockerfile, CI that tests and builds | done |
| 2 | Image supply chain | Trivy image scan and a Dockerfile linter in CI, image published to GHCR with immutable tags | done |
| 3 | Terraform state | Bootstrap module for the S3 state bucket with S3 native locking, backend example, tests against a mocked provider | done |
| 4 | Network as code | VPC module: two public and two private subnets, route tables, an emptied default security group, S3 gateway endpoint, NAT opt in, tested against a mocked provider | done |
| 5 | Registry and identity | Registry module and a GitHub Actions OIDC role, so no long lived cloud keys exist | pending on cloud choice |
| 6 | Compute as code | One EC2 instance running k3s, provisioned by Terraform with cloud-init, reachable through SSM, no SSH port open | planned |
| 7 | Kubernetes manifests | Deployment, Service, ConfigMap, probes wired to the real endpoints, requests and limits, restricted security context, checked with kubeconform and a probe test | done |
| 8 | Kustomize overlays | base plus dev and staging overlays with pinned image tags, replica counts, name prefixes and per environment config, rendered and validated in CI | done |
| 9 | Helm chart | Chart for the service with values per environment, linted and rendered three ways in CI, each render validated with kubeconform | done |
| 10 | Local cluster | kind cluster script that builds the pinned image tag, loads it, applies the dev overlay, waits for the rollout and exercises the service through a port-forward, run in CI on every push | done |
| 11 | Deploy pipeline | Deploy workflow that runs only after ci passes, pulls the pushed sha image from GHCR into a cluster, gates on `kubectl rollout status` and checks the running image is the one it asked for | done |
| 12 | Safe rollouts | minReadySeconds and a progress deadline on the deployment, a PodDisruptionBudget, and a rehearsed bad rollout with a rollback that fails CI if it costs a request | done |
| 13 | Secrets | Sealed secrets for the service configuration: a write token the API enforces, sealed against the cluster key, with a drill that fails if the plain value reaches the repository | done |
| 14 | Metrics | RED metrics from prom-client on a `/metrics` endpoint, a Prometheus instance in the cluster scraping it, and a drill that queries Prometheus for the traffic it generated | done |
| 15 | Dashboards | Grafana provisioned from files in the repository: datasource, dashboard provider and a RED dashboard generated from JSON, with a CI drill that reads it back out of Grafana | done |
| 16 | Alerts | Three alerting rules in Prometheus, Alertmanager routing to a webhook receiver in this repository, and a CI drill that fires a real alert and follows it to the receiver | done |
| 17 | SLOs | An availability SLI as recording rules, an error budget, and multi window burn rate alerts with a CI drill that checks the rules actually evaluate | done |
| 18 | Logs | The JSON logs shipped from every pod to Loki by promtail, a Loki datasource and logs dashboard in Grafana, and a CI drill that queries the lines back out | done |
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
`t3.micro`, which is on AWS's free-tier-eligible instance list. The free tier
lasts 6 months from the day the account was created or until the credits run
out, whichever comes first, and it comes with a 100 USD sign-up credit plus up
to 100 USD more. It is not a permanent free tier, so every runbook here starts
with the teardown command.

The state bucket is the only always-on resource the Terraform creates. A state
file is kilobytes, S3 standard storage is 0.023 USD per GB-month, and old
versions expire after 90 days, so the bill for it is effectively zero. Anything
that bills by the hour (NAT gateway, EKS control plane, load balancer) is either
disabled by default or documented with its price before it is created.

## What is not here yet

No infrastructure has been applied to a cloud account. There is no VPC in an
account, no registry and no cluster: the registry and compute days are on hold
until Mario decides between AWS and Azure, and anything provider specific gets
written only after that. The manifests now run against a kind cluster in
CI on every push; nothing runs in a cloud account yet. The deployment pipeline and monitoring arrive on days 11 to 20. Nothing
in this README claims otherwise, and the plan table is updated the day a piece
lands, not before.

## Author

Mario Awney, [marioawney@gmail.com](mailto:marioawney@gmail.com).
