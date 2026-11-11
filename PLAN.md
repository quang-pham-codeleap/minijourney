# minijourney: minimal AKS hosting for one server and one SPA (Code Leap Playground)

Handoff plan for an implementing agent. It recreates the core of the JTL Cloud platform hosting pattern, shrunk to one environment (`dev`) in one resource group:

- Front Door as the only public entry
- Traefik with Gateway API inside AKS
- workload identity and the Key Vault CSI driver
- GitHub Actions deploying with OIDC and Helm

Reference implementation (read-only, for patterns): `~/Documents/jtl/infra/jtl-platform-core-infrastructure/src/azure_aks.tf`, `src/kubernetes_gateway.tf`, `src/modules/service/`, and the account-service chart in `~/Documents/jtl/cloud-platform/jtl-platform-account-service/env/helm/accountservice/`. Never copy JTL names, IDs or secrets.

---

## Status at handoff (2026-11-11)

**Done:**
- Local repo `~/Documents/pet-projects/minijourney`, `git init` on branch `main`. No remote, no commits.
- Empty folder skeleton matching section 3. Each folder holds only a `.gitkeep`.
- This plan, with the prefix `minij` and repo name `minijourney` filled in.
- Read-only checks on the Playground subscription: the user is Owner, the SKU policy and vCPU quota are as described in section 0, and `Microsoft.Cdn` is not registered.
- An Azure CLI login for Code Leap in `~/.azure-codeleap`, with the default subscription set to Playground. Re-run `AZURE_CONFIG_DIR=~/.azure-codeleap az login` if the token has expired (pick **2**, Playground).

