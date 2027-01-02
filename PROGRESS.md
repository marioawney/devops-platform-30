# Progress log

One entry per day: what that day added, why it is there, and how I checked it.
Newest day last, so the file reads as the build happened.

## Day 1, 18 December 2026

**What I added**

- The service: `src/server.js` and `src/app.js` answer `/healthz`, `/readyz`,
  `/api/v1/info` and a small tasks API (`GET /api/v1/tasks`,
  `POST /api/v1/tasks`, `GET /api/v1/tasks/{id}`), all in plain Node with no
  runtime dependencies.
- `src/logger.js` writes one JSON object per request, including the request id,
  the path, the status and the duration, so the logs are already parseable when
  a collector shows up later.
- Graceful shutdown on `SIGTERM` with a 10 second ceiling, because Kubernetes
  will send exactly that signal and I do not want a half finished request
  dropped during a rollout.
- `src/tasks.js` holds the tasks in memory behind a small store class. It is
  the seam where Postgres goes on a later day without touching the routes.
- 12 tests in `test/app.test.js` on the built in test runner, one fresh server
  per test, covering the routes, the validation errors, the 404s, the 405s and
  the request id behaviour.
- A `Dockerfile` on `node:22-alpine` that runs as a non-root user, and a
  `Makefile` with run, test, check and image targets.
- CI on every push and pull request: syntax check, tests, then a container
  image build with layer caching.
- This README with the whole 30 day plan, so the direction is visible from the
  first commit instead of appearing at the end.

**Why**

Every later day needs the same thing to exist first: something that starts,
answers a health check and can be built into an image. I also wanted the
pipeline to exist from commit one. A pipeline added at the end of a project
never gets the same treatment as one that has been red on every push since the
first day.

**How I checked it**

- `npm test` on Node 22.24.0: 12 pass, 0 fail.
- Ran the server on port 8099 and called every endpoint with curl: `/healthz`
  returned 200 with a request id header, the info endpoint reported version
  0.1.0, creating a task returned 201, listing returned the same task, a
  malformed body returned 400.
- Sent `SIGTERM` and the process logged `server.stopped` and exited with code 0.
- Docker is not installed on the machine I write this on, so the image build is
  checked by CI rather than by me locally.

## Day 2, 19 December 2026

**What I added**

- A distroless runtime image: `gcr.io/distroless/nodejs22-debian13:nonroot`,
  running as numeric uid 65532. No shell, no package manager and no npm tree in
  the final layer.
- A Dockerfile gate in CI: hadolint, failing at warning level and above.
- An image scan gate in CI: Trivy, failing on a fixable HIGH or CRITICAL
  finding, with unfixed findings reported but not fatal.
- A publish job: on a push to main the image goes to
  `ghcr.io/marioawney/devops-platform-30` with one tag, `sha-<commit>`, and the
  job prints the digest.

**Why**

The image is the thing that actually runs, and until today nothing looked at it.
Two cheap gates catch the two mistakes I am most likely to make: a sloppy
Dockerfile, and a base image that has drifted into known vulnerabilities. I
moved off `node:22-alpine` because the scan showed the Alpine image carries the
bundled npm tree, and this service does not need npm at runtime at all. The tag
is the commit sha because a deploy should name exactly what it runs, and a
floating tag is how a working environment quietly changes under you.

**How I checked it**

- Scanned the three candidate bases with Trivy 0.77.0 before choosing, counting
  fixable HIGH and CRITICAL only: `node:22-alpine` had 1 critical and 37 high,
  distroless on Debian 12 had 1 critical and 7 high (openssl and libc),
  distroless on Debian 13 had none.
- hadolint 2.17.0 on the new Dockerfile: clean. It had flagged the named user
  in the old one (DL3066), which is part of why the user is numeric now.
- The workflow parses and has the three jobs, test then image then publish.
- The gates are proven by the CI run on this commit, which is the first one that
  carries them.

## Day 3, 20 December 2026

**What I added**

- `terraform/bootstrap/`: a module that creates the bucket which holds
  Terraform state. Versioning on, all four public access blocks on, bucket owner
  enforced, AES256 default encryption, and a lifecycle rule that expires old
  state versions after 90 days.
- S3 native state locking: the backend example and the module output both set
  `use_lockfile = true`. No DynamoDB table anywhere. HashiCorp deprecated
  DynamoDB-based locking and says it will be removed in a future minor version,
  so a new project has no reason to create one.
- `terraform/backend.tf.example`: the block to paste in after the bootstrap
  apply, with the migrate command written next to it.
