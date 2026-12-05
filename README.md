# Enterprise Bot DevOps take-home

A small Python service, a Helm chart, a one-command kind setup, a CI pipeline, and the debug lab.

## Status at a glance

| Part | What | Status |
|---|---|---|
| 1 | Service + Dockerfile (`service/`) | Done, built and run on my machine |
| 2 | Helm chart (`chart/`) | Done, deployed to kind, overrides checked |
| 3 | `setup.sh` | Done, run twice, second run exits 0 |
| 4 | Debug lab (`lab/`) | Seven defects fixed, one open (reporter). See Part 4 below and `lab/FINDINGS.md` |
| 5 | `ANSWERS.md` | Done |
| 6 | This README | Done |
| Bonus | GitHub Actions: helm lint, image build, Trivy scan | Done, green |

## How to run and verify

Needs Docker, kind, kubectl and helm. Ports 80 and 443 must be free on the host. I developed this in WSL2 (Ubuntu) with Docker Engine.

```bash
./setup.sh                      # creates kind cluster "demo", ingress-nginx, builds + loads image, installs release "demo"
./setup.sh; echo "exit: $?"     # idempotency check: second run must print "exit: 0"

curl -s -H 'Host: demo.local' http://localhost/          # {"app": "demo", "version": "0.1.0", "pod": "demo-..."}
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: demo.local' http://localhost/healthz   # 200
kubectl -n demo get pods,svc,ingress                     # 2 pods Running, ingress host demo.local
```

Run `curl` a few times: the `pod` field alternates between the two replicas.

Config changes at runtime (the ConfigMap is also mounted as files, which the app re-reads on each request):

```bash
kubectl -n demo patch configmap demo --type merge -p '{"data":{"APP_NAME":"changed"}}'
sleep 70      # kubelet syncs mounted ConfigMaps within about a minute
curl -s -H 'Host: demo.local' http://localhost/          # "app" now shows "changed"
```

Chart overrides:

```bash
helm template demo chart --set replicaCount=3 --set config.appName=foo | grep -E 'replicas:|APP_NAME'
```

Lab: `cd lab && ./scenario.sh up && ./scenario.sh verify`.

## Design notes

**Service.** Python standard library only, so there are no dependencies to patch. `APP_NAME` and `VERSION` come from environment variables. Environment variables cannot change inside a running process, so the ConfigMap is also mounted as files and the app prefers the file, then falls back to the env var. That makes a patched ConfigMap show up without a pod restart. A `checksum/config` annotation also rolls the pods on `helm upgrade`. The cost is a small extra file read per request, which is irrelevant at this scale.

**Image.** Multi-stage build, pinned `python:3.12.16-slim-trixie`, runs as UID 10001, read-only root filesystem, all capabilities dropped, `.dockerignore` included.

**Chart.** 2 replicas by default, liveness and readiness probes on `/healthz`, resource requests and limits, ConfigMap, Service, and an Ingress for `demo.local`. Nothing the harness overrides is hardcoded in templates.

**Resource requests and limits (and why).**

| | CPU | Memory |
|---|---|---|
| requests | 50m | 64Mi |
| limits | 200m | 128Mi |

The service is a standard-library HTTP server that does almost no work. I expect it to idle at roughly 15 to 25Mi of memory, so a 64Mi request leaves headroom and a 128Mi limit contains a leak without risking the node. CPU is small because the service is mostly idle; the 200m limit allows startup bursts. **These are estimates and I did not load-test them.** With real traffic I would measure usage and set requests near the p90 and limits with margin.

## CI (bonus)

`.github/workflows/ci.yml` runs `helm lint` and `helm template`, builds the image, and scans it with Trivy, failing on fixable HIGH or CRITICAL findings.

What CI taught me:
- The first scan of `python:3.12.7-slim-bookworm` reported **138** HIGH/CRITICAL findings (stale base image).
- Moving to `python:3.12.16-slim-trixie` dropped that to **7**, all in OpenSSL and zstd with fixes available.
- Adding `apt-get upgrade` in the runtime stage brought it to **0**.
- The scan runs with `ignore-unfixed: true` and `scanners: vuln`, on purpose. Unfixed CVEs cannot be acted on, and I did not need secret scanning for this exercise. Risk: unfixed vulnerabilities in the base image go unreported.
- `apt-get upgrade` makes builds less reproducible, because the same Dockerfile can produce different images on different days. In production I would rebuild on a schedule against a freshly patched, pinned base tag instead.
- Action tags can be moved. In March 2026 the `trivy-action` tags were hijacked and force-pushed. I pinned `trivy-action` to `v0.36.0`; in production I would pin actions to full commit SHAs.

## Part 4: debug lab

Evidence: `lab/part4-session.log` (a `script` recording of my investigation, dead ends included) and `lab/FINDINGS.md`.

Defects I found and confirmed from cluster output:

