#!/usr/bin/env bash
# Deploy a pushed image the way the pipeline does it: the artifact comes out of
# the registry, not out of a local build. kind stands in for a real cluster so
# this runs on a CI runner and on a laptop with no cloud account.
#
# usage: deploy.sh <image-ref>
#   deploy.sh ghcr.io/marioawney/devops-platform-30:sha-abc123
#
# GHCR_USER and GHCR_TOKEN are optional; when set they are used to log in and to
# build the pull secret, which is what a private package needs.
set -euo pipefail
cd "$(dirname "$0")"

IMAGE_REF="${1:-}"
if [ -z "$IMAGE_REF" ]; then
  echo "usage: deploy.sh <image-ref>" >&2
  exit 2
fi

CLUSTER="${CLUSTER:-deploy-check}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
CONTAINER=task-service
PULL_SECRET=ghcr-pull
PORT=18081
REGISTRY="${IMAGE_REF%%/*}"

cleanup() {
  if [ -n "${PF_PID:-}" ]; then
    kill "$PF_PID" 2>/dev/null || true
  fi
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

if [ -n "${GHCR_USER:-}" ] && [ -n "${GHCR_TOKEN:-}" ]; then
  printf '%s' "$GHCR_TOKEN" | docker login "$REGISTRY" -u "$GHCR_USER" --password-stdin >/dev/null
fi

# The deploy starts when ci goes green, which can be seconds after the image
# push finished, so the artifact is waited for rather than assumed.
echo "== wait for ${IMAGE_REF}"
for attempt in $(seq 1 30); do
  if docker manifest inspect "$IMAGE_REF" >/dev/null 2>&1; then
    echo "artifact present"
    break
  fi
  if [ "$attempt" -eq 30 ]; then
    echo "artifact ${IMAGE_REF} never appeared in ${REGISTRY}" >&2
    exit 1
  fi
  sleep 10
done

echo "== cluster ${CLUSTER}"
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s

echo "== apply k8s/dev"
kubectl kustomize k8s/dev > /tmp/deploy-render.yaml
test -s /tmp/deploy-render.yaml || { echo "empty render from k8s/dev" >&2; exit 1; }
kubectl apply -f /tmp/deploy-render.yaml

# The overlay keeps a placeholder tag on purpose, so the release is recorded in
# one place: this step. The pull secret exists because the package may be
# private; a public package ignores it.
echo "== point the deployment at ${IMAGE_REF}"
kubectl -n "$NAMESPACE" create secret docker-registry "$PULL_SECRET" \
  --docker-server="$REGISTRY" \
  --docker-username="${GHCR_USER:-unused}" \
  --docker-password="${GHCR_TOKEN:-unused}" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n "$NAMESPACE" patch deployment "$DEPLOYMENT" --type merge -p \
  "{\"spec\":{\"template\":{\"spec\":{\"imagePullSecrets\":[{\"name\":\"$PULL_SECRET\"}]}}}}" >/dev/null
kubectl -n "$NAMESPACE" set image "deployment/$DEPLOYMENT" "$CONTAINER=$IMAGE_REF"

# This is the gate. A deploy that returns before the new pods are serving is a
# deploy that reports success while the old version is still taking traffic.
echo "== rollout gate"
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s
running="$(kubectl -n "$NAMESPACE" get deployment "$DEPLOYMENT" -o jsonpath='{.spec.template.spec.containers[0].image}')"
if [ "$running" != "$IMAGE_REF" ]; then
  echo "deployment runs ${running}, expected ${IMAGE_REF}" >&2
  exit 1
fi

echo "== reach it through the cluster"
kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${PORT}:80" >/tmp/deploy-port-forward.log 2>&1 &
PF_PID=$!
for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done
curl -sf "http://127.0.0.1:${PORT}/healthz"; echo
curl -sf "http://127.0.0.1:${PORT}/readyz"; echo
curl -sf -X POST "http://127.0.0.1:${PORT}/api/v1/tasks" \
  -H 'content-type: application/json' -d '{"title":"deploy check"}' >/dev/null
count="$(curl -sf "http://127.0.0.1:${PORT}/api/v1/tasks" | grep -o '"count":[0-9]*' | cut -d: -f2)"
if [ "$count" != "1" ]; then
  echo "expected one task after the POST, got ${count}" >&2
  exit 1
fi

echo "== the image that is actually serving"
kubectl -n "$NAMESPACE" get pods -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.status.containerStatuses[0].imageID}{"\n"}{end}'
echo "deploy check passed"