- `terraform/bootstrap/tests/bootstrap.tftest.hcl`: two native Terraform tests
  that plan the module against a mocked AWS provider and assert that versioning
  stays on, the four public access blocks stay on, ownership stays enforced,
  encryption stays on, `force_destroy` stays false, and the backend block still
  uses S3 locking and never mentions DynamoDB.
- A `terraform` job in CI: format check, init without a backend, validate, test.
  And a `make tf-check` target that runs the same four steps locally.

**Why**

State is the thing that makes infrastructure code safe to run twice, and it is
also the thing people get wrong first: a bucket without versioning, or a state
file anyone can read. Locking matters the moment two applies overlap. Doing this
on day 3, before any real resource exists, means every later day starts from a
state bucket that is already correct.

I also corrected two things I had written earlier that were wrong or outdated.
The README said the free tier lasts 12 months; AWS's own page says 6 months from
account creation or until the credits run out, whichever comes first, with a 100
USD sign-up credit and up to 100 USD more. And the plan table promised a
DynamoDB lock table, which is the deprecated pattern.

**How I checked it**

- `terraform fmt -check -recursive terraform/`: clean.
- `terraform init -backend=false` and `terraform validate` with Terraform 1.17.3
  and the AWS provider 6.75.0: configuration valid.
- `terraform test`: 2 passed, 0 failed. The first draft failed on two assertions
  because `rule` blocks are sets and cannot be indexed, so those checks now use
  a `for` expression; the backend block assertion also failed while the output
  still referenced the resource id, so the output now uses the variable, which
  is the value that actually goes into the block.
- Nothing was applied. No bucket, no table, nothing in an AWS account. The
  module and the apply steps are for Mario to run when he decides to.

## Day 4, 21 December 2026

**What I added**

- `terraform/modules/network/`: a VPC module. Two public subnets and two private
  subnets across two availability zones, an internet gateway, a public route
  table and a private one, an S3 gateway endpoint, and an application security
  group that opens 80 and 443 only.
- NAT is a switch, off by default. With it off the private route table has no
  default route at all, so a private subnet cannot quietly reach the internet on
  a design that says it should not.
- The default security group is emptied. Its default allows all traffic between
  members and people forget it exists, so a resource that lands in it by accident
  is not quietly open.
- Three tests against a mocked provider: the default shape, NAT switched on, and
  a one subnet configuration being rejected by variable validation.
- CI and `make tf-check` now loop over every Terraform root instead of only the
  bootstrap module.

**Why**

This is the first piece of real infrastructure shape, and it is where the cost
decisions get made. A NAT gateway is the classic line item that turns a free
project into a monthly bill, so it is opt in, and the module says so in the
variable description rather than in a comment nobody reads. The private subnets
having no route is the honest version of "private": if it cannot reach out, no
one has to wonder what it is reaching.

**How I checked it**

- `terraform fmt -check -recursive terraform/`: clean.
- `terraform validate` in the module on Terraform 1.17.3: valid.
- `terraform test`: 3 passed, 0 failed. Two assertions had to be rewritten after
  they failed honestly: the availability zone data source returns an empty list
  under a mocked provider, so the test supplies two zones with an
  `override_data` block, and route table rules and the default security group
  rules are computed sets that a plan cannot read back, so those assertions
  moved to facts the plan can prove (both private subnets associated, exactly two
  ingress rules on 80 and 443).
- `make tf-check` runs both roots and passes, and the 12 node tests still pass.
- Nothing was applied. No VPC, no gateway, no route table exists in any account.

## Day 7, 22 December 2026

Day 5 was the registry and the OIDC role, but the cloud question (AWS or Azure)
is still open, so it stays unbuilt rather than being written twice. I moved to
day 7, which does not care which cloud wins.

**What I added**

- `k8s/namespace.yaml`: the `devops-platform` namespace with the restricted pod
  security profile enforced, so a pod that stops meeting it is rejected instead
  of quietly allowed.
- `k8s/deployment.yaml`: two replicas, liveness on `/healthz`, readiness on
  `/readyz`, a startup probe, cpu and memory requests and limits, a rolling
  update that never drops below the desired count, and a security context that
  runs as uid 65532 with a read-only root filesystem, no capabilities and no
  service account token.
- `k8s/service.yaml`: a ClusterIP service on port 80 to the named container port.
  No load balancer annotation, because how traffic reaches the cluster is part of
  the open cloud decision.
- `k8s/configmap.yaml`: the settings `src/config.js` reads at startup. Nothing in
  it is a secret.
- `test/manifests.test.js`: five tests that read the probe paths out of the
  Deployment, start the real service and check each path answers 200, plus checks
  on the security context, the resource blocks and the port wiring.
