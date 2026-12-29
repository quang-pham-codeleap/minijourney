#!/usr/bin/env bash
# Brings the dev stack to what the code describes, from a laptop. Each step converges, so a re-run on a
# live stack changes only what the code changed. The counterpart of destroy.sh.
# A new Front Door endpoint can take 5-15 min to serve.
#
# Usage: infra/scripts/up.sh [-y]    (-y: apply the Terraform plan without asking)
set -euo pipefail

INFRA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(dirname "$INFRA")"
log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

approve=""
[[ "${1:-}" == "-y" ]] && approve="-auto-approve"

log "1/3 terraform apply infra/azure"
terraform -chdir="$INFRA/azure" init -input=false >/dev/null
terraform -chdir="$INFRA/azure" apply -var-file=vars/dev.tfvars $approve

log "2/3 Deploy into the cluster"
"$ROOT/deploy/deploy-local.sh"

log "3/3 GitHub variables"
"$INFRA/scripts/set-github-vars.sh"
