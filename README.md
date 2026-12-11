# Notes service

INF 345 semester project. A small HTTP API for keeping short text notes, delivered
from a commit to a Kubernetes cluster by CI, GHCR and Argo CD, and measured with
Prometheus and Grafana.

## What it does

A notes API written in Python with FastAPI and served by uvicorn. Notes are kept in
memory, so they disappear when the service stops. Interactive API docs are at `/docs`.

| Method   | Path          | What it does                              |
|----------|---------------|-------------------------------------------|
| `GET`    | `/`           | Service name, greeting from the ConfigMap |
| `GET`    | `/healthz`    | Health check: `200 {"status": "ok"}`      |
| `GET`    | `/notes`      | All notes                                 |
| `POST`   | `/notes`      | Create a note, body `{"text": "..."}`     |
| `GET`    | `/notes/<id>` | One note, or `404`                        |
| `DELETE` | `/notes/<id>` | Delete a note (`204`), or `404`           |
| `GET`    | `/metrics`    | Prometheus metrics                        |

An empty `text` is rejected with `422`. The port comes from `$PORT` (default `8080`),
never hardcoded, so Docker or Kubernetes can choose it.

## How a change reaches users

```
1. commit on a branch, pull request into main
2. CI: tests -> build -> smoke test (/healthz) -> Trivy scan
3. merge into main -> CI publishes ghcr.io/duyumori/inf345-week3-notes:<commit SHA>
4. a commit pins that SHA in k8s/deployment.yaml -> merge into main
5. Argo CD sees main changed -> syncs k8s/ -> rolling update -> new Pods
6. Prometheus scrapes every Pod -> Grafana dashboard "Notes - RED"
```

- Images are published **only on a push to `main`** and **only after the tests pass**
  (`needs: test`). A pull request never publishes.
- Every image is built for `linux/amd64` and `linux/arm64`: the same tag runs on CI
  runners and on an Apple-silicon laptop.
- `k8s/` always names an image by its **full commit SHA**, never `latest`.

---

## Step 1. Run it on your laptop

Requires Python 3.9+. The first run creates `.venv/` and installs the dependencies.

```bash
./scripts/run.sh                 # listens on port 8080
PORT=9000 ./scripts/run.sh       # or any other port
```

In another terminal:

```bash
curl localhost:8080/healthz
curl -X POST localhost:8080/notes -H 'Content-Type: application/json' -d '{"text": "buy milk"}'
curl localhost:8080/notes
curl localhost:8080/notes/1
curl -X DELETE localhost:8080/notes/1
curl localhost:8080/metrics
```

## Step 2. Run the tests

```bash
./scripts/test.sh
```

Exits `0` only when every test passes, and ends with one line `TESTS: <passed>/<total>`.
CI runs the same script on every push and pull request.

## Step 3. Start the cluster (once)

Requires Docker, `kind` and `kubectl`.

```bash
kind create cluster                       # skip if `kind get clusters` already shows "kind"
kubectl get nodes                         # kind-control-plane   Ready
```

Install Argo CD (Week 10), checksum checked:

```bash
kubectl create namespace argocd
curl -fsSLO https://raw.githubusercontent.com/argoproj/argo-cd/v3.5.3/manifests/install.yaml
echo "7efe2d6bbc03f63623640f1e4198f16c84009d510fb810ef71e56df1b7614ba9  install.yaml" | shasum -a 256 -c -
kubectl apply -n argocd --server-side --force-conflicts -f install.yaml
kubectl -n argocd rollout status deployment/argocd-server
```

Create the secret the app reads. It lives only in the cluster, never in Git:

```bash
kubectl create secret generic app-secret --from-literal=API_KEY="$(openssl rand -hex 16)"
```

## Step 4. Deploy with Argo CD

```bash
kubectl apply -f argocd/application.yaml
kubectl -n argocd get application notes       # wait for: Synced   Healthy
kubectl get pods -l app=notes                 # 2 Pods, 1/1 Running
```

From now on **nobody runs `kubectl apply` for the app**. Argo CD watches `main` and
deploys `k8s/` into the `default` namespace:

- `selfHeal: true` - a change made by hand in the cluster (replicas, a deleted Service)
  is put back to what Git says.
