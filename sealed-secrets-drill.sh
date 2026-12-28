#!/usr/bin/env bash
# Prove the secret path end to end in a throwaway cluster: the value is sealed
# against the cluster's key, the plain value never lands in a file, the
# controller decrypts it into a normal Secret, the pod picks it up, and the
# write endpoint starts refusing requests that do not carry the token.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-sealed-secrets-drill}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
SECRET_NAME=task-service-secrets
CONTROLLER_NS=kube-system
CONTROLLER=sealed-secrets-controller
VERSION=v0.41.2
PORT=18083
IMAGE="devops-platform-30:0.1.0"
TOKEN="drill-$(date +%s)"

cleanup() {
  [ -n "${PF_PID:-}" ] && kill "$PF_PID" 2>/dev/null || true
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== kubeseal ${VERSION}"
curl -sSLo /tmp/kubeseal.tar.gz "https://github.com/bitnami/sealed-secrets/releases/download/${VERSION}/kubeseal-${VERSION#v}-linux-amd64.tar.gz"
tar xzf /tmp/kubeseal.tar.gz -C /tmp kubeseal
if ! install -m 0755 /tmp/kubeseal /usr/local/bin/kubeseal 2>/dev/null; then
  sudo install -m 0755 /tmp/kubeseal /usr/local/bin/kubeseal
fi
kubeseal --version

echo "== cluster ${CLUSTER}"
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s

echo "== sealed secrets controller"
kubectl apply -f "https://github.com/bitnami/sealed-secrets/releases/download/${VERSION}/controller.yaml" >/dev/null
kubectl -n "$CONTROLLER_NS" rollout status "deployment/${CONTROLLER}" --timeout=180s

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== apply k8s/dev with no secret present"
kubectl kustomize k8s/dev > /tmp/secrets-render.yaml
test -s /tmp/secrets-render.yaml || { echo "empty render from k8s/dev" >&2; exit 1; }
kubectl apply -f /tmp/secrets-render.yaml
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s

kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${PORT}:80" >/tmp/secrets-port-forward.log 2>&1 &
PF_PID=$!
for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

status="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/api/v1/tasks" \
  -H 'content-type: application/json' -d '{"title":"before the secret"}')"
if [ "$status" != "201" ]; then
  echo "without a secret the write endpoint should be open, got ${status}" >&2
  exit 1
fi
echo "no secret yet, writes are open (201)"

echo "== seal the token against this cluster's key"
sealed_file=/tmp/task-service-secrets.sealed.yaml
bash seal-secret.sh "$NAMESPACE" "$SECRET_NAME" "API_TOKEN=${TOKEN}" > "$sealed_file"
test -s "$sealed_file" || { echo "sealing produced nothing" >&2; exit 1; }
if grep -q "$TOKEN" "$sealed_file"; then
  echo "the sealed output contains the plain token, which it never should" >&2
  exit 1
fi
echo "sealed file written, plain token absent from it"

kubectl apply -f "$sealed_file"
for _ in $(seq 1 30); do
  if kubectl -n "$NAMESPACE" get secret "$SECRET_NAME" >/dev/null 2>&1; then break; fi
  sleep 2
done
kubectl -n "$NAMESPACE" get secret "$SECRET_NAME" >/dev/null

echo "== restart the deployment so the process picks the token up"
kubectl -n "$NAMESPACE" rollout restart "deployment/$DEPLOYMENT" >/dev/null
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s

# The port-forward holds a connection to one pod, and the restart replaced it,
# so the forward is rebuilt before the next request rather than assumed alive.
kill "$PF_PID" 2>/dev/null || true
kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${PORT}:80" >/tmp/secrets-port-forward.log 2>&1 &
PF_PID=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

status="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/api/v1/tasks" \
  -H 'content-type: application/json' -d '{"title":"no token"}')"
if [ "$status" != "401" ]; then
  echo "a write without the token should be refused, got ${status}" >&2
  exit 1
fi
echo "a write without the token is refused (401)"

status="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/api/v1/tasks" \
  -H 'content-type: application/json' -H "authorization: Bearer ${TOKEN}" \
  -d '{"title":"with token"}')"
if [ "$status" != "201" ]; then
  echo "a write with the token should succeed, got ${status}" >&2
  exit 1
fi
echo "a write with the token succeeds (201)"

read_status="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/api/v1/tasks")"
[ "$read_status" = "200" ] || { echo "reads should stay open, got ${read_status}" >&2; exit 1; }
echo "reads stay open (200)"

echo "== what is in git"
if grep -rl "$TOKEN" --exclude-dir=.git . >/dev/null 2>&1; then
  echo "the token appears in a tracked file" >&2
  exit 1
fi
echo "the token is in no file in this repository"
echo "sealed secrets drill passed"
