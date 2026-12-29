#!/usr/bin/env bash
# Brings the dev stack to what the code describes, from a laptop. Each step converges, so a re-run on a
# live stack changes only what the code changed. The counterpart of destroy.sh.
#   1. bootstrap.sh             state storage, Microsoft.Cdn, your blob access
#   2. terraform apply          infra/azure: resource group, AKS, ACR, Front Door, GitHub identity
#   3. deploy-local.sh          in the cluster: Gateway API CRDs, Traefik, the app
#   4. set-github-vars.sh       variables the image build workflow reads
#   5. smoke.sh                 once Front Door serves the app (a new endpoint can take 5-15 min)
#
# Usage: infra/scripts/up.sh [-y]    (-y: apply the Terraform plan without asking)
set -euo pipefail

INFRA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(dirname "$INFRA")"
log() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

approve=""
[[ "${1:-}" == "-y" ]] && approve="-auto-approve"

log "1/5 Bootstrap"
"$INFRA/bootstrap.sh"

log "2/5 terraform apply infra/azure"
terraform -chdir="$INFRA/azure" init -input=false -backend-config=../backends/dev.json >/dev/null
terraform -chdir="$INFRA/azure" apply -var-file=vars/dev.tfvars $approve

log "3/5 Deploy into the cluster"
"$ROOT/deploy/deploy-local.sh"

log "4/5 GitHub variables"
"$INFRA/scripts/set-github-vars.sh"

log "5/5 Smoke checks"
fd="https://$(terraform -chdir="$INFRA/azure" output -raw frontdoor_endpoint_hostname)"
for _ in $(seq 1 40); do
  [[ "$(curl -s -o /dev/null -w '%{http_code}' "$fd/api/hello")" == "200" ]] && break
  echo "    Front Door not serving $fd yet, retrying in 30s"
  sleep 30
done
"$INFRA/scripts/smoke.sh" || die "Smoke checks failed. Fix the cause and re-run infra/scripts/up.sh; finished steps are no-ops."