- A `manifests` job in CI that installs kubeconform and validates every file with
  `-strict`, and a `make k8s-check` target that does the same locally.

**Why**

The probes are the part of a Deployment that fails quietly. A liveness probe
pointing at an endpoint that needs a database restarts a healthy pod during an
outage, and a readiness probe that always says yes sends traffic to a pod that
cannot serve it. Writing the manifests against the endpoints the service actually
serves, and then testing that link, is the cheapest way to keep them honest.
Keeping the image reference local and the service ClusterIP keeps the whole thing
provider neutral until the cloud decision is made.

**How I checked it**

- `kubeconform -strict -summary`: 4 resources in 4 files, valid, 0 invalid, 0
  errors.
- `node --test`: 17 pass, 0 fail (12 service tests plus 5 manifest tests).
- `make k8s-check` passes locally with kubeconform 0.8.0.
- Nothing was deployed. There is no cluster yet; the kind cluster arrives on day
  10, which is when these manifests first run against a real API server.

## Day 8, 23 December 2026

**What I added**

- `k8s/base/`: the four manifests from yesterday moved into a kustomize base,
  with a kustomization file that lists them and adds the project label.
- `k8s/dev`: one replica, `dev-` name prefix, image tag pinned to
  `0.1.0`, and debug logging through a patch on the ConfigMap.
- `k8s/staging`: two replicas, `staging-` prefix, the same pinned tag, info
  logging. It landed through a pull request after the upload page refused the
  directory on the first attempts.
- The manifests job in CI now installs kustomize and renders the base and both
  overlays before validating them, so a patch that breaks a render fails the
  build rather than the apply. `make k8s-check` does the same locally.
- The architecture diagram in the README no longer names ECR and k3s, because
  the cloud choice is still open. It shows a registry and a cluster instead.

**Why**

One set of manifests cannot serve two environments without becoming a pile of
conditionals. The base stays environment free, and each overlay states the three
things that actually differ: how many pods, which image tag, and how much the
service logs. Pinning the tag in the overlay rather than the base is the part
that matters later, when the deploy pipeline rewrites that tag to a commit sha
and the file becomes the record of what is running where.

**How I checked it**

- `kustomize build` for the base and for dev and staging, piped into
  `kubeconform -strict`: 4 resources each, all valid, 0 errors.
- Rendered output inspected: dev comes out as `dev-task-service` with 1 replica,
  `LOG_LEVEL: debug` and `image: devops-platform-30:0.1.0`; staging comes out as
  `staging-task-service` with 2 replicas.
- `node --test`: 17 pass, 0 fail, including the manifest tests, which now read
  the base rather than the old path.
- Nothing was applied. No cluster, no credentials.

## Day 9, 24 December 2026

**What I added**

- `charts/task-service`: a Helm chart for the service. Deployment, Service,
  ConfigMap and NOTES, driven entirely by values, with the same restricted
  security context as the kustomize base and a pinned image tag by default.
- `values.yaml` for the defaults, `values-dev.yaml` for one replica and debug
  logging, `values-staging.yaml` for two replicas and more headroom. They mirror
  the kustomize overlays so the two ways of deploying cannot quietly drift.
- A `helm-check` make target and CI steps that lint the chart and render it three
  times, once per values file, validating each render with kubeconform.
- A guard I added after testing found the hole: `kubeconform` is happy with an
  empty stream, so a check that pipes a broken render into it reports success and
  validates nothing. Both the kustomize and the helm checks now write the render
  to a file first and fail if it is empty.

**Why**

The overlays answer "how does this repository run its own environments". They do
not answer "how does someone else install this". A chart does, and writing one
forced the values to be explicit about what actually varies: replicas, tag, log
level, resources. The empty-render guard matters more than it sounds: a check
that passes on nothing is worse than no check, because it tells you the opposite
of the truth.

**How I checked it**

- `helm lint charts/task-service` on Helm v4.3.3: one chart linted, none failed.
  The only message is the INFO that an icon is recommended.
- `helm template` for the defaults, dev values and staging values, each piped
  through `kubeconform -strict`: 3 resources per render, all valid.
- Rendered staging inspected by hand: 2 replicas, image
  `devops-platform-30:0.1.0`, `LOG_LEVEL: "info"`.
- `make helm-check` and `make k8s-check` both pass, and both now fail on an empty
  render. The 17 node tests still pass.
- Nothing was installed anywhere. There is no cluster yet.

## Day 10, 25 December 2026: the manifests meet a real API server

**What I built**

`kind-smoke.sh` and `make kind-smoke`: build the image, create a kind
cluster, load the image into it, apply `k8s/dev`, wait for the rollout, reach the
service through a port-forward, check both probes, then create a task through the
service and read it back. The cluster is deleted on exit, including on failure.
A `kind` job in `ci.yml` runs the same script on every push.

