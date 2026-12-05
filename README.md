# Enterprise Bot DevOps take-home

## Run and verify

Requires Docker, kind, kubectl, helm. Ports 80/443 must be free on the host.

```bash
./setup.sh        # idempotent; safe to run twice
curl -s -H 'Host: demo.local' http://localhost/          # {"app":"demo","version":"0.1.0","pod":"..."}
curl -s -H 'Host: demo.local' -o /dev/null -w '%{http_code}\n' http://localhost/healthz   # 200
kubectl -n demo get pods,svc,ingress
helm -n demo test demo 2>/dev/null || true
```

Change config at runtime:
```bash
kubectl -n demo patch configmap demo --type merge -p '{"data":{"APP_NAME":"changed"}}'
# the app re-reads the mounted ConfigMap file on each request; kubelet syncs it within ~60s
curl -s -H 'Host: demo.local' http://localhost/
```
Chart overrides: `helm template demo chart --set replicaCount=3 --set config.appName=foo`.

Lab (Part 4): `cd lab && ./scenario.sh up && ./scenario.sh verify`.

## Design notes

- **Service:** Python stdlib only (no dependencies to patch). `APP_NAME`/`VERSION` are env vars. Because env vars cannot change in a running process, the ConfigMap is also mounted as files and the app prefers the file, falling back to the env var. A patched ConfigMap therefore shows up without a restart; a `checksum/config` annotation also rolls pods on `helm upgrade`.
- **Image:** multi-stage, `python:3.12.7-slim-bookworm` pinned, UID 10001, read-only root filesystem, all capabilities dropped.
- **Resources:** requests 50m CPU / 64Mi, limits 200m CPU / 128Mi. A stdlib Python HTTP server idles at roughly 15–25Mi, so 64Mi request leaves headroom and 128Mi limit protects the node from leaks. CPU is tiny because the service does no work; the 200m limit allows startup bursts. **These are estimates, not measured under load.**

## What I deliberately skipped (and the risk)

- No TLS on the ingress: traffic is plaintext. Fine locally, not for production.
- No HPA/PDB/NetworkPolicy: a node drain can take both replicas down; no network isolation.
- No automated tests for the service; no image signing. Regressions would be caught only by CI lint/scan.
- `setup.sh` assumes ports 80/443 are free and that an existing `demo` cluster was created with the same port mappings.
- ingress-nginx is installed from a pinned upstream manifest at runtime, so setup needs internet access.

## Production-readiness changes

TLS via cert-manager, HPA + PDB + topology spread, NetworkPolicies, resource sizes from real metrics, structured logging and Prometheus metrics, image digest pinning and signing, a registry instead of `kind load`, and Gateway API instead of ingress-nginx (see ANSWERS.md).

## Part 4

See `lab/FINDINGS.md` and `lab/part4-session.log`.

## How I used AI

> EDIT THIS before submitting so it is true for you.

I used Claude to draft the service, Dockerfile, Helm chart, `setup.sh`, CI workflow and a first draft of ANSWERS.md. <what I ran/verified myself and what I had to correct>. For Part 4 I did the investigation myself on my own cluster; <describe any AI help>.
