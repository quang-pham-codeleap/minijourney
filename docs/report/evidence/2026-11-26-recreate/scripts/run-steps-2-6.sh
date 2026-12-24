#!/usr/bin/env bash
# minijourney recreate, steps 2-6 (step 1, infra/azure, was applied earlier and is only verified).
# Meant to run under `script`, so everything printed lands in the log.
set -uo pipefail
cd /Users/quangpham/Documents/pet-projects/minijourney
export AZURE_CONFIG_DIR="$HOME/.azure-codeleap"
# Unattended: no pager may wait for a keypress (git, gh, and anything that honours PAGER).
export PAGER=cat GIT_PAGER=cat GH_PAGER=cat
PLAN="/private/tmp/claude-501/-Users-quangpham-Documents-pet-projects-minijourney/574d5d05-9f82-45ba-a10a-0983b151c29e/scratchpad/cluster.tfplan"

step() { printf '\n===== %s | %s =====\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$*"; }
run()  { printf '\n$ %s\n' "$*"; "$@"; local rc=$?; [[ $rc -eq 0 ]] || printf '[exit code %s]\n' "$rc"; return $rc; }
stop() { step "STOPPED: $*"; exit 1; }

step "context"
run az account show --query "{subscription:name, user:user.name}" -o table
run git log -1 --oneline
run terraform version

step "1. infra/azure: applied earlier, verify it matches the code"
run terraform -chdir=infra/azure plan -input=false -var-file=vars/dev.tfvars -detailed-exitcode
case $? in
  0) echo "-> infra/azure matches the code (no changes)" ;;
  2) echo "-> infra/azure has pending changes; NOT applied by this run" ;;
  *) stop "infra/azure plan failed" ;;
esac
run terraform -chdir=infra/azure state list

step "2. cluster credentials"
run az aks get-credentials -g rg-minij-dev -n aks-minij-dev --overwrite-existing || stop "get-credentials"
run kubelogin convert-kubeconfig -l azurecli --context aks-minij-dev || stop "kubelogin"
run kubectl get nodes -o wide || stop "kubectl cannot reach the cluster"

step "3. infra/cluster: Gateway API, Traefik, namespace, RBAC"
run terraform -chdir=infra/cluster init -input=false -backend-config=../backends/dev.json || stop "cluster init"
run terraform -chdir=infra/cluster plan -input=false -out="$PLAN" || stop "cluster plan"
run terraform -chdir=infra/cluster apply -input=false "$PLAN" || stop "cluster apply"
run kubectl -n traefik get svc traefik -o wide
run kubectl get gateway -A

step "4. app deploy (ACR build + helm)"
run deploy/deploy-local.sh || stop "deploy-local.sh"
run kubectl -n app get pods,svc,httproute -o wide

step "5. GitHub environment variables"
run infra/scripts/set-github-vars.sh quang-pham-codeleap/minijourney

step "6. smoke test"
run infra/scripts/smoke.sh
smoke=$?

step "done (smoke.sh exit code $smoke)"
exit $smoke
