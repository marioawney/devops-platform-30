#!/usr/bin/env bash
# Check that the SLO rules are real: the recording rules evaluate, they produce
# the values the traffic implies, and the burn rate alerts are loaded. A rule
# with a broken expression produces no series at all, so "the file is valid YAML"
# is not the check worth having.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER="${CLUSTER:-slo-check}"
NAMESPACE=devops-platform
DEPLOYMENT=dev-task-service
SERVICE=dev-task-service
APP_PORT=18087
PROM_PORT=19092
IMAGE="devops-platform-30:0.1.0"

cleanup() {
  for pid in ${APP_PF:-} ${PROM_PF:-}; do kill "$pid" 2>/dev/null || true; done
  kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "== build and load ${IMAGE}"
docker build -t "$IMAGE" .
kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
kind create cluster --name "$CLUSTER" --wait 120s
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "== the service and the monitoring stack"
kubectl kustomize k8s/dev > /tmp/slo-app.yaml
kubectl apply -f /tmp/slo-app.yaml
kubectl -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s
kubectl kustomize monitoring > /tmp/slo-stack.yaml
kubectl apply -f /tmp/slo-stack.yaml
kubectl -n "$NAMESPACE" rollout status deployment/dev-prometheus --timeout=180s

kubectl -n "$NAMESPACE" port-forward "svc/$SERVICE" "${APP_PORT}:80" >/tmp/slo-app-pf.log 2>&1 &
APP_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/dev-prometheus "${PROM_PORT}:9090" >/tmp/slo-prom-pf.log 2>&1 &
PROM_PF=$!
for _ in $(seq 1 30); do
  if curl -sf -m 2 "http://127.0.0.1:${PROM_PORT}/-/ready" >/dev/null 2>&1 \
     && curl -sf -m 2 "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null 2>&1; then break; fi
  sleep 1
done

echo "== traffic"
for _ in $(seq 1 20); do
  curl -sf "http://127.0.0.1:${APP_PORT}/healthz" >/dev/null
  curl -sf "http://127.0.0.1:${APP_PORT}/api/v1/tasks" >/dev/null
done

echo "== the rules are loaded"
rules="$(curl -sf "http://127.0.0.1:${PROM_PORT}/api/v1/rules" | jq -r '[.data.groups[].rules[].name] | join(",")')"
for want in sli:task_service_availability:ratio5m slo:task_service_burn_rate:1h \
            slo:task_service_error_budget:remaining TaskServiceErrorBudgetFastBurn \
            TaskServiceErrorBudgetSlowBurn; do
  case ",$rules," in
    *",$want,"*) echo "loaded: $want" ;;
    *) echo "missing rule: $want" >&2; exit 1 ;;
  esac
done

query() { curl -sf -G "http://127.0.0.1:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1"; }

echo "== the recording rules evaluate"
availability=""
for _ in $(seq 1 30); do
  availability="$(query 'sli:task_service_availability:ratio5m' | jq -r '.data.result[0].value[1] // empty')"
  [ -n "$availability" ] && break
  sleep 4
done
[ -n "$availability" ] || { echo "the availability recording rule produced no series" >&2; exit 1; }
echo "availability over 5m: ${availability}"
python3 -c "
import sys
value = float('${availability}')
if value < 0.999:
    print(f'expected all requests to have succeeded, got {value}', file=sys.stderr)
    sys.exit(1)
"

burn="$(query 'slo:task_service_burn_rate:1h' | jq -r '.data.result[0].value[1] // empty')"
[ -n "$burn" ] || { echo "the burn rate recording rule produced no series" >&2; exit 1; }
echo "burn rate over 1h: ${burn}"

budget="$(query 'slo:task_service_error_budget:remaining' | jq -r '.data.result[0].value[1] // empty')"
[ -n "$budget" ] || { echo "the error budget rule produced no series" >&2; exit 1; }
echo "error budget remaining: ${budget}"
python3 -c "
import sys
value = float('${budget}')
if value < 0.99:
    print(f'expected a nearly full budget with no errors, got {value}', file=sys.stderr)
    sys.exit(1)
"

echo "slo check passed"
