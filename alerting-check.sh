#!/usr/bin/env bash
# Prove the alerting path end to end: a rule fires in Prometheus, Alertmanager
# receives it, and the webhook receiver gets it. Each step is a different process,
# so checking only the rule would prove a third of the story.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-alerting-check}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
APP_PORT=18085
PROM_PORT=19091
AM_PORT=19093
SINK_PORT=18086
IMAGE="devops-platform-30:0.1.0"

cleanup() {
  for pid in ${APP_PF:-} ${PROM_PF:-} ${AM_PF:-} ${SINK_PF:-}; do
    kill "$pid" 2>/dev/null || true
  done
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== the service"
kubectl kustomize k8s/dev > /tmp/alerting-app.yaml
kubectl apply -f /tmp/alerting-app.yaml
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s

echo "== the monitoring stack"
kubectl kustomize monitoring > /tmp/alerting-stack.yaml
kubectl apply -f /tmp/alerting-stack.yaml
for d in dev-prometheus dev-alertmanager dev-alert-sink; do
  kubectl -n "$NAMESPACE" rollout status "deployment/$d" --timeout=180s
done

kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${APP_PORT}:80" >/tmp/alerting-app-pf.log 2>&1 &
APP_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/dev-prometheus "${PROM_PORT}:9090" >/tmp/alerting-prom-pf.log 2>&1 &
PROM_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/dev-alertmanager "${AM_PORT}:9093" >/tmp/alerting-am-pf.log 2>&1 &
AM_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/dev-alert-sink "${SINK_PORT}:8080" >/tmp/alerting-sink-pf.log 2>&1 &
SINK_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${PROM_PORT}/-/ready" >/dev/null 2>&1 \
     && curl -sf -m 2 "http://127.0.0.1:${AM_PORT}/-/ready" >/dev/null 2>&1 \
     && curl -sf -m 2 "http://127.0.0.1:${SINK_PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

echo "== the rules are loaded"
rules="$(curl -sf "http://127.0.0.1:${PROM_PORT}/api/v1/rules" | jq -r '[.data.groups[].rules[] | select(.type=="alerting") | .name] | join(",")')"
echo "alerting rules: ${rules}"
case "$rules" in
  *TaskServiceDown*) ;;
  *) echo "the TaskServiceDown rule is not loaded" >&2; exit 1;;
esac

echo "== make the target disappear so the rule has something to fire on"
kubectl -n "$NAMESPACE" scale "deployment/$DEPLOYMENT" --replicas=0 >/dev/null

echo "== wait for Prometheus to report the alert firing"
firing=0
for _ in $(seq 1 40); do
  state="$(curl -sf "http://127.0.0.1:${PROM_PORT}/api/v1/alerts" \
    | jq -r '[.data.alerts[] | select(.labels.alertname=="TaskServiceDown") | .state] | first // "none"')"
  if [ "$state" = "firing" ]; then firing=1; break; fi
  sleep 5
done
[ "$firing" = 1 ] || { echo "TaskServiceDown never reached firing in Prometheus" >&2; exit 1; }
echo "Prometheus has it firing"

echo "== wait for Alertmanager to receive it"
delivered=0
for _ in $(seq 1 24); do
  count="$(curl -sf "http://127.0.0.1:${AM_PORT}/api/v2/alerts" \
    | jq -r '[.[] | select(.labels.alertname=="TaskServiceDown")] | length')"
  if [ "${count:-0}" -ge 1 ]; then delivered=1; break; fi
  sleep 5
done
[ "$delivered" = 1 ] || { echo "Alertmanager never received TaskServiceDown" >&2; exit 1; }
echo "Alertmanager received it"

echo "== wait for the webhook receiver to get it"
received=0
for _ in $(seq 1 24); do
  count="$(curl -sf "http://127.0.0.1:${SINK_PORT}/alerts" | jq -r '.count // 0')"
  if [ "${count:-0}" -ge 1 ]; then received=1; break; fi
  sleep 5
done
[ "$received" = 1 ] || { echo "the webhook receiver never got the alert" >&2; exit 1; }

echo "== what the receiver recorded"
curl -sf "http://127.0.0.1:${SINK_PORT}/alerts" | jq -c '.items[] | {alertname: .labels.alertname, severity: .labels.severity, status}'

echo "== put the service back"
kubectl -n "$NAMESPACE" scale "deployment/$DEPLOYMENT" --replicas=1 >/dev/null
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s
echo "alerting check passed"
