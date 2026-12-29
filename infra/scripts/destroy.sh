#!/usr/bin/env bash
# Deletes the dev stack: every Azure resource in rg-minij-dev. Deleting the cluster also deletes its
# MC_ group, including Traefik's public IP and load balancer, so there is no in-cluster teardown
# step.
#
# Runs as you, with your az login. Safe to re-run: with nothing deployed it does nothing.
#
# Usage: infra/scripts/destroy.sh [-y]    (-y: don't ask for confirmation)
set -euo pipefail

INFRA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tf() { terraform -chdir="$INFRA/azure" "$@"; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

tf init -input=false >/dev/null

if ! rg="$(tf output -raw resource_group 2>/dev/null)"; then
  log "Nothing deployed: infra/azure has no outputs"
  exit 0
fi

if [[ "${1:-}" != "-y" ]]; then
  read -r -p "Delete everything in $rg (AKS, Front Door, registry, identities)? Type 'destroy': " answer
  [[ "$answer" == "destroy" ]] || die "Aborted"
fi

log "Destroying infra/azure (10-15 min)"
tf destroy -input=false -auto-approve -var-file=vars/dev.tfvars

log "Done. Recreate with infra/scripts/up.sh"
