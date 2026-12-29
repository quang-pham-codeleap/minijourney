# minijourney

A minimal Azure hosting pattern (Front Door, AKS with Gateway API, GitHub OIDC image builds), set up in the Code Leap **Playground** subscription. It has one environment (`dev`) and one resource group.

```
Browser ─HTTPS─> Front Door Standard ─HTTP─> PIP (NSG: AzureFrontDoor.Backend only)
                                        └─> Traefik (Gateway API) in AKS
                                              ├─ /api ─> server (Fastify)
                                              └─ /    ─> client (Vite/React SPA on nginx)
Your laptop   ─az login─> terraform apply (infra/azure, local state), deploy/deploy-local.sh (Gateway API CRDs, Traefik, app)
GitHub Actions ─OIDC─> build and push images to ACR
```

See [docs/report/report.md](docs/report/report.md) for how a request travels through the stack and why it is built this way.

| Path | What |
|---|---|
| `infra/azure/` | The Terraform root: RG, AKS, ACR, identity, RBAC, Front Door. Its state is the local, gitignored `terraform.tfstate` |
| `infra/modules/atoms/` | `workload-identity`, called from `infra/azure` for the GitHub identity |
| `infra/scripts/verify.sh` | Offline checks: `fmt`, `validate`, mocked tests. No Azure login needed |
| `infra/scripts/set-github-vars.sh` | Copies Terraform outputs into the GitHub environment `dev` |
| `infra/scripts/up.sh` | Creates or updates the whole stack in one run: `terraform apply`, deploy, GitHub variables. Safe to re-run |
| `infra/scripts/destroy.sh` | Deletes the whole stack. Recreate with `up.sh` |
| `server/` | Node 22 + TypeScript + Fastify API on `:8080` |
| `client/` | Vite + React SPA, served by unprivileged nginx on `:8080` |
| `deploy/helm/app/` | One chart for both workloads and the HTTPRoute |
| `deploy/traefik/values.yaml` | Traefik chart values: one replica, Gateway API provider, a public Service that only Front Door may reach |
| `deploy/deploy-local.sh` | Deploys from a laptop: Gateway API CRDs, Traefik, then the app. Images are built with `az acr build`, no Docker needed |
| `.github/workflows/build.yaml` | On a push to `main` that touches `server/`, `client/` or the workflow: build and push both images to ACR. It doesn't deploy or run Terraform |

### Infra layout

`infra/azure` uses this file naming:

