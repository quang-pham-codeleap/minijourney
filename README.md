# minijourney

A minimal Azure hosting pattern (Front Door, AKS with Gateway API, workload identity, GitHub OIDC deploys), set up in the Code Leap **Playground** subscription. It has one environment (`dev`) and one resource group.

```
Browser ─HTTPS─> Front Door Standard ─HTTP─> PIP (NSG: AzureFrontDoor.Backend only)
                                        └─> Traefik (Gateway API) in AKS
                                              ├─ /api ─> server (Fastify, workload identity + Key Vault CSI)
                                              └─ /    ─> client (Vite/React SPA on nginx)
GitHub Actions ─OIDC─> ACR push + helm upgrade into namespace "app"
```

See [PLAN.md](PLAN.md) for the design, the guardrails and the acceptance criteria.

| Path | What |
|---|---|
| `infra/bootstrap.sh` | Phase 1: registers `Microsoft.Cdn`, creates the Terraform state storage (Entra ID auth only) |
| `infra/backends/dev.json` | The Terraform state location, used by both roots and by `bootstrap.sh` |
| `infra/azure/` | Terraform root 1: RG, VNet, AKS, ACR, Key Vault, identities, RBAC, Front Door |
| `infra/cluster/` | Terraform root 2: Gateway API CRDs, Traefik, namespace `app`, service account, deploy RBAC |
| `infra/modules/atoms/` | `workload-identity` and `key-vault`, called from `infra/azure` |
| `infra/scripts/verify.sh` | Offline checks: `fmt`, `validate`, mocked tests. No Azure login needed |
| `infra/scripts/smoke.sh` | Live acceptance checks against the deployed stack |
| `infra/scripts/set-github-vars.sh` | Copies Terraform outputs into the GitHub environment `dev` |
| `server/` | Node 22 + TypeScript + Fastify API on `:8080` |
| `client/` | Vite + React SPA, served by unprivileged nginx on `:8080` |
| `deploy/helm/app/` | One chart for both workloads, the SecretProviderClass and the HTTPRoute |
| `deploy/deploy-local.sh` | Manual deploy from a laptop (images built with `az acr build`, no Docker needed) |
| `.github/workflows/deploy.yaml` | On a push to `main` that touches `server/`, `client/`, `deploy/helm/` or the workflow: build, push, helm deploy, smoke test |

### Infra layout

Both Terraform roots use the same file naming:

| File | Holds |
|---|---|
| `main.tf` | `terraform {}`: version pins, and the backend with only its `key`. The rest of the state location comes from `../backends/dev.json` |
| `provider_<name>.tf` | Provider configuration |
| `variables.tf`, `local.tf`, `outputs.tf` | Inputs, names, and outputs grouped by the consumer that reads them |
| `azure_<thing>.tf`, `kubernetes_<thing>.tf` | Shared infrastructure, together with the grants it needs itself |
| `integration_<consumer>.tf` | Everything one consumer gets. `integration_server.tf` has the server pod's identity, its secret and its access. `integration_github.tf` has what CI may do. Both roots have one of each |
| `data_azure.tf` (cluster) | The only place root 2 reads root 1's outputs (`local.azure.*`) |

`infra/azure/local.tf` owns the Kubernetes names that Azure depends on (namespace `app`, service account `server`). `infra/cluster` reads them from the outputs, so the federated credential and the namespace can't disagree.

## Prerequisites

- `az`, `terraform` (>= 1.9), `kubelogin`, `kubectl`, `helm` (v4), `gh`, `jq`
- Docker is **not** needed locally: `deploy-local.sh` builds images in ACR Tasks, and CI builds on the GitHub runner.
- Node 22+ for local development of `server/` and `client/`

> Every `az`, `terraform` and `kubelogin` command uses your Azure CLI login. If you keep logins for several tenants, give this one its own profile: `export AZURE_CONFIG_DIR=<profile dir>` in each shell before running anything.

```bash
az login                     # pick "Playground" if prompted
az account show              # must say Playground / CODE LEAP AG
```

## First-time setup

Follow this order: **bootstrap → azure → cluster → first deploy → GitHub vars → push**.

