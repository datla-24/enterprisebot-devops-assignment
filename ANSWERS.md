# ANSWERS

## Q1 — Migrating ~40 Ingresses from ingress-nginx to Gateway API, zero downtime

**Approach: run both side by side, move traffic gradually, remove the old stack last.**

1. **Inventory first.** Export all 40 Ingresses and list every `nginx.ingress.kubernetes.io/*` annotation in use (rewrites, auth, body size, timeouts, snippets, canary, session affinity). Annotations are where migrations break.
2. **Pick a Gateway API implementation** (Envoy Gateway, Cilium, etc.) and confirm it supports the features found in step 1. Install it next to ingress-nginx with its own LoadBalancer IP. Install the Gateway API CRDs at a pinned version.
3. **Translate** Ingress to Gateway/HTTPRoute (tooling such as ingress2gateway for a first draft, then review by hand). TLS secrets, ReferenceGrants for cross-namespace backends, and policy CRDs (timeouts, body size, auth) need manual work. Configuration snippets have no equivalent and must be redesigned.
4. **Test without live traffic.** Hit the new Gateway directly with `curl --resolve` / Host headers and compare status codes, headers, redirects and latency against the old path, route by route.
5. **Shift traffic with DNS, low TTL set days ahead.** Start with internal/low-risk hosts, then weighted DNS (1% → 10% → 50% → 100%) for the rest. Rollback is a DNS change while ingress-nginx is still running.
6. **Keep ingress-nginx for a full traffic cycle** (including month-end jobs, cron clients), then remove it.

**What I expect to break:** annotation behaviours with no direct equivalent (rewrites, regex paths, auth-url, snippets), default timeout/buffer/body-size differences, client IP preservation and `X-Forwarded-*` handling, cert issuance (cert-manager Gateway support), clients that cached DNS or pin IPs, and monitoring/alerts keyed on nginx metrics.

**Order of risk:** low-traffic, stateless, well-understood hosts first; anything with websockets, uploads or custom auth last.