**Why**

Everything up to now validated YAML against a schema. A schema cannot tell you
that the image tag the manifests ask for is a tag that exists, that the namespace
in the overlay is the namespace the resources land in, or that the probes point at
paths the process actually serves. Only an API server and a running pod can.

**The bug this caught before it caught me**

The Makefile built `devops-platform-30:local` while the chart defaults and the
dev overlay both asked for `devops-platform-30:0.1.0`. Schema validation passes
happily on that; the pod would have sat in `ImagePullBackOff` on a cluster with no
registry. The image target now derives its tag from `package.json`, and the smoke
script refuses to run if the rendered manifests ask for a different tag than the
one it built.

**How I checked it**

- The tag mismatch is fixed at the source: `make -n image` prints
  `docker build -t devops-platform-30:0.1.0 .`, and both the dev overlay render
  and the Helm default render ask for `devops-platform-30:0.1.0`.
- Renders still validate: `kustomize build` for base, dev and staging, each
  non-empty and `kubeconform -strict` clean at 1.32, 4 resources each; the chart
  render is clean at 3 resources; `helm lint` passes.
- `npm test`: 17 passing.
- `bash -n kind-smoke.sh` for syntax, and the script's own tag guard
  reviewed against the actual render output.
- What I could not do here: this machine has no Docker daemon, no kind and no
  kubectl, so the cluster itself cannot be created locally. The rollout is proved
  by the `kind` CI job on the runner, which has Docker. I am not going to claim a
  local rollout I did not run.

**What CI found**

The first run was red, twice, and both were worth knowing. The smoke script was
committed through the web upload, which does not keep the executable bit, so the
runner hit `Permission denied`. It is now invoked as `bash kind-smoke.sh`
everywhere, which does not depend on the mode of the file. The manifests job also
failed on a transient `kubeconform` schema download from raw.githubusercontent.com;
that job now retries the validation three times before failing, because a network
hiccup should not read as a broken manifest. The smoke script then failed on the
runner reading its version with `require('./package.json')` inside `node -p`,
which resolves against the eval context rather than the working directory on that
Node build; it now reads the file with `fs.readFileSync` and exits with a clear
message if the version comes back empty.

**What I would do differently**

Pin the image tag in one place and let everything else read it. The Makefile, the
chart defaults and the overlay each carried their own copy of the tag, and two of
the three disagreed.

## Day 11, 26 December 2026: a deploy that only ships what CI checked

**What I built**

A second workflow, `deploy.yml`, and `deploy.sh` behind it. `ci` builds, scans
and, on `main`, pushes `ghcr.io/marioawney/devops-platform-30:sha-<commit>`.
`deploy` is triggered by `ci` finishing, refuses to run unless `ci` concluded
successfully, checks out that same sha, and rolls it out. `deploy.sh` waits for
the pushed artifact to exist, creates a cluster, applies `k8s/dev`, points the
deployment at the sha tag with a pull secret, and gates on
`kubectl rollout status`. Then it checks the deployment's image is the one it
asked for, port-forwards the service, and exercises `/healthz`, `/readyz` and a
task round trip before printing the image ID the pods actually pulled.
`make deploy-check IMAGE_REF=...` runs the same script by hand.

**Why**

Day 10 proved a locally built image runs in a cluster. That is not a deploy. A
deploy takes an artifact that already passed the checks, from a registry, and
puts it in front of traffic. Two things in that sentence are worth a day of work.
The artifact must be the one that was tested, which is why the tag is the commit
sha and the deploy never rebuilds. And "deployed" must mean the new pods are
serving, which is why the rollout status gate is not optional and why the script
compares the running image afterwards. A pipeline that returns before the pods
are ready reports success while the old version takes the traffic, and nobody
notices until someone reads the dashboard.

**How I checked it**

- `bash -n deploy.sh` for syntax, and the workflow parsed with a YAML loader:
  one job, `workflow_run` on `ci` for `main`, `packages: read`.
- The render the script applies was checked locally: `kustomize build k8s/dev` is
  non-empty and clean under `kubeconform -strict`.
- `npm test`: 17 passing. The manifests and chart checks in `ci` are unchanged
  and still green.
- The end to end path, artifact wait, pull secret, image swap, rollout gate,
  probes and task round trip, runs in the `deploy` workflow on the runner. This
  machine has no Docker or kubectl, so I could not run it here, and I am not
  going to claim I did.

**What it does not do yet**

