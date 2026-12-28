#!/usr/bin/env bash
# Seal a secret for one cluster. The output is safe to commit: only the cluster
# that holds the matching private key can decrypt it. The plain value never
# touches a file in this repository.
#
# usage: seal-secret.sh <namespace> <name> <key=value> [<key=value> ...]
#   seal-secret.sh devops-platform task-service-secrets API_TOKEN=... > k8s/dev/task-service-secrets.sealed.yaml
#
# Needs kubectl pointed at the target cluster and kubeseal on PATH.
set -euo pipefail

NAMESPACE="${1:-}"
NAME="${2:-}"
if [ -z "$NAMESPACE" ] || [ -z "$NAME" ] || [ "$#" -lt 3 ]; then
  echo "usage: seal-secret.sh <namespace> <name> <key=value> [<key=value> ...]" >&2
  exit 2
fi
shift 2

literals=()
for pair in "$@"; do
  case "$pair" in
    *=*) literals+=("--from-literal=${pair}") ;;
    *) echo "not a key=value pair: ${pair}" >&2; exit 2 ;;
  esac
done

kubectl create secret generic "$NAME" \
  --namespace "$NAMESPACE" \
  "${literals[@]}" \
  --dry-run=client -o yaml \
  | kubeseal \
      --controller-name sealed-secrets-controller \
      --controller-namespace kube-system \
      --format yaml
