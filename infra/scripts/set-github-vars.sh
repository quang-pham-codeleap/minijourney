#!/usr/bin/env bash
# Copies infra/azure Terraform outputs into GitHub environment "dev" variables.
# All values are identifiers, not secrets: the workflow logs in through OIDC.
#
# Usage: infra/scripts/set-github-vars.sh [owner/repo]   (default: the origin remote)
set -euo pipefail

export AZURE_CONFIG_DIR="${AZURE_CONFIG_DIR:-$HOME/.azure-codeleap}"
ENVIRONMENT="${GITHUB_ENVIRONMENT:-dev}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

repo="${1:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
echo "==> Target: $repo, environment '$ENVIRONMENT'"

# Ensure the environment exists (PUT is idempotent).
gh api --method PUT "repos/$repo/environments/$ENVIRONMENT" --silent

outputs="$(terraform -chdir="$ROOT/infra/azure" output -json)"
out() { jq -er --arg k "$1" '.[$k].value' <<<"$outputs"; }

# NAME=terraform_output pairs (plain list: macOS ships bash 3.2, no assoc arrays).
mapping="
AZURE_CLIENT_ID=github_identity_client_id
AZURE_TENANT_ID=tenant_id
AZURE_SUBSCRIPTION_ID=subscription_id
ACR_NAME=acr_name
ACR_LOGIN_SERVER=acr_login_server
AKS_NAME=aks_name
AKS_RESOURCE_GROUP=resource_group
KEY_VAULT_NAME=key_vault_name
SERVER_IDENTITY_CLIENT_ID=server_identity_client_id
FRONTDOOR_ID=frontdoor_id
FRONTDOOR_HOSTNAME=frontdoor_endpoint_hostname
"

for pair in $mapping; do
  name="${pair%%=*}"
  value="$(out "${pair#*=}")"
  gh variable set "$name" --repo "$repo" --env "$ENVIRONMENT" --body "$value"
  echo "    set $name"
done

# Sanity check: the federated credential subject must match what GitHub sends.
expected_sub="$(out github_oidc_subject)"
custom="$(gh api "repos/$repo/actions/oidc/customization/sub" 2>/dev/null || echo '{}')"
if [[ "$(jq -r '.use_default // true' <<<"$custom")" == "false" ]]; then
  echo "!!  $repo uses a customized OIDC subject template: $custom"
  echo "!!  Federated credential expects: $expected_sub"
  echo "!!  If they differ, set github_oidc_subject in infra/azure/vars/dev.tfvars and re-apply."
else
  echo "==> OIDC subject: $expected_sub (default template)"
fi