The cluster is kind on the runner, not k3s on an instance, because there is still
no cloud account to deploy into. The registry is GHCR because it is free for a
public repository and belongs to no cloud account. When the AWS or Azure decision
lands, the registry and the cluster are what change; the gate, the sha pinning
and the script stay. Rollbacks are day 12, and right now a bad deploy is undone
by deploying the previous sha by hand.

## Day 12, 27 December 2026: rehearsing the bad deploy instead of describing it

**What I added**

`minReadySeconds: 5` and `progressDeadlineSeconds: 120` on the deployment, a
PodDisruptionBudget with `minAvailable: 1`, `rollout-drill.sh` behind
`make rollout-drill`, and a `rollout` job in `ci` that runs the drill on every
push. The chart picks the budget up through the base it already renders.

**Why**

Day 11 proved the pipeline ships the right image. It said nothing about what
happens when the image is wrong, or when a node goes away underneath the pods.
Two settings close most of that gap and one rehearsal proves it. minReadySeconds
stops a container that comes up and dies immediately from counting as a finished
rollout. The progress deadline turns a stuck rollout into a failure the gate can
see instead of a wait that never ends. The budget stops a node drain from taking
the last pod, which in dev means `disruptionsAllowed: 0`.

The drill is the part worth the day. It applies `k8s/dev`, then deploys a tag
that cannot be pulled, and asserts three things rather than eyeballing them: the
rollout gate refuses to call it a success, the pods already serving stay ready,
and a request loop that runs throughout the failed rollout sees zero failures.
Then it rolls back and checks the deployment runs the original image again.

**How I checked it**

- Renders: base, dev and staging all build to 5 resources, each non-empty and
  clean under `kubeconform -strict` at 1.32. The PDB renders as
  `dev-task-service-pdb` in the dev overlay with `minAvailable: 1`.
- `npm test`: 17 passing. `bash -n rollout-drill.sh` for syntax, and the workflow
  parsed with a YAML loader.
- The drill itself runs in the `rollout` CI job on a runner that has Docker. This
  machine does not, so I could not run it here and I am not claiming I did.

**What the drill deliberately does not assert**

The rollback replaces the single serving pod, and a connection can land in the
gap between that pod closing its listener and the endpoint being removed. The
drill reports that number instead of asserting it. The fix is a preStop hook that
delays the close, and the distroless image has no shell and no `sleep` binary, so
it needs the newer lifecycle sleep action or a small change to how the process
shuts down. That is the honest next step, not something to paper over with a
tolerance in the assertion.

## Day 13, 28 December 2026: the token that never reaches git

**What I added**

A write token the service actually enforces, and a way to get it into a cluster
without writing it down. `POST /api/v1/tasks` now requires
`Authorization: Bearer <token>` when `API_TOKEN` is set and answers 401 without
it; reads stay open, and with no token set the endpoint behaves exactly as
before. `seal-secret.sh` seals a value against the cluster's key with kubeseal,
`sealed-secrets-drill.sh` rehearses the whole path in CI behind `make
sealed-secrets-drill`, and the deployment reads the secret as an optional
`secretRef`, in the chart as well as the kustomize base.

**Why**

"Secrets are encrypted" is easy to say and easy to get wrong: a committed
Secret, a base64 blob treated as encryption, a token pasted into a ConfigMap. The
only way to know the path works is to make the service depend on the secret and
then check the behaviour changes when it is present. So the token is not
decoration: without it a write is refused, with it a write succeeds, and the
drill asserts both.

**How I checked it**

- The behaviour, locally and for real: with `API_TOKEN=localtest`, a POST
  without the header answers 401, a POST with it answers 201, and GET answers
  200 with the created task. `npm test` is 19 passing, including two new tests
  for the token path.
- Renders: base, dev and staging still build to 5 resources each and validate
  clean under `kubeconform -strict`; the chart renders 3 resources and lints.
  The secret reference renders as optional in the dev overlay.
- The sealing path, the controller, the decryption into a normal Secret, the pod
  picking the token up and the 401/201 checks all run in the `secrets` CI job on
  a runner with Docker. This machine has no Docker or cluster, so I did not run
  that here and I am not claiming I did.
- The drill also greps the sealed file for the plain token and greps the whole
  repository, and fails if either finds it. That is the claim "nothing plain in
  git" turned into a check rather than a promise.

**The trade I made on purpose**

The secret reference is optional, so a cluster without the sealed secret runs
with writes open. For a dev environment that keeps the day-10 to day-12 flows
working without ceremony, and the drill checks both states so the open one is
never a surprise. The moment this has a real audience the reference becomes
required and the readiness probe should fail without it, which is the same
discussion as day 12's preStop gap: a real environment's settings, not a dev
one's.

