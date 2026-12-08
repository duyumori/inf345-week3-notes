# Notes service

INF 345 semester project. A small HTTP API for keeping short text notes.

## What it does

A notes API written in Python with FastAPI and served by uvicorn. Notes are
kept in memory, so they disappear when the service stops. Interactive API docs
are at `/docs`.

| Method   | Path          | What it does                              |
|----------|---------------|-------------------------------------------|
| `GET`    | `/`           | Service name and link to the docs         |
| `GET`    | `/healthz`    | Health check: `200 {"status": "ok"}`      |
| `GET`    | `/notes`      | All notes                                 |
| `POST`   | `/notes`      | Create a note, body `{"text": "..."}`     |
| `GET`    | `/notes/<id>` | One note, or `404`                        |
| `DELETE` | `/notes/<id>` | Delete a note (`204`), or `404`           |
| `GET`    | `/metrics`    | Prometheus metrics (see Monitoring)       |

An empty `text` is rejected with `422`.

## How to run it

Requires Python 3.9 or newer. The first run creates `.venv/` and installs the
dependencies from `requirements.txt` and `requirements-dev.txt`; later runs reuse it.

```bash
./scripts/run.sh                 # listens on port 8080
PORT=9000 ./scripts/run.sh       # listens on port 9000
```

### Port

The service listens on the port given in the `PORT` environment variable and
defaults to `8080` when it is not set. The port is never hardcoded, so Docker,
Kubernetes or any platform can choose it.

Try it:

```bash
curl localhost:8080/healthz
curl -X POST localhost:8080/notes -H 'Content-Type: application/json' -d '{"text": "buy milk"}'
curl localhost:8080/notes
curl localhost:8080/notes/1
curl -X DELETE localhost:8080/notes/1
```

## How to test it

```bash
./scripts/test.sh
```

The tests in `tests/` use pytest and FastAPI's `TestClient` to call the real
application. The script exits `0` only when every test passes and always ends with
one line in the form `TESTS: <passed>/<total>`.

## How a change reaches users

```
commit -> CI (tests, build, smoke test, scan) -> image in GHCR, tagged with the commit SHA
       -> pull request that pins that SHA in k8s/deployment.yaml -> merge into main
       -> Argo CD syncs k8s/ -> new Pods (rolling update) -> Prometheus scrapes them -> Grafana
```

The `CI` workflow runs on every push and pull request. Images are published only on a
push to `main` and only after the tests pass (`needs: test`), for `linux/amd64` and
`linux/arm64`, so the same tag runs on CI runners and on an Apple-silicon laptop.
A pull request never publishes an image.

## Layout

```
app/main.py               the FastAPI application
app/metrics.py            /metrics: request counter and duration histogram, JSON logs
tests/test_api.py         tests against the application
scripts/run.sh            starts the service with uvicorn
scripts/test.sh           runs the tests
scripts/_venv.sh          creates .venv and installs dependencies
scripts/monitoring-up.sh  Prometheus and Grafana in the cluster
scripts/demo-forward.sh   opens the app, Prometheus, Grafana and Argo CD on localhost
Dockerfile                the image: non-root user, pinned base image
k8s/                      Deployment, Service and ConfigMap - what Argo CD deploys
argocd/application.yaml   the Argo CD Application that watches k8s/ on main
infra/                    Terraform: the service as a Docker container (Week 11)
ansible/                  Ansible: prepare a machine for the service (Week 11)
monitoring/               Prometheus and Grafana: compose stack and in-cluster manifests
dashboards/notes.json     the Grafana dashboard, as code
.github/workflows/        CI, and the official milestone checks on pull requests
```

## GitOps deployment (M5)

Argo CD watches `main` in this repository and deploys the manifests from `k8s/`
into the `default` namespace. Its Application is `notes` in namespace `argocd`.
CI tests, builds, scans and publishes images; Argo CD deploys them. Images in
`k8s/deployment.yaml` are pinned to full commit SHAs from successful CI runs.

Create `app-secret` with the `API_KEY` key separately in the cluster; never put
its value or a Secret manifest in Git. With Argo CD installed, register the app:

```bash
kubectl apply -f argocd/application.yaml
kubectl -n argocd get application notes
```

`selfHeal: true` restores manual changes (including replica count and a deleted
Service). `prune: true` removes managed resources removed from Git. The desired
replica count is 2. To release an image, change its SHA in `k8s/deployment.yaml`,
open a pull request, and merge it into `main`.

The `M5 check` pull-request workflow runs the official static and live marker
in a disposable kind cluster, including sync, self-heal and pruning checks.

## Rollback

Argo CD deploys what is on the `main` branch, from the `k8s` folder.
To roll back, undo the commit that deployed the bad version with a new commit:

```bash
git switch main
git pull --ff-only
git log --oneline -- k8s/deployment.yaml
git revert <image-bump-commit-sha>
git push origin main
```

Replace `<image-bump-commit-sha>` with the commit that changed the image. For a
merge commit, use `git revert -m 1 <merge-commit-sha>` instead; for a squash merge,
use ordinary `git revert`. If main requires pull requests, push the revert on a
new branch and merge its pull request.

Argo CD deploys the previous version within three minutes. To request a refresh
and inspect the result:

```bash
kubectl -n argocd annotate application notes argocd.argoproj.io/refresh=normal --overwrite
kubectl -n argocd get application notes
kubectl get deployment notes -o jsonpath='{.spec.template.spec.containers[0].image}'
```

Wait for the Application to report `Synced` and `Healthy`, and check the image
SHA is the previous version. Do not use `kubectl rollout undo`: self-heal would
put the bad version back because Git still declares it.

## Monitoring

The app serves Prometheus metrics at `GET /metrics`:

- `http_requests_total{method, route, code}` - a counter of answered requests
- `http_request_duration_seconds{method, route}` - a histogram of answer times

`route` is the route template (`/notes/{note_id}`), never the raw URL, so the number of
time series stays fixed whatever paths clients ask for. Unknown paths count as
`unmatched`. Each request is also logged as one JSON line on stdout.

The dashboard `dashboards/notes.json` (Notes - RED) has four panels:

| Panel | Query answers |
|---|---|
| Requests per second, by route | how much traffic, and where (rate of the counter) |
| Errors: share of 5xx answers | how many answers fail |
| Latency p95 | how slow the slowest 5% are (`histogram_quantile` of the histogram) |
| Copies up | how many Pods answered the last scrape; 0 = DOWN |

### In the cluster

The Pod template in `k8s/deployment.yaml` carries `prometheus.io/scrape`, `port` and
`path` annotations. Prometheus in the `monitoring` namespace discovers the Pods of
`default` through the Kubernetes API (a read-only Role, nothing cluster-wide) and
scrapes each Pod every 5 seconds. Grafana loads the dashboard from `dashboards/`.

```bash
./scripts/monitoring-up.sh       # apply monitoring/k8s/, load dashboards/ into Grafana
./scripts/demo-forward.sh        # Ctrl+C stops it
```

Then open the app at http://localhost:8000, Grafana at http://localhost:3000 and
Prometheus at http://localhost:9090
(Status -> Target health: job `app`, one target per Pod). When the app stops,
Copies up shows DOWN within about 10 seconds.

### On a laptop, without a cluster

```bash
docker compose -f monitoring/compose.yaml up -d --build
```

The app on http://localhost:8080, Prometheus on :9090, Grafana on :3000, all bound to
127.0.0.1. Add `--profile logs` for Loki and Alloy (container logs in Grafana).

## Infrastructure as code

`infra/` describes the service as a Docker container with Terraform (provider
`kreuzwerker/docker`): the image pinned by SHA, a network, and the container.

```bash
cd infra
terraform init
terraform plan                       # read what would change
terraform apply
terraform plan -var host_port=8081   # change one value and read the plan
terraform destroy
```

State stays on the machine (`*.tfstate` is in `.gitignore` and never committed).
`ansible/site.yml` prepares a machine for the service; a second run reports `changed=0`:

```bash
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```
