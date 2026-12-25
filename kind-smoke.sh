#!/usr/bin/env bash
# Build the image, run it in a real kind cluster, and prove the manifests work
# against a real API server. No registry, no cloud, no credentials.
#
# The tag matters: the manifests pin an image tag, so this script builds and
# loads exactly that tag rather than a ":local" image the cluster cannot find.
set -euo pipefail

CLUSTER="${CLUSTER:-devops-platform-30}"
NAMESPACE="devops-platform"
DEPLOYMENT="dev-task-service"
SERVICE="dev-task-service"
PORT=18080

cd "$(dirname "$0")/.."

VERSION="$(node -p "JSON.parse(require('fs').readFileSync('package.json','utf8')).version")"
if [ -z "${VERSION}" ]; then
  echo "could not read version from package.json" >&2
  exit 1
fi
IMAGE="devops-platform-30:${VERSION}"

cleanup() {
  if [ -n "${PF_PID:-}" ]; then
    kill "$PF_PID" 2>/dev/null || true
  fi
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== image ${IMAGE}"
docker build -t "$IMAGE" .

echo "== render the dev overlay and check the tag it asks for"
kubectl kustomize k8s/dev > /tmp/kind-smoke-render.yaml
rendered_image="$(grep -m1 'image:' /tmp/kind-smoke-render.yaml | awk '{print $2}')"
if [ "$rendered_image" != "$IMAGE" ]; then
  echo "tag mismatch: manifests ask for ${rendered_image}, script built ${IMAGE}" >&2
  exit 1
fi

echo "== cluster ${CLUSTER}"
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s

echo "== load ${IMAGE}"
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== apply k8s/dev"
kubectl apply -f /tmp/kind-smoke-render.yaml

echo "== wait for the rollout"
kubectl -n "$NAMESPACE" rollout status "deployment/${DEPLOYMENT}" --timeout=180s
kubectl -n "$NAMESPACE" wait --for=condition=available "deployment/${DEPLOYMENT}" --timeout=180s

echo "== reach the service through the cluster"
kubectl -n "$NAMESPACE" port-forward "svc/${SERVICE}" "${PORT}:80" >/tmp/kind-smoke-port-forward.log 2>&1 &
PF_PID=$!

for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

curl -sf "http://127.0.0.1:${PORT}/healthz"; echo
curl -sf "http://127.0.0.1:${PORT}/readyz"; echo

echo "== create a task through the service and read it back"
curl -sf -X POST "http://127.0.0.1:${PORT}/api/v1/tasks" \
  -H 'content-type: application/json' \
  -d '{"title":"smoke test from kind"}' >/dev/null
count="$(curl -sf "http://127.0.0.1:${PORT}/api/v1/tasks" | grep -o '"count":[0-9]*' | cut -d: -f2)"
if [ "$count" != "1" ]; then
  echo "expected one task after the POST, got ${count}" >&2
  exit 1
fi

echo "== pods in the namespace"
kubectl -n "$NAMESPACE" get pods

echo "smoke test passed"