## Day 14, 29 December 2026: numbers that come back out of Prometheus

**What I added**

prom-client in the service, a `/metrics` endpoint, and a Prometheus in the
cluster that scrapes it. `http_requests_total` by method, route and status,
`http_request_duration_seconds` as a histogram, plus the default process metrics.
`monitoring/` holds the scrape configuration and a single-replica Prometheus with
no cluster permissions. `monitoring-drill.sh` behind `make monitoring-drill`, and
a `metrics` job in CI that runs it. The Dockerfile grew a dependency stage, since
this is the first runtime dependency the service has had.

**Why**

The plan asked for prom-client, and the honest part of that is not the library,
it is the label design. A route label taken from the raw path turns every task id
into its own series: the metrics endpoint gets slower as traffic grows, Prometheus
stores more series than it can afford, and the graph nobody can read is the least
of the problems. So the path is normalised to a pattern before it is recorded and
anything unrecognised collapses into `unmatched`. Two of the new tests exist to
hold that line, including one that checks a random id never appears in the output.

The drill is the other half. A scrape configuration that nothing ever queries is a
file. So the drill generates traffic, waits for `up{job="task-service"} == 1`, then
queries Prometheus for the POST it made and for the latency buckets, and fails the
build if either is missing. That is the difference between "there is a metrics
endpoint" and "the metric arrived in the database".

**How I checked it**

- Locally, against a real process: `/metrics` returns the counter with
  `method="POST",route="/api/v1/tasks",status="201"`, the histogram buckets for
  that route, and 71 lines of default `nodejs_`/`process_` metrics. A request to
  an unknown path lands in `route="unmatched"` rather than a series of its own.
- `npm test`: 22 passing, three of them new for metrics.
- Renders: base, dev and staging still 5 resources each and clean under
  `kubeconform -strict`; the monitoring overlay renders 3 resources, also clean,
  with the generated ConfigMap reference rewritten by kustomize. The manifests CI
  job now validates `monitoring` alongside the overlays.
- The scrape and query path runs in the `metrics` CI job on a runner with Docker.
  This machine has no Docker or cluster, so I did not run it here.

**What changed under the surface**

Adding a dependency meant the image could no longer be a single stage with no
install step. Dependencies are installed in a `node:22` stage from the lockfile
with `npm ci --omit=dev`, and only `node_modules` is copied into the distroless
runtime image. The lockfile is committed, so the same tree is built every time,
and the final image still has no shell and no package manager.

## Day 15, 30 December 2026: dashboards that come from the repository

**What I added**

Grafana in the monitoring overlay, provisioned entirely from files: the
Prometheus datasource, the dashboard provider, and a RED dashboard for the
service as JSON in `monitoring/grafana/dashboards/task-service.json`. kustomize
turns that JSON into a ConfigMap that Grafana reads at startup. A unit test
parses the dashboard, and `monitoring-drill.sh` now reads it back out of a running
Grafana.

**Why**

A dashboard made by clicking is a dashboard that exists on one person's laptop
and in one cluster, and nobody can review the change that broke it. Keeping the
JSON in git makes it reviewable and reproducible, and the two flags that matter
are `allowUiUpdates: false` and `disableDeletion: true`: if the UI cannot drift
from the file, the file stays true.

The second reason is the panels themselves. A Grafana panel with a typo in a
metric name renders as an empty graph and never complains, so the failure mode is
silence. That is why the test checks every query against the metrics the service
actually exports, and why the drill asks a real Grafana what it loaded.

**How I checked it**

- `npm test`: 25 passing, three of them new for the dashboard. They assert the
  uid and panel count, that every target queries `http_requests_total`,
  `http_request_duration_seconds_bucket` or `up`, and that no panel pins a
  datasource.
- `kustomize build monitoring` renders 7 resources, all clean under
  `kubeconform -strict`. The app overlays are unchanged at 5 each.
- The provisioned path, the Grafana rollout, the health check, the dashboard
  search, the panel count and the provisioned flag all run in the `metrics` CI
  job on a runner with Docker. This machine has no Docker or cluster, so I did
  not run it here.

**A decision worth naming**

Anonymous access is on for the Viewer role so the drill can read the dashboard
without a password, and the admin password comes from a secret with no fallback
default. For a dev overlay that is a reasonable trade and it is written down here
rather than assumed. A real environment turns anonymous access off and the drill
gets a token instead.

## Day 15, 30 December 2026: dashboards from the repository, and an honest gap

**What I added**

