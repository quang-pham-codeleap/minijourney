#!/usr/bin/env bash
# Phase 5 checkpoint: first manual deploy from the laptop.
# Builds both images in ACR Tasks (no local Docker needed), then runs the same
# helm upgrade as CI. Requires a kubeconfig for aks-minij-dev (see README).
#
# Usage: deploy/deploy-local.sh [tag]   (default: current git SHA, or "local-<timestamp>")
set -euo pipefail

export AZURE_CONFIG_DIR="${AZURE_CONFIG_DIR:-$HOME/.azure-codeleap}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tag="${1:-$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo "local-$(date +%Y%m%d%H%M%S)")}"
outputs="$(terraform -chdir="$ROOT/infra/azure" output -json)"
out() { jq -er --arg k "$1" '.[$k].value' <<<"$outputs"; }

acr_name="$(out acr_name)"
acr_server="$(out acr_login_server)"

for component in server client; do
  echo "==> az acr build $component:$tag"
  az acr build --registry "$acr_name" \
    --image "minijourney/$component:$tag" \
    --file "$ROOT/$component/Dockerfile" \
    "$ROOT/$component"
done

echo "==> helm upgrade --install app (tag $tag)"
helm upgrade --install app "$ROOT/deploy/helm/app" \
  --namespace app \
  -f "$ROOT/deploy/helm/app/values/dev.yaml" \
  --set image.registry="$acr_server" \
  --set server.image.tag="$tag" \
  --set client.image.tag="$tag" \
  --set server.workloadIdentityClientId="$(out server_identity_client_id)" \
  --set keyVault.name="$(out key_vault_name)" \
  --set keyVault.tenantId="$(out tenant_id)" \
  --set frontDoorId="$(out frontdoor_id)" \
  --atomic --wait --timeout 5m

echo "==> Done. Check: https://$(out frontdoor_endpoint_hostname)/"
