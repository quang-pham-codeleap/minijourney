#!/usr/bin/env bash
# Live acceptance checks against the deployed stack (docs/plans/PLAN.md section 6).
# Offline checks (fmt, validate, tests) are in verify.sh.
# Requires: terraform outputs from infra/azure, az login, a working kubeconfig for the cluster.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
outputs="$(terraform -chdir="$ROOT/infra/azure" output -json)"
out() { jq -er --arg k "$1" '.[$k].value' <<<"$outputs"; }

fd="https://$(out frontdoor_endpoint_hostname)"
gw_fqdn="$(out gateway_fqdn)"
github_oid="$(out github_identity_principal_id)"
fails=0

pass() { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fails=$((fails + 1)); }

echo "1. SPA over HTTPS, http redirects"
code="$(curl -s -o /dev/null -w '%{http_code}' "$fd/")"
[[ "$code" == "200" ]] && pass "GET $fd/ -> 200" || fail "GET $fd/ -> $code"
loc="$(curl -s -o /dev/null -w '%{redirect_url}' "${fd/https:/http:}/")"
[[ "$loc" == https://* ]] && pass "http -> $loc" || fail "http did not redirect to https (got '$loc')"
code="$(curl -s -o /dev/null -w '%{http_code}' "$fd/some/deep/route")"
[[ "$code" == "200" ]] && pass "deep link -> 200" || fail "deep link -> $code"

echo "2. /api/hello"
body="$(curl -fsS "$fd/api/hello" 2>/dev/null)" && pass "$body" || fail "/api/hello failed"

echo "4. Direct access to the gateway public IP is blocked (NSG)"
if curl -s -o /dev/null --connect-timeout 8 "http://$gw_fqdn/"; then
  fail "http://$gw_fqdn/ connected from this machine"
else
  pass "http://$gw_fqdn/ did not connect"
fi

echo "5. In-cluster request without X-Azure-FDID -> 404"
code="$(kubectl run "verify-curl-$RANDOM" -n app --rm -i --restart=Never --quiet \
  --image=curlimages/curl -- \
  curl -s -o /dev/null -w '%{http_code}' http://traefik.traefik.svc/api/healthz 2>/dev/null)"
# `kubectl run -i` can print the output twice when attach races the log stream ("404404").
code="$(grep -oE '[0-9]{3}' <<<"$code" | tail -1)"
[[ "$code" == "404" ]] && pass "Traefik returned 404" || fail "Traefik returned '$code'"

echo "7. GitHub identity can only push images (AcrPush, Reader), no AKS roles"
roles="$(az role assignment list --all --assignee "$github_oid" --query '[].roleDefinitionName' -o tsv | sort | paste -sd, -)"
[[ "$roles" == "AcrPush,Reader" ]] && pass "roles: $roles" || fail "roles: '$roles' (expected AcrPush,Reader)"

echo
[[ $fails -eq 0 ]] && echo "All checks passed." || { echo "$fails check(s) failed."; exit 1; }
