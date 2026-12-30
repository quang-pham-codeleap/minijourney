# minijourney

minijourney is a small web app on Azure Kubernetes Service (AKS), behind Azure Front Door. It has a Fastify API (`server/`) and a React page (`client/`). It runs in the Code Leap Playground subscription, in one environment called `dev`.

This README tells you how to run the stack. For how it works and why it is built this way, read the [project report](docs/report/report.md).

## What is in the repo

| Path | What it is |
|---|---|
| `server/` | The API, Node 22 and Fastify, on port 8080 |
| `client/` | The web page, Vite and React, served by nginx on port 8080 |
| `infra/azure/` | Terraform for every Azure resource |
| `infra/scripts/` | `up.sh` creates or updates the stack, `destroy.sh` deletes it, `verify.sh` checks the Terraform offline |
| `deploy/` | `deploy-local.sh` and the Helm values it installs into the cluster |
| `.github/workflows/build.yaml` | Builds both images and pushes them to the registry. It does not deploy |

## Before you start

Install `az`, `terraform` 1.9 or later, `kubelogin`, `kubectl`, `helm` 4, `gh` and `jq`. You don't need Docker, because the images build in Azure. For local development you also need Node 22.

Log in to Azure. If you also use other Azure tenants, give this one its own profile and export it in every shell first.

```bash
export AZURE_CONFIG_DIR=~/.azure-codeleap   # optional, any folder works
az login                                    # pick Playground
az account show                             # must show Playground, tenant CODE LEAP AG
```

The Playground subscription is shared, so follow its rules:

- Change only `rg-minij-dev` and the `MC_rg-minij-dev_*` group that AKS creates. The other resource groups belong to colleagues.
- Azure policy allows only Front Door Standard and VM sizes with 2 vCPUs or fewer.
- The subscription has 10 vCPUs in westeurope, and a colleague's cluster may use 4 of them. Keep this stack at 6 or fewer.

## Create or update the stack

Run one script:

```bash
infra/scripts/up.sh       # shows the Terraform plan and asks before it applies; -y skips the question
```

`up.sh` runs three steps, in this order:

1. `terraform apply` creates the Azure resources. On a new stack this takes 10 to 15 minutes.
2. `deploy/deploy-local.sh` builds the images and installs Traefik and the app into the cluster.
3. `infra/scripts/set-github-vars.sh` gives the build workflow the values it needs.

When it finishes, `deploy-local.sh` prints the app's URL. A new Front Door endpoint can take 5 to 15 minutes before it serves the page.

You can run `up.sh` again at any time. It changes only what differs from the code. If it fails, run it again.

After `up.sh` you can use `kubectl` with your own Azure login:

```bash
kubectl get nodes
kubectl -n app get pods
```

## Everyday tasks

| Task | Command |
|---|---|
| Deploy a new version | `deploy/deploy-local.sh`. A push to `main` only builds images, it does not deploy them |
| Change the infrastructure | Edit `infra/azure/`, then run `infra/scripts/up.sh` |
| Roll back the app | `helm rollback app -n app` |
| Read the API logs | `kubectl -n app logs deploy/app-server -f` |
| Run the API locally | `cd server && npm ci && npm run dev`, then open `http://localhost:8080/api/hello` |
| Run the page locally | `cd client && npm ci && npm run dev`. It sends `/api` requests to port 8080 |
| Run the API tests | `cd server && npm test` |
| Check the Terraform offline | `infra/scripts/verify.sh` |

## Keep the Terraform state file safe

Terraform keeps its state in `infra/azure/terraform.tfstate` on your laptop. Git ignores the file, and there is no copy in Azure.

- Run the scripts from the laptop that has the file. They all read it.
- Back the file up. If you lose it, Terraform no longer knows about the live resources. You then have to delete `rg-minij-dev` by hand and create the stack again.
- To hand the stack to someone else, send them the file over a private channel.

## Save money

The stack costs about €135 a month when it runs all the time. To stop paying for the node, stop the cluster:

```bash
az aks stop  -g rg-minij-dev -n aks-minij-dev
az aks start -g rg-minij-dev -n aks-minij-dev
```

A stopped cluster still costs about €70 a month, mostly for Front Door. If you don't need the stack for a while, delete it instead.

## Delete and recreate the stack

Take any screenshots you need first. Then delete everything, which takes 15 to 20 minutes:

```bash
infra/scripts/destroy.sh     # asks you to type "destroy"; -y skips the question
```

This removes every Azure resource of the project. Ask the owner before you delete it for good.

To recreate the stack, run `infra/scripts/up.sh`. It takes 30 to 45 minutes. After a recreate:

- The Front Door URL is different. `deploy-local.sh` prints the new one.
- `up.sh` updates the GitHub variables. If you run the steps by hand instead, run `set-github-vars.sh` before the next push, or the build fails.
- If Azure rejects the VM size, check the quota with `az vm list-usage -l westeurope` and change `node_vm_size` in `infra/azure/vars/dev.tfvars`.
- If someone took the registry name `acrminijdev`, change `prefix` in `infra/azure/vars/dev.tfvars`. That renames every resource.

While the stack is deleted, the build workflow fails, because there is no registry to push to.

## Fix common problems

- `kubectl` or `deploy-local.sh` says `Forbidden` right after an apply. Azure needs 1 to 5 minutes to apply new role assignments. Wait, then run the command again.
- The Traefik service has no external IP. Run `kubectl -n traefik describe svc traefik`. Often someone else already uses the DNS name `minij-gw-dev` in westeurope.
- Front Door returns 502 or 504. Check that the NSG in `MC_rg-minij-dev_*` has the `AzureFrontDoor.Backend` rule.
- Front Door returns 404. Front Door may still be starting up, or the app is not deployed. Run `deploy/deploy-local.sh`.
- The build workflow fails with `AADSTS700213`. The `github_oidc_subject` in `infra/azure/vars/dev.tfvars` doesn't match what GitHub sends. Compare it with `gh api repos/quang-pham-codeleap/minijourney/actions/oidc/customization/sub`.

## Learn how it works

The [project report](docs/report/report.md) explains the design. Start with these sections:

- [3.1 Following one request](docs/report/report.md#31-following-one-request) follows a request from the browser to a pod.
- [3.4 Restricting access](docs/report/report.md#34-restricting-access) explains why only our Front Door can reach the cluster.
- [3.5 Why it looks like this](docs/report/report.md#35-why-it-looks-like-this) explains the main design choices.
- [4. Setup](docs/report/report.md#4-setup) describes what each step of `up.sh` creates.
- [Appendix B: Roles](docs/report/report.md#appendix-b-roles) lists who may do what.
- [Appendix C: Running costs](docs/report/report.md#appendix-c-running-costs) breaks down the cost.
