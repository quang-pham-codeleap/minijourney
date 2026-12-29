#!/usr/bin/env bash
# Deploys everything inside the cluster from a laptop: Gateway API CRDs, Traefik, then the app.
# Builds both images with az acr build (no local Docker needed).
#
# Usage: deploy/deploy-local.sh [tag]   (default: current git SHA, or "local-<timestamp>")
set -euo pipefail

GATEWAY_API_VERSION=v1.6.1
TRAEFIK_CHART_VERSION=42.1.3

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tag="${1:-$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo "local-$(date +%Y%m%d%H%M%S)")}"
outputs="$(terraform -chdir="$ROOT/infra/azure" output -json)"
out() { jq -er --arg k "$1" '.[$k].value' <<<"$outputs"; }

acr_name="$(out acr_name)"
acr_server="$(out acr_login_server)"

echo "==> Fetching cluster credentials"
az aks get-credentials -g "$(out resource_group)" -n "$(out aks_name)" --overwrite-existing
kubelogin convert-kubeconfig -l azurecli # local accounts are disabled

for component in server client; do
  echo "==> az acr build $component:$tag"
  az acr build --registry "$acr_name" \
    --image "minijourney/$component:$tag" \
    --file "$ROOT/$component/Dockerfile" \
    "$ROOT/$component"
done

echo "==> Gateway API CRDs $GATEWAY_API_VERSION"
# The Traefik chart no longer ships these.
kubectl apply --server-side --force-conflicts \
  -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API_VERSION/standard-install.yaml"

echo "==> helm upgrade --install traefik (chart $TRAEFIK_CHART_VERSION)"
# Front Door's origin is the FQDN of this DNS label (computed in infra/azure). The tag
# replaces the default allow-Internet NSG rule: only Front Door may connect.
annotations="$(jq -cn --arg label "$(out gateway_dns_label)" '{
  "service.beta.kubernetes.io/azure-dns-label-name": $label,
  "service.beta.kubernetes.io/azure-allowed-service-tags": "AzureFrontDoor.Backend"
}')"
helm upgrade --install traefik traefik \
  --repo https://traefik.github.io/charts \
  --version "$TRAEFIK_CHART_VERSION" \
  --namespace traefik --create-namespace \
  -f "$ROOT/deploy/traefik/values.yaml" \
  --set-json "service.annotations=$annotations" \
  --atomic --wait --timeout 10m

echo "==> helm upgrade --install app (tag $tag)"
helm upgrade --install app "$ROOT/deploy/helm/app" \
  --namespace app --create-namespace \
  -f "$ROOT/deploy/helm/app/values/dev.yaml" \
  --set image.registry="$acr_server" \
  --set server.image.tag="$tag" \
  --set client.image.tag="$tag" \
  --set frontDoorId="$(out frontdoor_id)" \
  --atomic --wait --timeout 5m

echo "==> Done. Check: https://$(out frontdoor_endpoint_hostname)/"
