#!/usr/bin/env bash
# Prove the metrics path end to end: the service exports them, Prometheus in the
# cluster scrapes them, and a query returns the traffic the drill generated. A
# scrape configuration that is never queried is a file, not a working setup.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-monitoring-drill}"
NAMESPACE=devops-platform
SERVICE=dev-task-service
PROM_SERVICE=dev-prometheus
APP_PORT=18084
PROM_PORT=19090
IMAGE="devops-platform-30:0.1.0"

cleanup() {
  [ -n "${APP_PF:-}" ] && kill "$APP_PF" 2>/dev/null || true
  [ -n "${PROM_PF:-}" ] && kill "$PROM_PF" 2>/dev/null || true
  [ -n "${GRAFANA_PF:-}" ] && kill "$GRAFANA_PF" 2>/dev/null || true
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== the service"
kubectl kustomize k8s/dev > /tmp/monitoring-app.yaml
kubectl apply -f /tmp/monitoring-app.yaml
kubectl -n "$NAMESPACE" rollout status deployment/dev-task-service --timeout=180s

kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${APP_PORT}:80" >/tmp/monitoring-app-pf.log 2>&1 &
APP_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

echo "== generate traffic worth scraping"
curl -sf "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null
curl -sf "http://127.0.0.1:${APP_PORT}/readyz" >/dev/null
curl -sf -X POST "http://127.0.0.1:${APP_PORT}/api/v1/tasks" \
  -H 'content-type: application/json' -d '{"title":"metrics drill"}' >/dev/null
curl -sf "http://127.0.0.1:${APP_PORT}/api/v1/tasks" >/dev/null
curl -s -o /dev/null "http://127.0.0.1:${APP_PORT}/nope" || true

echo "== the endpoint itself"
curl -sf "http://127.0.0.1:${APP_PORT}/metrics" | grep -q 'http_requests_total{' || {
  echo "the service does not expose http_requests_total" >&2
  exit 1
}

echo "== prometheus"
kubectl kustomize monitoring > /tmp/monitoring-stack.yaml
kubectl apply -f /tmp/monitoring-stack.yaml
kubectl -n "$NAMESPACE" rollout status deployment/dev-prometheus --timeout=180s

kubectl -n "$NAMESPACE" port-forward "svc/$PROM_SERVICE" "${PROM_PORT}:9090" >/tmp/monitoring-prom-pf.log 2>&1 &
PROM_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${PROM_PORT}/-/ready" >/dev/null 2>&1; then break; fi
  sleep 1
done

query() {
  curl -sf -G "http://127.0.0.1:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1"
}

echo "== wait for the target to be up"
up=0
for _ in $(seq 1 30); do
  value="$(query 'up{job="task-service"}' | jq -r '.data.result[0].value[1] // empty')"
  if [ "$value" = "1" ]; then up=1; break; fi
  sleep 3
done
if [ "$up" != "1" ]; then
  echo "prometheus never saw the task-service target as up" >&2
  query 'up' | jq -c '.data.result' >&2 || true
  exit 1
fi
echo "target up"

echo "== the traffic the drill generated is in Prometheus"
series="$(query 'http_requests_total{job="task-service"}' | jq -r '.data.result | length')"
if [ "${series:-0}" -lt 1 ]; then
  echo "no http_requests_total series came back from Prometheus" >&2
  exit 1
fi
echo "${series} request series"

created="$(query 'sum(http_requests_total{job="task-service",method="POST",status="201"})' | jq -r '.data.result[0].value[1] // "0"')"
echo "POSTs with 201: ${created}"
[ "${created%.*}" -ge 1 ] || { echo "the POST the drill made is missing from the metrics" >&2; exit 1; }

buckets="$(query 'http_request_duration_seconds_bucket{job="task-service"}' | jq -r '.data.result | length')"
echo "duration bucket series: ${buckets}"
[ "${buckets:-0}" -ge 1 ] || { echo "no latency histogram in Prometheus" >&2; exit 1; }

echo "== grafana"
kubectl -n "$NAMESPACE" rollout status deployment/dev-grafana --timeout=180s
kubectl -n "$NAMESPACE" port-forward svc/dev-grafana 13000:3000 >/tmp/monitoring-grafana-pf.log 2>&1 &
GRAFANA_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:13000/api/health" >/dev/null 2>&1; then break; fi
  sleep 1
done

health="$(curl -sf "http://127.0.0.1:13000/api/health" | jq -r '.database // empty')"
if [ "$health" != "ok" ]; then
  echo "grafana health is not ok: ${health}" >&2
  exit 1
fi
echo "grafana is up"

# Grafana's file provider rescans on its own interval, and the pod is ready
# before the first scan finishes, so the dashboard is waited for rather than
# assumed present the moment the rollout ends.
uid=""
for _ in $(seq 1 20); do
  uid="$(curl -sf "http://127.0.0.1:13000/api/search?query=task-service" | jq -r '.[0].uid // empty')"
  if [ "$uid" = "task-service-red" ]; then break; fi
  sleep 3
done
if [ "$uid" != "task-service-red" ]; then
  echo "the dashboard is not provisioned in Grafana (search returned uid '${uid}')" >&2
  echo "search body: $(curl -s "http://127.0.0.1:13000/api/search?query=task-service" | head -c 400)" >&2
  kubectl -n "$NAMESPACE" logs deployment/dev-grafana --tail=40 >&2 || true
  exit 1
fi
echo "dashboard provisioned: ${uid}"

panels="$(curl -sf "http://127.0.0.1:13000/api/dashboards/uid/${uid}" | jq -r '.dashboard.panels | length')"
echo "panels in the provisioned dashboard: ${panels}"
[ "${panels:-0}" -ge 5 ] || { echo "the provisioned dashboard is missing panels" >&2; exit 1; }

provisioned="$(curl -sf "http://127.0.0.1:13000/api/dashboards/uid/${uid}" | jq -r '.meta.provisioned')"
[ "$provisioned" = "true" ] || { echo "the dashboard is not marked provisioned" >&2; exit 1; }
echo "dashboard is provisioned from the file, not hand made"

echo "== what Prometheus knows about the target"
query 'up{job="task-service"}' | jq -c '.data.result[0].metric'
echo "monitoring drill passed"