**Decided (2026-11-11):**
- GitHub repo: `quang-pham-codeleap/minijourney` (personal account; the repo doesn't exist yet).
- Server: Node 22 + TypeScript + Fastify.
- Images are built with `az acr build` locally (no Docker on the laptop) and with `docker buildx` in CI.

**Code written (2026-11-11), not yet applied:** all of Phases 1–7 exist as files and were validated offline:
- `terraform validate` passes in both roots on azurerm 5.13, kubernetes 3.5 and helm 3.3.
- The Traefik chart (42.1.3) renders with the gateway values.
- `helm lint` passes on `deploy/helm/app`.
- The server builds, and its 4 tests pass.
- The client builds.

Images were not built (no local Docker). Nothing exists in Azure yet, and no GitHub repo has been created. Deviations from the text below:
- **azurerm 5.x** requires a `node_provisioning_profile` block on the cluster. It is set to `mode = "Manual"`, which keeps classic node pools.
- **The Traefik chart no longer ships the Gateway API CRDs** (since v38). `infra/cluster/kubernetes_gateway_api.tf` installs the standard-channel bundle `v1.6.1` with `kubernetes_manifest` before Traefik.
- A `time_sleep` (90s) after the Key Vault Secrets Officer grant avoids a 403 when the first apply writes `demo-secret`.
- Extra helpers:
  - `deploy/deploy-local.sh` (Phase 5 manual deploy through `az acr build`)
  - `infra/scripts/smoke.sh` (acceptance checks 1–5 and 7)
  - `infra/scripts/verify.sh` (offline: fmt, validate, mocked variable-guard tests)
  - a `FRONTDOOR_HOSTNAME` GitHub variable for the smoke test
- `azure/setup-helm` is pinned to v5.0.1, because v5.1.0 was less than two weeks old.
- **Infra restructured before the first apply** to the jtl-platform-stripe / azure-project-setup layout (section 3, README "Infra layout"). The phase descriptions below still use the original file names: `identity.tf` + `rbac.tf` are now split into `integration_server.tf` / `integration_github.tf` (both roots), the AKS and Key Vault grants sit next to their resources, and the state location lives in `infra/backends/dev.json`.

**Next (the user runs this):** README "First-time setup": bootstrap → `infra/azure` apply → `infra/cluster` apply → `deploy/deploy-local.sh` → `smoke.sh` → create the repo → `set-github-vars.sh` → push.

## 0. Guardrails (read first)

1. **Azure CLI profile.** Every `az`, `terraform` and `kubelogin` command must run with `AZURE_CONFIG_DIR=~/.azure-codeleap`. The default `~/.azure` profile belongs to a different company tenant (JTL). Never use it, and never run `az logout` or `az account clear`.
   - Before any change, run `AZURE_CONFIG_DIR=~/.azure-codeleap az account show`. It must report subscription **Playground** (`a5f932d9-c773-4a18-bba4-d37f82f974a3`) in tenant **CODE LEAP AG**.
2. **Stay inside your own resource groups.** Create and touch only `rg-minij-dev` and `rg-minij-tfstate`. Never modify `rg-playground`, `rg-playground-init*`, `MC_rg-playground_*`, `rg-thanh-hoang`, `cl-*` or `NetworkWatcherRG`. They belong to colleagues.
3. **Subscription policy "Resource SKU restrictions" (Deny effect):**
   - Front Door: only `Standard_AzureFrontDoor`. Premium and Private Link are impossible here.
   - VMs: only sizes with 2 vCPUs or fewer. Use `Standard_B2s`, `Standard_D2as_v5` or `Standard_D2ads_v5`.
   - APIM: Developer/Basic only. APIM is not part of this plan anyway.
4. **Quota.** The westeurope regional vCPU limit is **10** for the whole subscription. A colleague's cluster (`aks-playground`, 4 vCPU) may be started at any time. Keep this setup at 6 vCPU or less, including upgrade surge.
5. **The user is Owner** on the subscription, so role assignments work. Owner gives no Kubernetes or blob data-plane rights; those are granted explicitly below.
6. **One-time subscription change:** `Microsoft.Cdn` is not registered. Register it in Phase 1. It is harmless, but it is the only subscription-wide change in this plan.
7. **Check with the user** before any `terraform destroy`, and before anything that would cost more than about €200/month.

## 1. Inputs to confirm with the user before starting

| Input | Default if the user has no preference |
|---|---|
| `prefix`: short, lowercase, alphanumeric, used in all names | **`minij`** (decided; already filled in below) |
| GitHub `owner/repo` for the monorepo | repo name **`minijourney`**; ask the user for the owner. Local clone: `~/Documents/pet-projects/minijourney` (already `git init`ed, branch `main`, no remote yet) |
| Server stack | Node 22 + TypeScript + Fastify, unless the user has existing server code |
| Client stack | Vite + React + TypeScript SPA |
| Custom domain | none; use the default `*.azurefd.net` endpoint hostname |
| Region | `westeurope` |

## 2. Target architecture

```
Browser ──HTTPS──> Azure Front Door Standard (endpoint *.azurefd.net, managed TLS, optional WAF custom rules)
                     │  single route "/*", forwarding protocol HTTP only, no caching
                     ▼
            Public IP pip-minij-gateway-dev (Standard, static, DNS label)
            NSG via service annotation: only service tag AzureFrontDoor.Backend may connect
                     ▼
AKS aks-minij-dev ── namespace "traefik": Traefik (Gateway API provider), Gateway "traefik-gateway", listener "web"
                     ▼
            namespace "app": HTTPRoute (only matches requests carrying header X-Azure-FDID = <our Front Door id>)
              ├─ PathPrefix /api ──> Service server (ClusterIP :80) ──> Deployment server (:8080)
              │                         └─ SA "server" (workload identity) ──CSI──> Key Vault kv-minij-dev-xxxx
              └─ PathPrefix /    ──> Service client (ClusterIP :80) ──> Deployment client (nginx serving SPA)

GitHub Actions (OIDC, environment "dev") ──> ACR acrminijdev (push) ──> helm upgrade into namespace "app"
```

The design choices behind this:

- **Same origin.** The SPA calls `/api/...` relatively, so there is no CORS and no build-time API URL.
- **TLS ends at Front Door.** There is no cert-manager in the cluster; JTL does the same. The Front Door → origin hop is HTTP, which is acceptable for a playground. Section 10 says how to harden it.
- **Two layers keep traffic from bypassing Front Door.** The NSG admits only the `AzureFrontDoor.Backend` service tag, and the HTTPRoute header match on `X-Azure-FDID` rejects traffic from other customers' Front Doors.
- **The platform owns namespaces, service accounts and RBAC (Terraform). The app repo owns workloads, Services and HTTPRoutes (Helm).** This is the JTL split.

## 3. Repository layout (one monorepo)

```
minijourney/
  README.md                      # runbook: deploy, stop/start, teardown
  infra/
    bootstrap.sh                 # Phase 1: provider registration + tfstate storage (az CLI, idempotent)
    backends/dev.json            # state location: -backend-config for both roots, read by bootstrap.sh
    modules/atoms/               # workload-identity, key-vault
    azure/                       # Terraform root 1: Azure resources only
      main.tf provider_azurerm.tf variables.tf local.tf outputs.tf vars/dev.tfvars tests/
      azure_resource_group.tf azure_network.tf azure_aks.tf azure_container_registry.tf
      azure_key_vault.tf azure_front_door.tf azure_front_door_waf.tf
      integration_server.tf integration_github.tf
    cluster/                     # Terraform root 2: in-cluster platform (helm + kubernetes providers)
      main.tf provider_azurerm.tf provider_kubernetes.tf provider_helm.tf variables.tf outputs.tf
      data_azure.tf              # root 1 outputs -> local.azure
      kubernetes_gateway_api.tf kubernetes_traefik.tf kubernetes_app_namespace.tf
      integration_server.tf integration_github.tf
    scripts/
      set-github-vars.sh         # copies terraform outputs into GitHub environment "dev" variables
      verify.sh                  # offline checks
      smoke.sh                   # live acceptance checks
  server/                        # API, Dockerfile
  client/                        # SPA, Dockerfile, nginx.conf
  deploy/helm/app/               # one chart for both workloads
    Chart.yaml values.yaml values/dev.yaml templates/*
  .github/workflows/deploy.yaml
```

There are two Terraform roots on purpose. The `helm` and `kubernetes` providers need a live cluster at plan time, so splitting avoids the chicken-and-egg problem JTL works around with `time_sleep` and `try()`.

## 4. Naming

| Resource | Name |
|---|---|
| Resource group (state) | `rg-minij-tfstate` |
| Storage (state) | `stminijtfstate` (alphanumeric, ≤24, globally unique; add a suffix if taken) |
| Resource group | `rg-minij-dev` |
| VNet / subnet | `vnet-minij-dev` `10.50.0.0/16`, subnet `snet-aks` `10.50.0.0/22` |
| AKS | `aks-minij-dev` (pod CIDR `10.244.0.0/16`, service CIDR `10.51.0.0/16`, DNS `10.51.0.10`) |
| ACR | `acrminijdev` |
| Key Vault | `kv-minij-dev-<4 random chars>` |
| Public IP | `pip-minij-gateway-dev`, DNS label `minij-gw-dev` |
| Identities | `id-minij-server-dev` (pods), `id-minij-github-dev` (CI deploy) |
| Front Door | profile `afd-minij-dev`, endpoint `minij-dev`, origin group `og-gateway`, origin `gateway` |

Tags on everything: `CREATED_BY = <user name>`, `purpose = minijourney`. Colleagues tag their resources this way too.

## 5. Phases

Each phase ends with a checkpoint. Do not start the next phase until the checkpoint passes.

### Phase 1: Bootstrap (`infra/bootstrap.sh`, idempotent)

1. Assert the profile and subscription (guardrail 1).
2. Run `az provider register -n Microsoft.Cdn --wait`.
3. Create `rg-minij-tfstate` and a storage account: Standard_LRS, TLS 1.2, public blob access off, shared-key access **disabled**, blob versioning on. Add container `tfstate`.
4. Grant the signed-in user **Storage Blob Data Contributor** on the storage account (Owner has no data-plane access). Wait about a minute for the grant to propagate.
5. Configure both roots with the backend `azurerm` and `use_azuread_auth = true`, keys `azure.tfstate` and `cluster.tfstate`.

**Checkpoint:** `terraform init` succeeds in both roots.

### Phase 2: Azure resources (`infra/azure`)

Providers: `azurerm` (current major; check the attribute names below against it) and `random`.

- **network.tf:** VNet and `snet-aks`. No NSG on the subnet; AKS manages the LB NSG rules.
- **aks.tf** (`azurerm_kubernetes_cluster`):
  - `sku_tier = "Free"`; leave `kubernetes_version` at the default unless the user sets one; `automatic_upgrade_channel = "patch"`, `node_os_upgrade_channel = "NodeImage"`
  - `oidc_issuer_enabled = true`, `workload_identity_enabled = true`, `local_account_disabled = true`
  - `azure_active_directory_role_based_access_control { azure_rbac_enabled = true, tenant_id = <current> }`
  - `key_vault_secrets_provider { secret_rotation_enabled = true }`
  - `network_profile`: plugin `azure`, `network_plugin_mode = "overlay"`, `network_data_plane = "cilium"`, `network_policy = "cilium"`, the pod and service CIDRs above, `load_balancer_sku = "standard"`, `outbound_type = "loadBalancer"`
  - `default_node_pool`: name `system`, `Standard_B2s`, node count 1, `only_critical_addons_enabled = true`, `vnet_subnet_id`, `temporary_name_for_rotation = "systemtmp"`
  - `identity { type = "SystemAssigned" }`
  - No Container Insights in v1 (cost). It can be added later.
- **User node pool** (`azurerm_kubernetes_cluster_node_pool`): name `workload`, `Standard_D2as_v5`, `mode = "User"`, autoscaling min 1 / max 2, node label `pool=workload`, upgrade `max_surge = "1"`. With the system pool, peak usage is 3 nodes, 6 vCPU, plus 1 surge node.
- **acr.tf:** Basic, `admin_enabled = false`.
- **keyvault.tf:**
  - RBAC authorization on (`rbac_authorization_enabled` in azurerm 4.x; older versions call it `enable_rbac_authorization`), soft delete 7 days, purge protection off
  - a demo secret `demo-secret` from `random_password`. Its value lands in tfstate, which is acceptable here and should be stated in the README.
- **Public IP:** Standard, Static, `domain_name_label = "minij-gw-dev"`, created in `rg-minij-dev`. Traefik's Service adopts it in Phase 3.
- **identity.tf:**
  - `id-minij-server-dev` with federated credential: issuer = AKS `oidc_issuer_url`, subject `system:serviceaccount:app:server`, audience `api://AzureADTokenExchange`.
  - `id-minij-github-dev` with federated credential: issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`, subject for GitHub environment `dev`.
    - **Check the subject format first:** `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`. Repos that use immutable IDs send subjects like `repo:<owner>@<id>/<repo>@<id>:environment:dev` (colleagues' repos in this tenant do). The default is `repo:<owner>/<repo>:environment:dev`.
- **rbac.tf** (role assignments):

| Principal | Role | Scope |
|---|---|---|
| AKS kubelet identity (`kubelet_identity[0].object_id`) | AcrPull | ACR |
| AKS cluster identity (`identity[0].principal_id`) | Network Contributor | `rg-minij-dev` (needed to adopt the PIP and use the subnet) |
| `id-minij-server-dev` | Key Vault Secrets User | Key Vault |
| `id-minij-github-dev` | AcrPush | ACR |
| `id-minij-github-dev` | Azure Kubernetes Service Cluster User Role | AKS |
| `id-minij-github-dev` | Azure Kubernetes Service RBAC Writer | `<aks id>/namespaces/app` |
| `id-minij-github-dev` | Reader | `rg-minij-dev` (so `az acr login` and `aks-set-context` can resolve resources) |
| signed-in user (`data.azurerm_client_config.current.object_id`) | Azure Kubernetes Service RBAC Cluster Admin | AKS |
| signed-in user | Key Vault Secrets Officer | Key Vault |

- **frontdoor.tf:**
  - Profile `Standard_AzureFrontDoor` and endpoint.
  - Origin group with **no health probe**. It has a single origin, and Azure recommends disabling probes in that case; probes would also hit the FDID header check.
  - Load balancing defaults.
  - Origin:
    - `host_name` = the PIP FQDN, `origin_host_header` = the PIP FQDN
    - `http_port = 80`, `https_port = 443`, `certificate_name_check_enabled = true`
    - `enabled = true`, `priority = 1`, `weight = 1000`
  - Route:
    - `patterns_to_match = ["/*"]`, `supported_protocols = ["Http","Https"]`, `https_redirect_enabled = true`
    - `forwarding_protocol = "HttpOnly"`, `link_to_default_domain = true`, no cache block
  - Optional: a WAF policy (Standard SKU allows **custom rules only**; managed rule sets need Premium) with one rate-limit rule, mode Prevention, attached through `azurerm_cdn_frontdoor_security_policy`.
- **outputs.tf:**
  - `resource_group`, `aks_name`, `aks_id`
  - `acr_name`, `acr_login_server`
  - `key_vault_name`
  - `server_identity_client_id`, `github_identity_client_id`
  - `tenant_id`, `subscription_id`
  - `frontdoor_endpoint_hostname`
  - `frontdoor_id` (the profile's `resource_guid`; this is the value Front Door sends in `X-Azure-FDID`)
  - `gateway_pip_name`, `gateway_pip_fqdn`

**Checkpoint:**
- `terraform apply` succeeds.
- `az aks get-credentials -g rg-minij-dev -n aks-minij-dev` followed by `kubelogin convert-kubeconfig -l azurecli` both work, and `kubectl get nodes` shows 2 nodes.
- `az keyvault secret show` on `demo-secret` works for the user.

### Phase 3: In-cluster platform (`infra/cluster`)

Read root 1 outputs with `terraform_remote_state`, and the cluster with `data "azurerm_kubernetes_cluster"`. Configure the `kubernetes` and `helm` providers with:

- `host` and `cluster_ca_certificate` from `kube_config[0]`
- `exec { api_version = "client.authentication.k8s.io/v1beta1", command = "kubelogin", args = ["get-token","--login","azurecli","--server-id","6dae42f8-4368-4678-94ff-3960e28e3630"] }`

This requires `kubelogin` on PATH and inherits `AZURE_CONFIG_DIR`.

- **traefik.tf:**
  - namespace `traefik`
  - `helm_release` `traefik` from `https://traefik.github.io/charts`, pinned to a current chart version (JTL uses 38.0.1). Values, mirroring JTL `src/kubernetes_gateway.tf`:
    - `providers.kubernetesGateway.enabled = true`, `providers.kubernetesIngress.enabled = false`
    - `gateway.enabled = true`, `gateway.listeners.web.namespacePolicy.from = "All"`
    - `ports.websecure.expose.default = false`
    - `service.type = LoadBalancer` with annotations:
      - `service.beta.kubernetes.io/azure-load-balancer-resource-group: rg-minij-dev`
      - `service.beta.kubernetes.io/azure-pip-name: pip-minij-gateway-dev`
      - `service.beta.kubernetes.io/azure-allowed-service-tags: AzureFrontDoor.Backend`
    - `nodeSelector: { pool: workload }`
    - replicas 1, requests `100m/128Mi`, limits `500m/256Mi`
  - Confirm the chart installs the Gateway API CRDs. If it doesn't, install the standard-channel CRDs first.
- **namespaces.tf:**
  - namespace `app` with label `app.kubernetes.io/part-of=minijourney`
  - ServiceAccount `server` in `app`, annotated `azure.workload.identity/client-id: <server_identity_client_id>`
  - optional: LimitRange with default requests `50m/64Mi`
- **rbac.tf:** the JTL pattern from `src/kubernetes_gateway.tf` and `src/modules/service/azure_rbac.tf`. Azure RBAC for Kubernetes has no data actions for these CRDs.
  - ClusterRole `httproute-writer`: apiGroup `gateway.networking.k8s.io`, resource `httproutes`, all verbs
  - ClusterRole `secretproviderclass-writer`: apiGroup `secrets-store.csi.x-k8s.io`, resource `secretproviderclasses`, all verbs
  - two RoleBindings in `app`, subject `kind: User`, `name: <github identity principal (object) id>`

**Checkpoint:**
- `kubectl -n traefik get svc traefik` shows the external IP of `pip-minij-gateway-dev`.
- `kubectl get gateway -A` shows `traefik-gateway` as Programmed.
- `curl https://<frontdoor_endpoint_hostname>/` returns 404 from Traefik, because no routes exist yet. That is the expected result.
- `curl http://<pip fqdn>/` from your laptop times out (NSG).

### Phase 4: Application code

- **server/**:
  - listens on `:8080`
  - endpoints:
    - `GET /api/healthz` → `200 {"status":"ok"}`
    - `GET /api/hello` → JSON with a message and the server version (from env `APP_VERSION`)
    - `GET /api/secret-check` → reads the file `/mnt/secrets-store/demo-secret`, returns `{"secretMounted": true, "length": n}`; **never return the value**
  - structured JSON logs to stdout; graceful SIGTERM
  - Dockerfile: multi-stage build, distroless or `node:22-alpine` runtime, non-root user
- **client/**:
  - SPA with a page that calls `/api/hello` and `/api/secret-check` (relative URLs) and shows the results
  - Dockerfile: multi-stage build → `nginxinc/nginx-unprivileged:stable-alpine` on port 8080
  - `nginx.conf` with `try_files $uri /index.html;` for SPA routing, long cache headers for hashed assets, no-cache for `index.html`

**Checkpoint:** both images build locally, and the server runs locally with `/api/healthz` returning 200.

### Phase 5: Helm chart (`deploy/helm/app`)

Model it on the account-service chart (`env/helm/accountservice/templates/`).

**values.yaml keys:**
- `image.registry`
- `server.image.{repository,tag}`, `client.image.{repository,tag}`
- `server.serviceAccountName = server`, `server.workloadIdentityClientId`
- `keyVault.{name,tenantId}`
- `frontDoorId`
- `httpRoute.{gatewayName: traefik-gateway, gatewayNamespace: traefik, sectionName: web}`
- `resources`
- `nodeSelector: {pool: workload}`

**Templates:**
- `server-deployment.yaml`:
  - pod label `azure.workload.identity/use: "true"` and `serviceAccountName: server`
  - CSI volume: driver `secrets-store.csi.k8s.io`, `readOnly`, `secretProviderClass: {{ .Release.Name }}-kv`, mounted at `/mnt/secrets-store`
  - readiness and liveness probes on `/api/healthz:8080`
  - `env APP_VERSION={{ .Values.server.image.tag }}`
  - requests `50m/96Mi`, limits `500m/256Mi`
  - securityContext: runAsNonRoot, readOnlyRootFilesystem, drop ALL
- `server-service.yaml`: ClusterIP, port 80 → 8080.
- `client-deployment.yaml` and `client-service.yaml`: same pattern, port 80 → 8080, probes on `/`.
- `secretproviderclass.yaml`: `secrets-store.csi.x-k8s.io/v1`, provider `azure`, parameters `usePodIdentity: "false"`, `clientID: {{ .Values.server.workloadIdentityClientId }}`, `keyvaultName`, `tenantId`, objects = `demo-secret` (type `secret`).
- `httproute.yaml`:

  ```yaml
  apiVersion: gateway.networking.k8s.io/v1
  kind: HTTPRoute
  metadata: { name: {{ .Release.Name }} }
  spec:
    parentRefs:
      - { group: gateway.networking.k8s.io, kind: Gateway, name: {{ .Values.httpRoute.gatewayName }},
          namespace: {{ .Values.httpRoute.gatewayNamespace }}, sectionName: {{ .Values.httpRoute.sectionName }} }
    rules:
      - matches:
          - path: { type: PathPrefix, value: /api }
            headers: [{ type: Exact, name: X-Azure-FDID, value: {{ .Values.frontDoorId | quote }} }]
        backendRefs: [{ name: {{ .Release.Name }}-server, port: 80 }]
      - matches:
          - path: { type: PathPrefix, value: / }
            headers: [{ type: Exact, name: X-Azure-FDID, value: {{ .Values.frontDoorId | quote }} }]
        backendRefs: [{ name: {{ .Release.Name }}-client, port: 80 }]
  ```

  There are no `hostnames`, so the route matches any Host. That keeps a later custom-domain change from touching the chart.

**Checkpoint:**
- `helm lint` passes.
- A **first manual deploy from the laptop** succeeds. Push the images with `az acr login` + `docker push`, then run `helm upgrade --install app deploy/helm/app -n app -f deploy/helm/app/values/dev.yaml --set ... --atomic --wait`.
- Then all four checks pass:
  - `https://<frontdoor host>/` serves the SPA
  - `/api/hello` returns 200
  - `/api/secret-check` returns `secretMounted: true`
  - a deep link like `/some/route` serves the SPA

### Phase 6: CI/CD (`.github/workflows/deploy.yaml`)

1. Create the GitHub repo (if new) and a GitHub **environment** `dev`.
2. Run `infra/scripts/set-github-vars.sh`. It reads `terraform output -json` from `infra/azure` and runs `gh variable set --env dev` for:
   - `AZURE_CLIENT_ID` (github identity), `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
   - `ACR_NAME`, `ACR_LOGIN_SERVER`, `AKS_NAME`, `AKS_RESOURCE_GROUP`
   - `KEY_VAULT_NAME`, `SERVER_IDENTITY_CLIENT_ID`, `FRONTDOOR_ID`

   These are identifiers, not secrets, so no GitHub secrets are needed.
3. Workflow:
   - Trigger: `push` to `main` plus `workflow_dispatch`.
   - `permissions: { id-token: write, contents: read }`; job `environment: dev`; `concurrency: deploy-dev`.
   - Steps:
     1. checkout
     2. `azure/login` (client-id, tenant-id, subscription-id from vars)
     3. `az acr login -n $ACR_NAME`
     4. build and push `server` and `client`, tagged `${{ github.sha }}` (docker buildx)
     5. `azure/use-kubelogin`
     6. `azure/aks-set-context` with `admin: false`, `use-kubelogin: true`
     7. `helm upgrade --install app deploy/helm/app -n app -f deploy/helm/app/values/dev.yaml --set image.registry=$ACR_LOGIN_SERVER --set server.image.tag=$SHA --set client.image.tag=$SHA --set server.workloadIdentityClientId=... --set keyVault.name=... --set keyVault.tenantId=... --set frontDoorId=... --atomic --wait --timeout 5m`
     8. smoke test: `curl -fsS https://<frontdoor host>/api/healthz`
   - Pin third-party actions to commit SHAs (JTL practice).
   - Do not add a GitHub Actions workflow for the Terraform roots in v1. Infra is applied locally by the user.

**Checkpoint:** a commit that changes the `/api/hello` message deploys through Actions, and the new message and `APP_VERSION` show up behind Front Door.

### Phase 7: README runbook

- Prerequisites: `az`, `terraform`, `kubelogin`, `kubectl`, `helm`, `gh`, `docker`, and the `AZURE_CONFIG_DIR` rule.
- Order of first-time setup: bootstrap → azure → cluster → set-github-vars → push.
- **Cost control:**
  - `az aks stop` / `az aks start -g rg-minij-dev -n aks-minij-dev`. Front Door's base fee keeps running.
  - Optional later: an Automation runbook like the one colleagues use in `rg-playground`.
- Rollback: `helm rollback app -n app`, or re-run the workflow on an older commit.
- Teardown, in this order:
  1. `helm uninstall app -n app`
  2. `terraform destroy` in `infra/cluster`
  3. `terraform destroy` in `infra/azure`
  4. delete `rg-minij-tfstate` manually
- Note that the Key Vault is soft-deleted for 7 days, so the same name can't be reused right away.

## 6. Acceptance criteria (all must pass)

1. `https://<frontdoor host>/` serves the SPA over HTTPS, and `http://` redirects to HTTPS.
2. `https://<frontdoor host>/api/hello` returns 200 JSON with the deployed commit SHA.
3. `/api/secret-check` returns `secretMounted: true`. The secret value never appears in logs or responses.
4. A direct request to the gateway public IP or FQDN from the internet does not connect (NSG).
5. A request that reaches Traefik without the correct `X-Azure-FDID` gets 404. Test from inside the cluster: `kubectl run curl --rm -it --image=curlimages/curl -- curl -i http://traefik.traefik.svc/api/healthz` → 404.
6. A push to `main` builds, pushes and deploys without stored Azure credentials (OIDC only).
7. The GitHub identity can't touch other namespaces: `kubectl auth can-i create deployments -n default --as=<github identity object id>` → no.
8. Nothing outside `rg-minij-dev` and `rg-minij-tfstate` was created or changed, apart from the `Microsoft.Cdn` provider registration and the AKS-managed `MC_rg-minij-dev_*` group.
9. Peak vCPU stays at 8 or less (3 nodes + 1 surge), within the subscription's limit of 10.

## 7. Expected monthly cost (rough estimate, westeurope, cluster running 24/7)

| Item | Estimate |
|---|---|
| AKS Free tier control plane | €0 |
| `system` B2s ×1 | ~€35 |
| `workload` D2as_v5 ×1 (×2 at peak) | ~€70–140 |
| Front Door Standard base + light traffic | ~€35 |
| ACR Basic, Key Vault, Standard public IP, state storage | ~€10 |
| **Total** | **~€150–220** |

Stopping the cluster outside working hours removes most of the node cost.

## 8. Known pitfalls

- **Role assignment propagation** takes 1–5 minutes. Retry `kubectl` or `helm` permission errors before debugging. If Phase 3 fails with "Forbidden", the user's RBAC Cluster Admin grant is usually still propagating.
- **The Traefik Service can't adopt the PIP** if the cluster identity lacks Network Contributor on `rg-minij-dev`. Check `kubectl -n traefik describe svc traefik` for events.
- **`azure-allowed-service-tags`** replaces the default allow-Internet rule on the LB NSG. If Front Door returns 502/504, check the NSG in `MC_rg-minij-dev_*`.
- **Front Door propagation.** A new endpoint or route can take 5–15 minutes to serve; a 404 from `azurefd.net` during that time is normal.
- **Workload identity.** The pod label `azure.workload.identity/use: "true"` must be on the **pod template**, not the Deployment metadata. The SA annotation holds the client id; the Key Vault grant goes to the identity's principal id.
- **GitHub OIDC subject mismatch** shows up as `AADSTS700213`. Compare the federated credential subject with the `sub` claim (see Phase 2).
- **The B2s system node** is small. Keep app pods off it (`only_critical_addons_enabled` taints it) and put Traefik on `pool: workload`.

## 9. Out of scope for v1

- APIM, ExternalDNS and private DNS
- hub/firewall/AVNM and a private cluster
- qa/prod environments, PR preview namespaces and PIM
- Managed Prometheus/Grafana and Container Insights
- a Terraform CI pipeline
- databases

## 10. Next steps after v1, in order of value

1. Add a custom domain on Front Door (managed certificate) and set the HTTPRoute `hostnames`.
2. Switch the Front Door → origin hop to HTTPS:
   - add a cert on the Traefik `websecure` listener (cert-manager DNS-01) and the forwarding protocol `HttpsOnly`
   - or move to Premium + Private Link if the policy is ever relaxed (JTL's design)
3. Add Container Insights with a cost-scoped data collection rule, and Azure Monitor alerts on pod restarts.
4. Add a GitHub Actions plan/apply workflow for `infra/` with a separate plan identity (read-only) and apply identity, as JTL core-infra does.
5. Add a second environment through a `prod.tfvars` file, with its own state key and GitHub environment.