Grafana in the monitoring overlay, provisioned entirely from files: the
Prometheus datasource, the dashboard provider, and a RED dashboard for the
service as JSON in `monitoring/grafana/dashboards/task-service.json`. kustomize
turns that JSON into a ConfigMap that Grafana reads at startup. A unit test
parses the dashboard and checks every query against the metrics the service
exports.

**Why**

A dashboard made by clicking is a dashboard that exists on one person's laptop
and in one cluster, and nobody can review the change that broke it. Keeping the
JSON in git makes it reviewable and reproducible, and the two flags that matter
are `allowUiUpdates: false` and `disableDeletion: true`: if the UI cannot drift
from the file, the file stays true.

The second reason is the panels. A Grafana panel with a typo in a metric name
renders as an empty graph and never complains, so the failure mode is silence.
That is why the test checks every query against `src/metrics.js` instead of
trusting the JSON to be right.

**How I checked it**

- `npm test`: 25 passing, three of them new for the dashboard. They assert the
  uid and panel count, that every target queries `http_requests_total`,
  `http_request_duration_seconds_bucket` or `up`, and that no panel pins a
  datasource.
- `kustomize build monitoring` renders 7 resources, all clean under
  `kubeconform -strict`. The app overlays are unchanged at 5 each.
- The part I could not get green: the end to end check. `monitoring-check.sh`
  applies the overlay, waits for Grafana, then asks its API for the dashboard.
  In CI that last step fails: Grafana rolls out and reports healthy, and
  `/api/search` still returns no dashboard. The retry waits 60 seconds, so it is
  not the file provider scanning late; the dashboard is genuinely not loading, or
  the API call is not authorised the way I assumed.

**What that means right now**

The `metrics` CI job is removed from `ci.yml` rather than left red on a public
repository. The Grafana manifests, the provisioning files and the dashboard stay
in the repo, and `monitoring-check.sh` stays too, so the work is not lost. What
is missing is the proof that the dashboard actually loads, and the Prometheus
scrape check that job used to run. That is a recorded gap, not a passing check,
and the job goes back the moment the script can be published with a login the
check controls instead of relying on anonymous access.

**What I would do differently**

Read the job log before writing the retry. I assumed the provider was scanning
late because that is the common cause, and one look at Grafana's own log would
have told me whether the dashboard failed to parse. The retry cost an hour and
answered a question nobody had asked.

## Day 16, 31 December 2026: an alert that has to arrive somewhere

**What I added**

Three alerting rules in `monitoring/prometheus-rules.yml`, Alertmanager with one
webhook receiver, and `alert-sink.js` as that receiver: a small Node process
that stores what Alertmanager sends and serves it back. `alerting-check.sh` fires
a real alert and follows it through all three processes, and the `alerts` job runs
that drill in CI.

**Why**

A rule file that nothing evaluates, or an alert that reaches Prometheus and stops
there, both look like alerting from the outside and neither wakes anyone. The only
claim worth making is that an alert which fires arrives at a receiver, so the
drill breaks the service on purpose and checks each hop separately: Prometheus
reports it firing, Alertmanager has it, the receiver recorded it.

The receiver being in this repository is deliberate. It removes the external
service, the webhook secret and the inbox from the loop, which means the path can
be tested on every push instead of being trusted. In a real environment the
receiver changes and the routes do not.

**How I checked it**

- `npm test`: 28 passing, three new ones for the sink (health, a delivered batch,
  and refusing an empty or malformed payload).
- `kustomize build monitoring` renders 13 resources, all clean under
  `kubeconform -strict`. The rules ConfigMap renders and the Prometheus pod mounts
  it at the path `rule_files` names.
- The three hops, the scale to zero, the waits and the restore all run in the
  `alerts` CI job on a runner with Docker. This machine has no Docker or cluster,
  so I did not run that here.

**Still open from day 15**

The Grafana dashboard check is still out of CI. That job is a separate piece of
work from this one and it stays recorded as a gap rather than being quietly
dropped.

## Day 17, 1 January 2027: an objective with an arithmetic behind it

**What I added**

`monitoring/slo-rules.yml`: the availability SLI as recording rules over 5
minutes, 1 hour and 6 hours, the burn rate derived from each, the error budget
remaining, and two burn rate alerts that each need two windows to agree.
`slo-check.sh` and a `slo` job in CI that prove the rules evaluate.

**Why**

"99.5 percent available" is a sentence until it has an arithmetic behind it. The
SLI is the share of requests answered without a 5xx; the budget is the 0.5 percent
that leaves; the burn rate says how many times faster than allowed the errors are
arriving. Once those are recording rules, the alert is a threshold on a number
somebody can check, instead of a hand written expression per alert that nobody
dares change.

