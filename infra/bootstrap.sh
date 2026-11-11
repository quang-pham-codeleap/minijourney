#!/usr/bin/env bash
# Phase 1: one-time bootstrap for minijourney.
#   - registers Microsoft.Cdn (the only subscription-wide change)
#   - creates the Terraform state storage named in backends/dev.json (Entra ID auth only)
#   - grants the signed-in user blob data access so `terraform init` works
# Idempotent: safe to re-run.
set -euo pipefail

export AZURE_CONFIG_DIR="${AZURE_CONFIG_DIR:-$HOME/.azure-codeleap}"

# The state location has one copy: the file both roots pass to `terraform init -backend-config=`.
BACKEND_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backends/dev.json"
backend() { jq -er --arg k "$1" '.[$k]' "$BACKEND_FILE"; }

EXPECTED_SUBSCRIPTION_ID="$(backend subscription_id)"   # Playground
EXPECTED_TENANT_NAME="CODE LEAP AG"
LOCATION="westeurope"
STATE_RG="$(backend resource_group_name)"
STATE_SA="$(backend storage_account_name)"
STATE_CONTAINER="$(backend container_name)"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# --- 1. guardrail: profile, subscription, tenant ------------------------------
[[ "$AZURE_CONFIG_DIR" == "$HOME/.azure-codeleap" ]] \
  || die "AZURE_CONFIG_DIR must be ~/.azure-codeleap (got $AZURE_CONFIG_DIR)"

account_json="$(az account show -o json 2>/dev/null)" \
  || die "Not logged in. Run: AZURE_CONFIG_DIR=~/.azure-codeleap az login (pick Playground)"
sub_id="$(jq -r .id <<<"$account_json")"
tenant_name="$(jq -r '.tenantDisplayName // empty' <<<"$account_json")"
[[ "$sub_id" == "$EXPECTED_SUBSCRIPTION_ID" ]] || die "Wrong subscription $sub_id (expected Playground $EXPECTED_SUBSCRIPTION_ID)"
[[ -z "$tenant_name" || "$tenant_name" == "$EXPECTED_TENANT_NAME" ]] || die "Wrong tenant '$tenant_name'"
log "Subscription OK: $(jq -r .name <<<"$account_json") ($sub_id)"

user_oid="$(az ad signed-in-user show --query id -o tsv)"
user_name="$(az ad signed-in-user show --query displayName -o tsv)"
tags=(CREATED_BY="$user_name" purpose=minijourney)

# --- 2. resource provider -----------------------------------------------------
state="$(az provider show -n Microsoft.Cdn --query registrationState -o tsv 2>/dev/null || echo NotRegistered)"
if [[ "$state" != "Registered" ]]; then
  log "Registering Microsoft.Cdn (takes a few minutes)"
  az provider register -n Microsoft.Cdn --wait
else
  log "Microsoft.Cdn already registered"
fi

# --- 3. state resource group + storage account --------------------------------
log "Ensuring resource group $STATE_RG"
az group create -n "$STATE_RG" -l "$LOCATION" --tags "${tags[@]}" -o none

if az storage account show -g "$STATE_RG" -n "$STATE_SA" -o none 2>/dev/null; then
  log "Storage account $STATE_SA exists"
else
  avail="$(az storage account check-name -n "$STATE_SA" --query nameAvailable -o tsv)"
  [[ "$avail" == "true" ]] || die "Storage account name $STATE_SA is taken globally. Change storage_account_name in $BACKEND_FILE and re-run"
  log "Creating storage account $STATE_SA"
  az storage account create -g "$STATE_RG" -n "$STATE_SA" -l "$LOCATION" \
    --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    --https-only true \
    --tags "${tags[@]}" -o none
fi

# Re-assert settings on every run (idempotent)
az storage account update -g "$STATE_RG" -n "$STATE_SA" \
  --min-tls-version TLS1_2 --allow-blob-public-access false --allow-shared-key-access false -o none
az storage account blob-service-properties update -g "$STATE_RG" --account-name "$STATE_SA" \
  --enable-versioning true -o none

# --- 4. data-plane access for the signed-in user ------------------------------
sa_id="$(az storage account show -g "$STATE_RG" -n "$STATE_SA" --query id -o tsv)"
existing="$(az role assignment list --assignee "$user_oid" --scope "$sa_id" \
  --role "Storage Blob Data Contributor" --query 'length(@)' -o tsv)"
if [[ "$existing" == "0" ]]; then
  log "Granting Storage Blob Data Contributor to $user_name"
  az role assignment create --assignee-object-id "$user_oid" --assignee-principal-type User \
    --role "Storage Blob Data Contributor" --scope "$sa_id" -o none
  log "Waiting 60s for the role assignment to propagate"
  sleep 60
else
  log "Storage Blob Data Contributor already granted"
fi

# --- 5. state container (Entra ID auth; retries while RBAC propagates) --------
for attempt in 1 2 3 4 5 6; do
  if az storage container create --account-name "$STATE_SA" -n "$STATE_CONTAINER" \
       --auth-mode login -o none 2>/dev/null; then
    log "Container $STATE_CONTAINER ready"
    break
  fi
  [[ $attempt -lt 6 ]] || die "Could not create container (RBAC still propagating?). Re-run in a minute."
  log "Container create failed (attempt $attempt), retrying in 20s"
  sleep 20
done

cat <<EOF

Bootstrap done. Next:
  terraform -chdir=infra/azure   init -backend-config=../backends/dev.json
  terraform -chdir=infra/cluster init -backend-config=../backends/dev.json
EOF
