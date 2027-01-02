#!/usr/bin/env bash
# Check that the JSON logs leave the pod and can be queried back out of Loki.
# The interesting failure is not "Loki started", it is "the pipeline runs but no
# lines arrive", which looks identical from a pod listing.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-logs-check}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
APP_PORT=18088
LOKI_PORT=19100
IMAGE="devops-platform-30:0.1.0"

cleanup() {
  for pid in ${APP_PF:-} ${LOKI_PF:-} ${PT_PF:-}; do kill "$pid" 2>/dev/null || true; done
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== the service and the monitoring stack"
kubectl kustomize k8s/dev > /tmp/logs-app.yaml
kubectl apply -f /tmp/logs-app.yaml
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s
kubectl kustomize monitoring > /tmp/logs-stack.yaml
kubectl apply -f /tmp/logs-stack.yaml
for d in dev-loki dev-grafana; do
  kubectl -n "$NAMESPACE" rollout status "deployment/$d" --timeout=240s
done
# promtail sits in its own namespace: the app namespace enforces the restricted
# pod security profile, which rejects the hostPath it needs to read node logs.
kubectl kustomize logging > /tmp/logs-shipper.yaml
kubectl apply -f /tmp/logs-shipper.yaml
kubectl -n devops-logging rollout status daemonset/dev-promtail --timeout=180s

kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${APP_PORT}:80" >/tmp/logs-app-pf.log 2>&1 &
APP_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/dev-loki "${LOKI_PORT}:3100" >/tmp/logs-loki-pf.log 2>&1 &
LOKI_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${LOKI_PORT}/ready" >/dev/null 2>&1 \
     && curl -sf -m 2 "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

echo "== traffic, so there is something to log"
for _ in $(seq 1 10); do
  curl -sf "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null
  curl -sf -X POST "http://127.0.0.1:${APP_PORT}/api/v1/tasks" \
    -H 'content-type: application/json' -d '{"title":"logs check"}' >/dev/null
done

echo "== wait for the lines to arrive in Loki"
lines=0
for _ in $(seq 1 40); do
  body="$(curl -s -G "http://127.0.0.1:${LOKI_PORT}/loki/api/v1/query_range" \
    --data-urlencode 'query={app="task-service"}' \
    --data-urlencode 'limit=200' \
    --data-urlencode "start=$(( ($(date +%s) - 900) * 1000000000 ))" \
    --data-urlencode "end=$(( $(date +%s) * 1000000000 ))")"
  lines="$(echo "$body" | jq -r '[.data.result[].values[]] | length' 2>/dev/null || echo 0)"
  if [ "${lines:-0}" -ge 1 ]; then break; fi
  sleep 5
done
if [ "${lines:-0}" -lt 1 ]; then
  echo "no log lines for app=task-service arrived in Loki" >&2
  echo "== what Loki does hold" >&2
  curl -s "http://127.0.0.1:${LOKI_PORT}/loki/api/v1/labels" >&2 || true
  echo >&2
  curl -s "http://127.0.0.1:${LOKI_PORT}/loki/api/v1/label/app/values" >&2 || true
  echo >&2
  curl -s -G "http://127.0.0.1:${LOKI_PORT}/loki/api/v1/query_range" \
    --data-urlencode 'query={namespace="devops-platform"}' --data-urlencode 'limit=5' \
    --data-urlencode "start=$(( ($(date +%s) - 900) * 1000000000 ))" \
    --data-urlencode "end=$(( $(date +%s) * 1000000000 ))" >&2 || true
  echo >&2
  echo "== promtail pods and labels" >&2
  kubectl -n devops-logging get pods -o wide >&2 || true
  kubectl -n devops-platform get pods --show-labels >&2 || true
  echo "== promtail discovery: targets and counters" >&2
  ptpod="$(kubectl -n devops-logging get pods -l app.kubernetes.io/name=promtail -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [ -n "${ptpod:-}" ]; then
    kubectl -n devops-logging port-forward "pod/${ptpod}" 19080:9080 >/tmp/logs-pt-pf.log 2>&1 &
    PT_PF=$!
    sleep 3
    echo "-- targets discovered" >&2
    curl -s "http://127.0.0.1:19080/targets" | grep -oE 'job-[a-z-]+ \([0-9]+/[0-9]+ ready\)' >&2 || true
    echo >&2
    echo "-- counters" >&2
    curl -s "http://127.0.0.1:19080/metrics" | grep -E '^promtail_(targets_active|sent_entries_total|dropped_entries_total|request_duration_seconds_count)' >&2 || true
    kill "$PT_PF" 2>/dev/null || true
  fi
  echo "== promtail log (full)" >&2
  kubectl -n devops-logging logs daemonset/dev-promtail --tail=200 >&2 || true
  echo "== loki log (tail)" >&2
  kubectl -n "$NAMESPACE" logs deployment/dev-loki --tail=40 >&2 || true
  exit 1
fi
echo "log lines in Loki: ${lines}"

echo "== the lines are the JSON the service writes"
sample="$(echo "$body" | jq -r '.data.result[].values[0][1]' | head -1)"
echo "sample: ${sample:0:200}"
echo "$sample" | grep -q '"msg"' || { echo "the log line does not look like the service JSON log" >&2; exit 1; }

echo "== labels the query surface relies on"
echo "$body" | jq -c '.data.result[0].stream'

echo "logs check passed"