1. **Job rejected.** The `migrate` Job had `restartPolicy: Always`, which Jobs do not allow, so Helm aborted the install partway. Fixed to `OnFailure`.
2. **Pods stuck in `CreateContainerConfigError`.** `runAsNonRoot: true` with an image whose user is the name `nonroot`, which Kubernetes cannot verify. I read the numeric UID (65532) out of the image's `/etc/passwd` and set `runAsUser` from one value in `values.yaml`.
3. **Probes failing with connection refused.** The app listens on 8081 by default; the chart assumes 8080. Set `PORT` from `common.port` on every workload.
4. **Worker in `CrashLoopBackOff`.** It could not create `/var/cache/app` on a read-only root filesystem. I kept `readOnlyRootFilesystem: true` and mounted an `emptyDir` there.
5. **Metrics pod never created.** Its CPU limit (4) exceeded the namespace LimitRange maximum (1), so the pod was forbidden. Aligned its resources with the other services.
6. **Reporter got HTTP 403.** The RoleBinding granted the Role to the `default` ServiceAccount, not `reporter`. Rebound to `reporter` (this also removes pod-read access from every other pod using `default`).
7. **Gateway never Ready.** `BACKEND_URL` pointed at `backend.default.svc`; the backend lives in `debug-lab`. Changed to `http://backend:8080`, which follows the release namespace.

The assignment says six defects; I found seven separate fixes and explain the grouping in `lab/FINDINGS.md`. The LimitRange was also applied before its namespace existed on the first `./scenario.sh up` (an ordering race in the lab driver, not in the chart).

**Open item: the reporter.** After the RBAC fix, the reporter no longer gets a 403, but it still returns `503` from `/report` with `parse pod list: unexpected end of JSON input`, so `./scenario.sh verify` is not fully green yet (the reporter Deployment and the `/report` check fail).

What I observed and ruled out:
- RBAC is fixed: `kubectl auth can-i list pods` is `yes` for `reporter`, and the 403 stopped in the logs.
- The API itself is healthy: `kubectl get --raw /api/v1/namespaces/debug-lab/pods` returns about 45 KB of valid JSON.
- No resource problem: 0 restarts, no OOMKilled, and the environment matches the other workloads.
- The image is a single Go binary (`/eb-debug-app`); `strings` on it did not reveal a setting for this.

What I would try next: run the same request from inside the cluster as the `reporter` ServiceAccount with a TLS-capable client and compare size and status with what the app receives; diff the reporter template against its siblings; and check whether response size, a timeout or the stale ReplicaSet pods change the behaviour.

## What I deliberately skipped, and the risk

| Skipped | Risk |
|---|---|
| TLS on the Ingress | Traffic is plaintext. Fine locally, not acceptable in production. |
| HPA, PodDisruptionBudget, topology spread | A node drain can take both replicas down at once. |
| NetworkPolicies | No network isolation between pods. |
| Automated tests for the service | Regressions are caught only by lint, build and scan. |
| Image signing and SBOM | Cannot verify provenance of what runs. |
| Load testing | Resource numbers above are estimates. |
| `setup.sh` handling of port conflicts | Fails if ports 80/443 are taken, or if an existing `demo` cluster was created without the port mappings. |
| Offline support | `setup.sh` downloads the ingress-nginx manifest and images at runtime, so it needs internet access. |

## What I would change for production

TLS through cert-manager, HPA plus PDB plus topology spread, NetworkPolicies, resource sizes from real metrics, structured logging and Prometheus metrics, image digest pinning and signing, a container registry instead of `kind load`, scheduled base-image rebuilds, actions pinned to commit SHAs, and the Gateway API instead of ingress-nginx (see `ANSWERS.md`).

## How I used AI

I used **Claude** throughout, as the assignment allows. In detail:

- **Drafted by Claude:** the service (`app.py`), Dockerfile, Helm chart, `setup.sh`, the CI workflow, and a first draft of `ANSWERS.md` and this README.
- **What I ran and verified myself:** I installed WSL2, Docker, kind, kubectl and helm, ran `setup.sh` twice (second run exit code 0), curled the service through the Ingress, patched the ConfigMap and watched `GET /` follow, and rendered the chart with `--set` overrides. Every output quoted in this repo came from my own machine and cluster.
- **What I had to correct:**
  - The first push had `chart/`, `service/` and `lab/` nested inside a `repo/` folder, and `setup.sh` was not executable. I fixed the layout and the file mode.
  - CI failed on a wrong `trivy-action` tag; Claude then suggested `v0.33.1`, which turned out to be in a range of tags that had been hijacked in 2026 (and its bundled Trivy download was gone). I moved to `v0.36.0` after reading the security advisory.
  - The first scan flagged 138 vulnerabilities, which led to the base-image bump and the `apt-get upgrade` step.
  - A stray session log was created in the wrong folder; I deleted it and recorded into `lab/`.
- **Part 4:** I ran every investigation command myself and made each edit, and the log and `FINDINGS.md` reflect my own cluster. Claude suggested which commands to run and helped interpret output (for example the `runAsNonRoot` event and the 403 in the reporter log), and I confirmed each cause against cluster output before changing the chart. I could not have done it as quickly without that help, so I want to be explicit about it.