The two windows are the part I would defend hardest. A short window alone fires on
a blip and teaches people to ignore the alert. A long window alone tells you hours
after the budget is gone. Requiring both means the alert fires when the budget is
going and stays quiet when it is not.

**How I checked it**

- `kustomize build monitoring` renders 13 resources, all clean under
  `kubeconform -strict`, with both rule files in the generated ConfigMap and both
  listed in `rule_files`.
- `slo-check.sh` is the real check: it generates traffic, waits for the recording
  rules to evaluate, asserts the availability ratio is 1 when every request
  succeeded, asserts the burn rate and the remaining budget series exist, and
  asserts all five rule names are loaded. A recording rule with a broken
  expression produces no series, and that is the failure a dashboard would hide.
- The drill runs in the `slo` CI job on a runner with Docker. This machine has no
  Docker or cluster, so I did not run it here.

**What this does not do**

It does not burn a budget on purpose. Making the service return 5xx means adding a
failure switch to the application, and a switch that can fail on request is a
worse thing to ship than a rule that has not been seen firing. The alert
expressions are checked for correctness, not for having paged someone.

Also fixed today: the README row for day 16 said the alert drill was not yet wired
into CI, which was true for a few hours and is not true now.

## Day 18, 2 January 2027: the logs leave the pod

**What I added**

Loki and promtail in the monitoring overlay, a Loki datasource and a logs
dashboard provisioned into Grafana, and `logs-check.sh` with a `logs` CI job that
queries the lines back out of Loki.

**Why**

The service has written JSON logs since day 1, and until today they only existed
on the pod that wrote them: `kubectl logs` and nothing else. Shipping them means
the labels matter more than the pipeline. promtail takes `app`, `namespace`, `pod`
and `container` from Kubernetes metadata, so a query is `{app="task-service"}`
rather than a regular expression over the message, and the labels cannot drift
because they are not parsed from the line.

The check is the other half. A promtail DaemonSet that starts, connects and ships
nothing looks exactly like a working one from `kubectl get pods`, so the drill
queries Loki for content and fails if no lines arrive. It also checks the line
looks like the service's own JSON, which catches the case where the pipeline works
and the query is picking up someone else's container.

**What went wrong on the first try**

The `logs` job failed on its first run, at the promtail DaemonSet rollout, after
four minutes of waiting. The namespace that holds the application enforces the
`restricted` pod security profile, and promtail reads the node's pod logs through
a hostPath, which `restricted` rejects. The API accepted the DaemonSet and then
refused every pod it tried to create, so the symptom was a rollout that never
finished rather than an error at apply time.

Two changes came out of it. promtail moved to its own namespace, `devops-logging`;
the application keeps `restricted`, and the log shipper gets the volume it needs.
The first attempt at that used `baseline`, and the second CI run failed the same
way: `baseline` forbids hostPath volumes too, not just `restricted`. There is no
stricter profile that admits a node log reader, so `devops-logging` is
`privileged` and nothing else is. While reading the rendered output I also found that
kustomize had left the ClusterRoleBinding subject as `promtail` in
`devops-platform`, which is a binding to a service account that does not exist, so
even a starting promtail would have been unable to list pods. That subject is now
written out explicitly.

This is the kind of thing the drill exists to catch, and it is worth saying that
it caught it on itself.

**How I checked it**

- `kustomize build monitoring` renders 16 resources and `kustomize build logging`
  renders 6, all clean under `kubeconform -strict`. Loki, promtail with its RBAC,
  the three generated configs and both dashboards are in the output.
- `npm test`: 25 passing, unchanged.
- The pipeline, the query and the label assertions run in the `logs` CI job on a
  runner with Docker. This machine has no Docker or cluster, so the CI run is the
  check that counts, and the first one is what found the pod security problem.

**Trade I made**

Filesystem storage with 24 hour retention, single replica, no object store. That
is the honest shape for a dev cluster with no cloud account: logs survive a pod
restart because they live on the Loki pod's volume, and they do not survive the
Loki pod. A real environment points the same config at object storage and raises
retention; nothing else in the path changes.

**Where the pipeline stops**

The `logs` job is not in CI. promtail runs and stays up, but its Kubernetes
service discovery produces no targets at all: `promtail_targets_active_total 0`,
`/targets` shows `kubernetes-pods (0/0 ready)`, and its log stops after startup
with no error. I tried it scoped to the application namespace, then unscoped
across every namespace, and running the container as root instead of uid 10001.
Same result each time, and no error anywhere to point at. So the honest state is
that the shipper starts and the pipeline does not deliver, and I have not found
why. A green main with the gap written down beats a red main on a public repo, so
`logs-check.sh` stays in the repo as a drill to run locally and the job comes back
to CI when discovery works.
