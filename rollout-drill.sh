#!/usr/bin/env bash
# Rehearse a bad rollout in a throwaway cluster: ship a version that cannot come
# up, prove the rollout gate refuses to call it a success, prove the pods that
# were already serving kept serving, then roll back and prove the service is
# healthy again. The drill fails if any of those are not true.
#
# Nothing here needs a registry or a cloud account: the image is built locally
# and loaded into kind, and the bad version is a tag that does not exist.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-rollout-drill}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
CONTAINER=task-service
PORT=18082
IMAGE="devops-platform-30:0.1.0"
BAD_IMAGE="devops-platform-30:does-not-exist"

cleanup() {
  [ -n "${LOOP_PID:-}" ] && kill "$LOOP_PID" 2>/dev/null || true
  [ -n "${PF_PID:-}" ] && kill "$PF_PID" 2>/dev/null || true
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== apply k8s/dev and wait for it"
kubectl kustomize k8s/dev > /tmp/rollout-render.yaml
test -s /tmp/rollout-render.yaml || { echo "empty render from k8s/dev" >&2; exit 1; }
kubectl apply -f /tmp/rollout-render.yaml
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s

echo "== the disruption budget"
kubectl -n "$NAMESPACE" get pdb
allowed="$(kubectl -n "$NAMESPACE" get pdb -o jsonpath='{.items[0].status.disruptionsAllowed}')"
if [ "$allowed" != "0" ]; then
  echo "expected no allowed disruptions with one replica and minAvailable 1, got ${allowed}" >&2
  exit 1
fi
echo "voluntary disruption is blocked while only one pod serves"

echo "== start a request loop so downtime is measured, not assumed"
kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${PORT}:80" >/tmp/rollout-port-forward.log 2>&1 &
PF_PID=$!
for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done
(
  ok=0
  fails=0
  while true; do
    if curl -sf -m 2 "http://127.0.0.1:${PORT}/readyz" >/dev/null 2>&1; then
      ok=$((ok + 1))
    else
      fails=$((fails + 1))
    fi
    echo "${ok} ${fails}" > /tmp/rollout-loop.txt
    sleep 0.5
  done
) &
LOOP_PID=$!

echo "== break it on purpose with a tag that cannot be pulled"
kubectl -n "$NAMESPACE" set image "deployment/$DEPLOYMENT" "${CONTAINER}=${BAD_IMAGE}" >/dev/null
if kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=45s; then
  echo "the broken rollout reported success, which must not happen" >&2
  exit 1
fi
echo "the gate refused to call the broken rollout a success"

read -r ok_bad fails_bad < /tmp/rollout-loop.txt
echo "requests during the failed rollout: ${ok_bad} ok, ${fails_bad} failed"
if [ "${fails_bad}" -ne 0 ]; then
  echo "a rollout that never replaced a pod dropped ${fails_bad} requests" >&2
  exit 1
fi

ready="$(kubectl -n "$NAMESPACE" get deployment "$DEPLOYMENT" -o jsonpath='{.status.readyReplicas}')"
if [ "${ready:-0}" -lt 1 ]; then
  echo "the old pods stopped serving during the failed rollout (ready replicas: ${ready:-0})" >&2
  exit 1
fi
echo "the pods that were already serving are still ready (${ready} ready)"
kubectl -n "$NAMESPACE" get pods -l app.kubernetes.io/name=task-service -o wide

echo "== roll back"
kubectl -n "$NAMESPACE" rollout undo "deployment/$DEPLOYMENT" >/dev/null
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=120s
running="$(kubectl -n "$NAMESPACE" get deployment "$DEPLOYMENT" -o jsonpath='{.spec.template.spec.containers[0].image}')"
if [ "$running" != "$IMAGE" ]; then
  echo "after the rollback the deployment runs ${running}, expected ${IMAGE}" >&2
  exit 1
fi

echo "== stop the request loop and read the damage"
sleep 3
kill "$LOOP_PID" 2>/dev/null || true
LOOP_PID=""
read -r ok fails < /tmp/rollout-loop.txt
echo "requests overall: ${ok} ok, ${fails} failed (${fails_bad} of them during the failed rollout)"
# The failed rollout is the part that must cost nothing, and that is asserted
# above. The rollback itself replaces the one serving pod, so a connection can
# land in the gap between the old pod closing its listener and the endpoint
# being removed. That number is reported rather than asserted, and it is the
# reason the last step of this day is not the last word on graceful shutdown.

echo "== history after the drill"
kubectl -n "$NAMESPACE" rollout history "deployment/$DEPLOYMENT"
echo "rollout drill passed"
