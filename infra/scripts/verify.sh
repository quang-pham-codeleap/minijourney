#!/usr/bin/env bash
# Offline checks for both Terraform roots: no Azure login, no state backend.
# fmt, validate, and the mocked tests in infra/azure/tests. Live checks are in smoke.sh.
set -euo pipefail

INFRA="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> terraform fmt -check"
terraform fmt -check -recursive "$INFRA"

for root in azure cluster; do
  echo "==> $root: init (no backend), validate"
  terraform -chdir="$INFRA/$root" init -backend=false -input=false >/dev/null
  terraform -chdir="$INFRA/$root" validate
done

echo "==> azure: test"
terraform -chdir="$INFRA/azure" test

echo "All offline checks passed."
