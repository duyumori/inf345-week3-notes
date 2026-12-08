#!/usr/bin/env bash
# Open every page of the system on this laptop, through kubectl port-forward. Ctrl+C stops them all.
#
#   http://localhost:8000/healthz   my app, through its Service "notes" (8080 is left to infra/)
#   http://localhost:9090           Prometheus
#   http://localhost:3000           Grafana
#   https://localhost:8443          Argo CD  (user admin; password: see below)
#
# Argo CD's first admin password:
#   kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
#
# A forward to a Service picks one Pod and stays on it. If that Pod goes (a rollout, a deleted
# Service), the forward stops: run this script again.
set -uo pipefail

pids=()
forward() {  # namespace, target, ports
    kubectl -n "$1" port-forward --address 127.0.0.1 "$2" "$3" >/dev/null 2>&1 &
    pids+=($!)
    echo "  $1/$2 -> 127.0.0.1:${3%%:*}"
}
trap 'kill "${pids[@]}" 2>/dev/null; exit 0' INT TERM

echo "Forwarding (Ctrl+C to stop):"
forward default service/notes 8000:80
forward monitoring service/prometheus 9090:9090
forward monitoring service/grafana 3000:3000
forward argocd service/argocd-server 8443:443
wait