| File | Holds |
|---|---|
| `main.tf` | `terraform {}`: version pins. No backend block, so the state stays local (see [Terraform state](#terraform-state)) |
| `provider_<name>.tf` | Provider configuration. `provider_azurerm.tf` also registers `Microsoft.Cdn`, the only subscription-wide change |
| `variables.tf`, `local.tf`, `outputs.tf` | Inputs, names, and outputs grouped by the consumer that reads them |
| `azure_<thing>.tf` | Shared infrastructure, together with the grants it needs itself |
| `integration_<consumer>.tf` | Everything one consumer gets. `integration_github.tf` has what CI may do: push images |

## Prerequisites

- `az`, `terraform` (>= 1.9), `kubelogin`, `kubectl`, `helm` (v4), `gh`, `jq`
- Docker is **not** needed locally: `deploy-local.sh` builds images in ACR Tasks, and CI builds on the GitHub runner.
- Node 22+ for local development of `server/` and `client/`

> Every `az`, `terraform` and `kubelogin` command uses your Azure CLI login. If you keep logins for several tenants, give this one its own profile: `export AZURE_CONFIG_DIR=<profile dir>` in each shell before running anything.

```bash
az login                     # pick "Playground" if prompted
az account show              # must say Playground / CODE LEAP AG
```

### Playground rules

The subscription is shared with colleagues and has policies of its own:

- Touch only `rg-minij-dev` and the AKS-managed `MC_rg-minij-dev_*` group. `rg-playground*`, `MC_rg-playground_*`, `rg-thanh-hoang`, `cl-*` and `NetworkWatcherRG` belong to others.
- A Deny policy allows only Front Door Standard and VM sizes with 2 vCPUs or fewer.
- The westeurope vCPU quota is 10 for the whole subscription, and a colleague's cluster may use 4 of them. Keep this stack at 6 or less, upgrade surge included (`node_max_count` in `infra/azure/variables.tf`).

## First-time setup

Terraform and deploys run only from your laptop, as you. CI only builds and pushes images.

```bash
gh repo create quang-pham-codeleap/minijourney --private --source . --remote origin   # first time only
infra/scripts/up.sh          # shows the Terraform plan and asks before applying; -y skips the question
git push -u origin main      # triggers .github/workflows/build.yaml (images only)
```

`up.sh` runs these steps in order. Each one converges, so a re-run on a live stack changes only what the code changed, and a failed run can be re-run from the top:

| Step | Command | Result |
|---|---|---|
| 1 | `terraform -chdir=infra/azure apply -var-file=vars/dev.tfvars` | `Microsoft.Cdn` registered if it isn't yet, then resource group, AKS, ACR, Front Door, GitHub identity (~10-15 min, AKS takes most of it) |
| 2 | `deploy/deploy-local.sh` | Cluster credentials, images built in ACR Tasks, Gateway API CRDs, Traefik, the app |
| 3 | `infra/scripts/set-github-vars.sh` | The GitHub environment variables the build workflow reads |

Terraform grants whoever applies it AKS RBAC Cluster Admin, and `deploy-local.sh` fetches the cluster credentials, so after `up.sh` you have `kubectl`:

```bash
kubectl get nodes                      # 1 node (autoscales to 2)
kubectl -n traefik get svc traefik     # EXTERNAL-IP = a public IP AKS created, reachable at minij-gw-dev.westeurope.cloudapp.azure.com
kubectl get gateway -A                 # traefik-gateway PROGRAMMED=True
```

### Terraform state

There is no remote backend. One person applies this stack from one laptop, so Terraform keeps its state in `infra/azure/terraform.tfstate` on that laptop, and `.gitignore` keeps it out of git. What follows from that:

- **Run everything from the laptop that holds the state.** `up.sh`, `destroy.sh`, `deploy-local.sh` and `set-github-vars.sh` all read it, either through `terraform apply`/`destroy` or through `terraform output`.
- **Back it up.** Without the file Terraform no longer knows the live resources. You would have to `terraform import` each one, or delete `rg-minij-dev` by hand and recreate the stack. Terraform keeps the previous version next to it in `terraform.tfstate.backup`.
- **Handing the stack to someone else** means handing them this file over a private channel. It holds resource ids and the cluster's connection details.

### GitHub OIDC subject

The deploy identity `id-minij-github-dev` trusts one subject: jobs in the GitHub environment `dev` of this repo. This repo sends immutable-ID subjects, so it is `repo:quang-pham-codeleap@173035195/minijourney@1454223792:environment:dev`, set in `github_oidc_subject` in `infra/azure/vars/dev.tfvars` (check with `gh api repos/<repo>/actions/oidc/customization/sub`). A mismatch shows up in Actions as `AADSTS700213`. `set-github-vars.sh` warns when the repo uses a custom template.

## Day-to-day

| Task | Command |
|---|---|
| Deploy | `deploy/deploy-local.sh [tag]`. A merge to `main` only builds and pushes images to ACR |
| Change infra | `terraform -chdir=infra/azure apply -var-file=vars/dev.tfvars`. Re-run `infra/scripts/set-github-vars.sh` if an output the workflow reads changed |
| Rollback | `helm rollback app -n app` |
| Logs | `kubectl -n app logs deploy/app-server -f` |
| Server locally | `cd server && npm ci && npm run dev` → `http://localhost:8080/api/hello` |
| Client locally | `cd client && npm ci && npm run dev` (proxies `/api` to `:8080`) |
| Tests | `cd server && npm test` |

## Cost control

The estimate is about €135/month with the cluster running 24/7 (report Appendix C).

```bash
az aks stop  -g rg-minij-dev -n aks-minij-dev    # stops node billing
az aks start -g rg-minij-dev -n aks-minij-dev
```

Front Door's base fee (~€35/month) keeps running while the cluster is stopped. A stopped stack still costs about €70/month (Front Door, load balancer and public IPs, disks, ACR). If you don't need it for a while, delete it instead (next section) and recreate it when needed.

## Pause: delete the stack, recreate it later

**Current state: running** (recreated on 2026-12-28 without the VNet, gateway public IP, Network Contributor grant and WAF).

`infra/scripts/destroy.sh` deletes everything Terraform created: `rg-minij-dev` and the AKS-managed `MC_rg-minij-dev_*` group. The only thing left in Azure is the `Microsoft.Cdn` registration, which costs nothing, so the same script is also the teardown for good (check with the owner first). The local state stays, empty, and `up.sh` recreates the stack from it.

Run it with the sandbox login (`export AZURE_CONFIG_DIR=<profile dir>`, then `az account show` must say Playground). Take any portal or terminal screenshots you need **before** deleting.

### Delete (about 15–20 min)

```bash
infra/scripts/destroy.sh               # asks you to type "destroy"; -y skips the question
```

It runs `terraform destroy` on `infra/azure`. Deleting the cluster removes its `MC_` group, with Traefik's public IP and load balancer, so nothing in the cluster needs tearing down first. With nothing deployed it does nothing.

### Recreate (about 30–45 min, mostly waiting)

```bash
infra/scripts/up.sh
```

While the stack is deleted, a push that touches `server/` or `client/` fails the build workflow, because there is no registry to push to. Nothing is recreated by accident.

Things that change or can go wrong on a recreate:

- **The Front Door URL is new** (`minij-dev-<new hash>.azurefd.net`). Old links and screenshots show the previous one. `deploy-local.sh` prints it at the end, or run `terraform -chdir=infra/azure output -raw frontdoor_endpoint_hostname`.
- **The GitHub variables go stale.** The GitHub identity's client id changes. Run `set-github-vars.sh` before the next push, or the build workflow fails.
- **Role assignments take 1–5 min** to propagate. If `deploy-local.sh` or `kubectl` says `Forbidden` right after `terraform apply`, wait and run it again.
- **Front Door takes 5–15 min** after creation before it serves traffic. Until then the URL returns an error; try again later.
- **VM sizes or quota may have changed** in the Playground subscription. Check `az vm list-usage -l westeurope` and set `node_vm_size` in `infra/azure/vars/dev.tfvars` if the apply rejects a size.
- **The registry name `acrminijdev` is global** (`acr<prefix><environment>`). If someone else claimed it while the stack was deleted, change `prefix` in `infra/azure/vars/dev.tfvars`; that renames every resource, which is fine on a fresh create.

## Security notes

- TLS ends at Front Door, and the Front Door → origin hop is plain HTTP. Two layers stop traffic from bypassing Front Door: the LB NSG admits only `AzureFrontDoor.Backend`, and the HTTPRoute only matches requests whose `X-Azure-FDID` header equals our Front Door profile id. Anything else gets a 404 from Traefik.
- CI holds no Azure secrets. GitHub environment `dev` stores only identifiers, and the login uses OIDC.
- CI can't change infrastructure or deploy. Terraform and deploys run only from a laptop, as the person running them.
- The GitHub identity can only push images (`AcrPush` on the registry) and read the resource group (`Reader`). It has no AKS roles.

## Troubleshooting

- `Forbidden` right after an apply → role assignments are still propagating; wait 1–5 minutes.
- The Traefik Service is stuck `<pending>` → `kubectl -n traefik describe svc traefik`. A common cause is the DNS label `minij-gw-dev` already being taken in westeurope (labels are unique per region).
- Front Door returns 502/504 → check the NSG in `MC_rg-minij-dev_*` for the `AzureFrontDoor.Backend` rule.
- Front Door returns 404 → no HTTPRoute, a wrong `frontDoorId`, or Front Door is still propagating.
