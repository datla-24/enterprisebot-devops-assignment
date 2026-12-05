#!/usr/bin/env bash
# One-command, idempotent setup: kind cluster "demo" + ingress-nginx + image + chart.
set -euo pipefail
cd "$(dirname "$0")"

CLUSTER=demo
NS=demo
IMAGE=demo-service:0.1.0
INGRESS_MANIFEST="https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.11.2/deploy/static/provider/kind/deploy.yaml"

for bin in docker kind kubectl helm; do
  command -v "$bin" >/dev/null || { echo "missing required tool: $bin" >&2; exit 1; }
done

echo "==> kind cluster '$CLUSTER'"
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  echo "    exists, reusing"
else
  cat <<KIND | kind create cluster --name "$CLUSTER" --config=-
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    kubeadmConfigPatches:
      - |
        kind: InitConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "ingress-ready=true"
    extraPortMappings:
      - containerPort: 80
        hostPort: 80
        protocol: TCP
      - containerPort: 443
        hostPort: 443
        protocol: TCP
KIND
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null

echo "==> ingress-nginx"
kubectl apply -f "$INGRESS_MANIFEST"
kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s
kubectl -n ingress-nginx wait --for=condition=complete job/ingress-nginx-admission-create --timeout=120s || true

echo "==> build + load image"
docker build -t "$IMAGE" service/
kind load docker-image "$IMAGE" --name "$CLUSTER"

echo "==> helm release 'demo' in namespace '$NS'"
# retry: the admission webhook can lag the controller becoming Ready
for i in 1 2 3 4 5; do
  helm upgrade --install demo chart/ -n "$NS" --create-namespace --wait --timeout 120s && break
  [ "$i" = 5 ] && { echo "helm install failed" >&2; exit 1; }
  echo "    retrying ($i)..."; sleep 5
done

echo "==> done. Verify: curl -s -H 'Host: demo.local' http://localhost/"