```bash
# 1. Bootstrap (idempotent): Microsoft.Cdn + state storage + your blob data role
infra/bootstrap.sh

# 2. Azure resources (~10-15 min, AKS takes most of it)
terraform -chdir=infra/azure init -backend-config=../backends/dev.json
terraform -chdir=infra/azure apply -var-file=vars/dev.tfvars

#    Cluster access (your RBAC Cluster Admin grant can take a few minutes to propagate)
az aks get-credentials -g rg-minij-dev -n aks-minij-dev --overwrite-existing
kubelogin convert-kubeconfig -l azurecli
kubectl get nodes            # 2 nodes: system + workload

# 3. In-cluster platform: Gateway API CRDs, Traefik, namespace/SA/RBAC
terraform -chdir=infra/cluster init -backend-config=../backends/dev.json
terraform -chdir=infra/cluster apply

kubectl -n traefik get svc traefik     # EXTERNAL-IP = pip-minij-gateway-dev
kubectl get gateway -A                 # traefik-gateway PROGRAMMED=True
curl -i https://$(terraform -chdir=infra/azure output -raw frontdoor_endpoint_hostname)/
#   -> 404 from Traefik (no routes yet). Front Door can need 5-15 min after creation.

# 4. First manual deploy (Phase 5 checkpoint)
deploy/deploy-local.sh
infra/scripts/smoke.sh

# 5. GitHub: create the repo, push, set environment variables
gh repo create quang-pham-codeleap/minijourney --private --source . --remote origin
gh api repos/quang-pham-codeleap/minijourney/actions/oidc/customization/sub   # check the subject format
infra/scripts/set-github-vars.sh quang-pham-codeleap/minijourney
git push -u origin main      # triggers .github/workflows/deploy.yaml
```

### GitHub OIDC subject

The deploy identity's federated credential trusts `repo:quang-pham-codeleap/minijourney:environment:dev` by default. If the repo or account sends a customized subject (for example one with immutable IDs, `repo:<owner>@<id>/<repo>@<id>:environment:dev`), set `github_oidc_subject` in `infra/azure/vars/dev.tfvars` and re-apply. A mismatch shows up in Actions as `AADSTS700213`. `set-github-vars.sh` warns when the repo uses a custom template.

## Day-to-day

| Task | Command |
|---|---|
| Deploy | push a change under `server/`, `client/` or `deploy/helm/` to `main`, or run the workflow manually (`gh workflow run deploy`). Docs and `infra/` changes don't deploy |
| Deploy from laptop | `deploy/deploy-local.sh [tag]` |
| Rollback | `helm rollback app -n app` or re-run the workflow on an older commit |
| Logs | `kubectl -n app logs deploy/app-server -f` |
| Server locally | `cd server && npm ci && npm run dev` → `http://localhost:8080/api/hello` |
| Client locally | `cd client && npm ci && npm run dev` (proxies `/api` to `:8080`) |
| Tests | `cd server && npm test` |

## Cost control

The estimate is about €150–220/month with the cluster running 24/7 (PLAN.md section 7).

```bash
az aks stop  -g rg-minij-dev -n aks-minij-dev    # stops node billing
az aks start -g rg-minij-dev -n aks-minij-dev
```

Front Door's base fee (~€35/month) keeps running while the cluster is stopped.

## Teardown

**Check with the owner first.** Then, in this order:

```bash
helm uninstall app -n app
terraform -chdir=infra/cluster destroy
terraform -chdir=infra/azure destroy -var-file=vars/dev.tfvars
az group delete -n rg-minij-tfstate     # state storage, manual
```

The Key Vault stays soft-deleted for 7 days, so the same name can't be reused right away. The 4-character random suffix usually avoids the clash.

## Security notes

- TLS ends at Front Door, and the Front Door → origin hop is plain HTTP. Two layers stop traffic from bypassing Front Door: the LB NSG admits only `AzureFrontDoor.Backend`, and the HTTPRoute only matches requests whose `X-Azure-FDID` header equals our Front Door profile id. Anything else gets a 404 from Traefik.
- `demo-secret` is generated by Terraform, **so its value is in the Terraform state** (blob storage with Entra ID auth only, shared keys disabled). That is acceptable for this playground and should not be done for real secrets.
- CI holds no Azure secrets. GitHub environment `dev` stores only identifiers, and the login uses OIDC.
- The GitHub identity can write only in namespace `app`: Azure RBAC Writer for core resources, and Kubernetes RBAC for HTTPRoutes and SecretProviderClasses.

## Troubleshooting

See PLAN.md section 8. The short version:

- `Forbidden` right after an apply → role assignments are still propagating; wait 1–5 minutes.
- The Traefik Service is stuck `<pending>` → `kubectl -n traefik describe svc traefik`. This usually means the AKS identity's Network Contributor grant on `rg-minij-dev` hasn't propagated yet.
- Front Door returns 502/504 → check the NSG in `MC_rg-minij-dev_*` for the `AzureFrontDoor.Backend` rule.
- Front Door returns 404 → no HTTPRoute, a wrong `frontDoorId`, or Front Door is still propagating.
