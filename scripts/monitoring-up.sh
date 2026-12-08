#!/usr/bin/env bash
# Start (or update) Prometheus and Grafana in the cluster kubectl points at.
# Grafana gets every dashboard in dashboards/ of this repository: the file in Git is the dashboard.
#
#   ./scripts/monitoring-up.sh
#   ./scripts/demo-forward.sh         then open http://localhost:3000 and http://localhost:9090
set -euo pipefail
cd "$(dirname "$0")/.."

echo "Cluster: $(kubectl config current-context)"

applied=$(kubectl apply -f monitoring/k8s/prometheus.yaml -f monitoring/k8s/grafana.yaml)
echo "$applied"

# The dashboards, as a ConfigMap made from the files in Git (dry run + apply = create or update).
dashboards=$(kubectl -n monitoring create configmap grafana-dashboards \
    --from-file=dashboards/ --dry-run=client -o yaml | kubectl apply -f -)
echo "$dashboards"

# A Pod reads its config files when it starts: restart the ones whose config changed.
if grep -q "prometheus-config configured" <<<"$applied"; then
    kubectl -n monitoring rollout restart deployment/prometheus
fi
if grep -q "grafana-provisioning configured" <<<"$applied" \
        || grep -q "grafana-dashboards configured" <<<"$dashboards"; then
    kubectl -n monitoring rollout restart deployment/grafana
fi

kubectl -n monitoring rollout status deployment/prometheus --timeout=180s
kubectl -n monitoring rollout status deployment/grafana --timeout=180s

echo
echo "Ready. Run ./scripts/demo-forward.sh, then open:"
echo "  Grafana     http://localhost:3000   (dashboard: Notes - RED)"
echo "  Prometheus  http://localhost:9090   (Status -> Target health: job \"app\", one target per Pod)"
