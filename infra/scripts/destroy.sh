#!/usr/bin/env bash
# Deletes the dev stack: the app, the in-cluster platform, and every Azure resource in rg-minij-dev
# (AKS removes its MC_ group with it). Keeps what infra/bootstrap.sh created (the state storage;
# cents a month), so README "First-time setup" steps 2-5 can recreate it.
#
# Runs as you: your az login, and the cluster-admin grant Terraform gave you when you
# applied it. Safe to re-run: with nothing deployed it does nothing.
#
# Usage: infra/scripts/destroy.sh [-y]    (-y: don't ask for confirmation)
set -euo pipefail

INFRA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
backend() { jq -er --arg k "$1" '.[$k]' "$INFRA/backends/dev.json"; }
tf() { terraform -chdir="$INFRA/$1" "${@:2}"; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(az account show --query id -o tsv)" == "$(backend subscription_id)" ]] \
  || die "az is not logged in to Playground. Run: az login"

tf azure init -input=false -backend-config=../backends/dev.json >/dev/null
tf cluster init -input=false -backend-config=../backends/dev.json >/dev/null

if ! rg="$(tf azure output -raw resource_group 2>/dev/null)"; then
  log "Nothing deployed: infra/azure has no outputs"
  exit 0
fi
aks="$(tf azure output -raw aks_name)"

if [[ "${1:-}" != "-y" ]]; then
  read -r -p "Delete everything in $rg (AKS, Front Door, registry, identities)? Type 'destroy': " answer
  [[ "$answer" == "destroy" ]] || die "Aborted"
fi

# infra/cluster talks to the Kubernetes API, so the cluster has to be running.
power="$(az aks show -g "$rg" -n "$aks" --query powerState.code -o tsv 2>/dev/null || true)"
if [[ -z "$power" ]]; then
  log "Cluster $aks not found: skipping the app and infra/cluster"
else
  if [[ "$power" != "Running" ]]; then
    log "Starting $aks (about 5 min)"
    az aks start -g "$rg" -n "$aks"
  fi
  az aks get-credentials -g "$rg" -n "$aks" --overwrite-existing
  kubelogin convert-kubeconfig -l azurecli

  if helm status app -n app >/dev/null 2>&1; then
    log "Uninstalling the app (helm release app)"
    helm uninstall app -n app --wait
  fi

  # Before infra/azure: removing Traefik's LoadBalancer Service lets AKS delete the gateway public IP
  # and its load balancer rules while the cluster still exists to do it.
  log "Destroying infra/cluster"
  tf cluster destroy -input=false -auto-approve
fi

log "Destroying infra/azure (10-15 min)"
tf azure destroy -input=false -auto-approve -var-file=vars/dev.tfvars

log "Done. Kept $(backend resource_group_name): the state storage."
echo "Recreate with README \"First-time setup\" steps 2-5 (apply both roots, deploy, set-github-vars.sh)."
