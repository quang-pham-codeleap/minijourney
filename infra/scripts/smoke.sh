#!/usr/bin/env bash
# Live acceptance checks against the deployed stack (PLAN.md section 6).
# Offline checks (fmt, validate, tests) are in verify.sh.
# Requires: terraform outputs from infra/azure, a working kubeconfig for the cluster.
set -uo pipefail

export AZURE_CONFIG_DIR="${AZURE_CONFIG_DIR:-$HOME/.azure-codeleap}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
outputs="$(terraform -chdir="$ROOT/infra/azure" output -json)"
out() { jq -er --arg k "$1" '.[$k].value' <<<"$outputs"; }

fd="https://$(out frontdoor_endpoint_hostname)"
pip_fqdn="$(out gateway_pip_fqdn)"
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

echo "3. /api/secret-check"
body="$(curl -fsS "$fd/api/secret-check" 2>/dev/null)"
[[ "$(jq -r .secretMounted <<<"$body" 2>/dev/null)" == "true" ]] && pass "$body" || fail "secretMounted != true ($body)"

echo "4. Direct access to the gateway PIP is blocked (NSG)"
if curl -s -o /dev/null --connect-timeout 8 "http://$pip_fqdn/"; then
  fail "http://$pip_fqdn/ connected from this machine"
else
  pass "http://$pip_fqdn/ did not connect"
fi

echo "5. In-cluster request without X-Azure-FDID -> 404"
code="$(kubectl run "verify-curl-$RANDOM" -n app --rm -i --restart=Never --quiet \
  --image=curlimages/curl --overrides='{"spec":{"nodeSelector":{"pool":"workload"}}}' -- \
  curl -s -o /dev/null -w '%{http_code}' http://traefik.traefik.svc/api/healthz 2>/dev/null)"
# `kubectl run -i` can print the output twice when attach races the log stream ("404404").
code="$(grep -oE '[0-9]{3}' <<<"$code" | tail -1)"
[[ "$code" == "404" ]] && pass "Traefik returned 404" || fail "Traefik returned '$code'"

echo "7. GitHub identity cannot write outside namespace app"
# AKS appends "- Azure does not have opinion for this non AAD user" for impersonated users,
# so compare only the first word. (Impersonation without an oid checks Kubernetes RBAC only.)
ans="$(kubectl auth can-i create deployments -n default --as="$github_oid" 2>/dev/null)"
ans="${ans%% *}"
[[ "$ans" == "no" ]] && pass "can-i create deployments -n default: no" || fail "can-i -n default: $ans"
ans="$(kubectl auth can-i create httproutes.gateway.networking.k8s.io -n app --as="$github_oid" 2>/dev/null)"
[[ "$ans" == "yes" ]] && pass "can-i create httproutes -n app: yes" || fail "can-i httproutes -n app: $ans"

echo
[[ $fails -eq 0 ]] && echo "All checks passed." || { echo "$fails check(s) failed."; exit 1; }