- `prune: true` - an object removed from `k8s/` is removed from the cluster.

To see a push at once instead of within 3 minutes:

```bash
kubectl -n argocd annotate application notes argocd.argoproj.io/refresh=normal --overwrite
```

## Step 5. Release a new version

1. Merge your change into `main`; wait for the green **CI** run on that commit.
2. Check the image exists: the package page on GitHub shows the tag = that commit's full SHA.
3. On a new branch, put that SHA in `k8s/deployment.yaml`:
   ```yaml
   image: ghcr.io/duyumori/inf345-week3-notes:<full 40-character SHA>
   ```
4. Open a pull request, merge it into `main`.
5. Watch Argo CD roll it out:
   ```bash
   kubectl -n argocd get application notes
   kubectl rollout status deployment notes
   kubectl get deployment notes -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
   ```

To change a setting: edit `k8s/configmap.yaml` **and** bump the `config-revision`
annotation in `k8s/deployment.yaml` in the same commit. Env values are read when a
container starts; the new annotation changes the Pod template, so new Pods start
with the new value.

## Step 6. Roll back

Argo CD deploys what is on `main`, so a rollback is a commit that undoes the release:

```bash
git switch main
git pull --ff-only
git log --oneline -- k8s/deployment.yaml      # find the commit that changed the image
git revert <that-commit-sha>                  # a merge commit: git revert -m 1 <merge-sha>
git push origin main
kubectl -n argocd annotate application notes argocd.argoproj.io/refresh=normal --overwrite
kubectl get deployment notes -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

Wait for `Synced` and `Healthy` and check the image is the previous SHA.
**Do not use `kubectl rollout undo`**: Git still declares the bad version, so self-heal
would put it back.

## Step 7. Monitoring

```bash
./scripts/monitoring-up.sh       # Prometheus and Grafana in namespace "monitoring"
./scripts/demo-forward.sh        # opens everything on localhost; Ctrl+C stops it
```

| Page | Address |
|---|---|
| The app (through its Service) | http://localhost:8000 |
| Grafana, dashboard "Notes - RED" | http://localhost:3000 |
| Prometheus, Status -> Target health | http://localhost:9090 |
| Argo CD (user `admin`) | https://localhost:8443 |

Argo CD password:
`kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo`

How it works:

- The app exports `http_requests_total{method, route, code}` (a counter) and
  `http_request_duration_seconds{method, route}` (a histogram). `route` is the route
  template (`/notes/{note_id}`), never the raw URL, so the number of series stays fixed.
- The Pod template carries `prometheus.io/scrape`, `prometheus.io/port` and
  `prometheus.io/path`. Prometheus finds the Pods through the Kubernetes API (a
  read-only Role in `default`) and scrapes each Pod every 5 seconds.
- Grafana loads the dashboard from `dashboards/notes.json`: the file in Git is the dashboard.

| Panel | Answers |
|---|---|
| Requests per second, by route | how much traffic, and where |
| Errors: share of 5xx answers | how many answers fail |
| Latency p95 | how slow the slowest 5% of requests are |
| Copies up | how many Pods answered the last scrape; 0 = DOWN (about 10 s after the app stops) |

Without a cluster, the same stack runs in Docker Compose:

```bash
docker compose -f monitoring/compose.yaml up -d --build     # app :8080, Prometheus :9090, Grafana :3000
```

## Step 8. Infrastructure as code

`infra/` describes the service as a Docker container with Terraform: the image pinned
by SHA, a network, and the container.

```bash
cd infra
terraform init
terraform plan                       # what would change
terraform apply                      # http://localhost:8080/healthz
terraform plan -var host_port=8081   # change one value: the container must be replaced
terraform destroy
```

State stays on the machine: `*.tfstate` is in `.gitignore` and never committed.

`ansible/site.yml` prepares a machine for the service. Run it twice: the second run
must report `changed=0`.

```bash
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

---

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
infra/                    Terraform: the service as a Docker container
ansible/                  Ansible: prepare a machine for the service
monitoring/               Prometheus and Grafana: compose stack and in-cluster manifests
dashboards/notes.json     the Grafana dashboard, as code
.github/workflows/        CI, and the official milestone checks on pull requests
```
