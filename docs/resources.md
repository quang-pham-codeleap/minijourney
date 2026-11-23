# Every resource in minijourney, and why it exists

A learning guide. Each resource has its own section with the same parts:

- **Code**: where it is declared, linked to the line, with its Terraform address.
- **What it is**: the thing itself, in plain words.
- **Problem it solves**: why the setup would break or be worse without it.
- **In minijourney**: how it is configured here, and in which file.
- **Good to know**: gotchas, limits, and links to related resources.

The Terraform address (for example `module.key_vault.azurerm_key_vault.default`) is the name Terraform uses for a resource in plans and state. `terraform state show '<address>'`, run in the root that declares it, prints what Azure actually created. Resources that AKS or the Traefik chart create on their own have no declaration, so their **Code** line points at the setting that makes them appear. Line numbers match the code as of 2026-11-21. If a link lands a few lines off, search the file for the address.

Read it alongside [architecture.html](architecture.html) (the picture) and [k8s-concepts.html](k8s-concepts.html) (the Kubernetes objects the Helm chart creates).

## Contents

1. [The four layers](#the-four-layers)
2. [How the resources work together](#how-the-resources-work-together)
3. [Terraform vocabulary](#terraform-vocabulary)
4. [Bootstrap: before Terraform](#part-1-bootstrap-before-terraform)
5. [Network and edge](#part-2-network-and-edge)
6. [Resources AKS creates by itself](#part-3-resources-aks-creates-by-itself)
7. [Compute: AKS and the registry](#part-4-compute-aks-and-the-registry)
8. [Identities and federated credentials](#part-5-identities-and-federated-credentials)
9. [Role assignments](#part-6-role-assignments)
10. [Secrets](#part-7-secrets)
11. [Inside the cluster: `infra/cluster`](#part-8-inside-the-cluster-infracluster)
12. [What it costs](#what-it-costs)

---

## The four layers

The setup is built in four layers. Each one needs the one before it.

| Order | Layer | Tool | Creates |
|---|---|---|---|
| 1 | [`infra/bootstrap.sh`](../infra/bootstrap.sh) | Azure CLI, run once by hand | A home for Terraform's state |
| 2 | [`infra/azure`](../infra/azure) | Terraform, from your laptop | Everything in Azure: network, Front Door, AKS, registry, vault, identities |
| 3 | [`infra/cluster`](../infra/cluster) | Terraform, from your laptop | The shared platform inside Kubernetes: Gateway API, Traefik, namespace, RBAC |
| 4 | [`deploy/helm/app`](../deploy/helm/app) | Helm (CI) | The app: Deployments, Services, HTTPRoute, SecretProviderClass |

Layers 1–3 change rarely and are owned by "the platform". Layer 4 changes on every push and is owned by "the app". This is a common way to separate core infrastructure from service deployments.

## How the resources work together

The sections below describe each resource on its own. These three sequence diagrams show them working together. Each participant has its own section further down.

### A request: browser to Pod

```mermaid
sequenceDiagram
    autonumber
    actor U as Browser
    participant FD as Front Door endpoint
    participant WAF as WAF policy
    participant LB as Load balancer kubernetes
    participant T as Traefik Gateway
    participant S as Service app-server
    participant P as Pod app-server

    U->>FD: GET https://minij-dev-….azurefd.net/api/hello
    Note over FD: TLS ends here
    FD->>WAF: check the rate limit for this client IP
    WAF-->>FD: allow, under 300 requests per minute
    FD->>LB: HTTP :80 to minij-gw-dev…, adds header X-Azure-FDID
    LB->>T: to a node on :80, then Service traefik to listener web :8000
    Note over LB,T: the NSG on the node NICs admits only AzureFrontDoor.Backend on :80
    Note over T: HTTPRoute app matches path /api and X-Azure-FDID
    Note over T,S: Traefik reads the ready endpoints of Service app-server
    T->>P: forward straight to a Pod IP on port 8080
    P-->>T: 200 JSON with message and version
    T-->>FD: 200
    FD-->>U: 200 over HTTPS
```

A request for any other path takes the same route but matches the `/` rule, which sends it to a Pod behind Service `app-client` (nginx). A request that arrives without the right `X-Azure-FDID` header gets a 404 from Traefik.

Traefik uses the Services only to find Pods: it load-balances across their endpoint IPs itself, so the packet never goes through the ClusterIP. Pod IPs come from the overlay range `10.244.0.0/16`, outside the VNet (see [Azure CNI overlay with Cilium](#feature-azure-cni-overlay-with-cilium)).

### Pod start: how the server gets its secret

```mermaid
sequenceDiagram
    autonumber
    participant API as AKS API server
    participant K as kubelet on a workload node
    participant CSI as Secrets Store CSI driver
    participant E as Entra ID
    participant KV as Key Vault
    participant ACR as Container registry
    participant P as Server container

    API->>K: Pod app-server scheduled on this node
    K->>API: TokenRequest for ServiceAccount app/server
    API-->>K: token signed with the cluster's OIDC issuer key
    K->>CSI: mount volume for SecretProviderClass app-kv, with the token
    CSI->>E: exchange the token for id-minij-server-dev
    Note over E: federated credential checks issuer, subject system:serviceaccount:app:server and audience
    E-->>CSI: Entra access token
    CSI->>KV: GET demo-secret
    Note over KV: allowed by role Key Vault Secrets User
    KV-->>CSI: secret value
    CSI-->>K: file /mnt/secrets-store/demo-secret
    K->>ACR: pull minijourney/server:SHA as the kubelet identity
    Note over ACR: allowed by role AcrPull
    ACR-->>K: image layers
    K->>P: start as UID 65532, read-only root filesystem
    K->>P: readiness probe GET /api/healthz
    P-->>K: 200, the Service starts sending traffic
```

The kubelet mounts volumes before it starts containers. So if the secret can't be read, the Pod stays in `ContainerCreating` with a `FailedMount` event, and the app never starts with a missing secret.

### A deploy: push to main

```mermaid
sequenceDiagram
    autonumber
    actor Dev as You
    participant GH as GitHub Actions
    participant E as Entra ID
    participant ACR as Container registry
    participant API as AKS API server
    participant C as Deployment controller and scheduler
    participant K as kubelet
    participant FD as Front Door

    Dev->>GH: git push to main, touching server/, client/ or deploy/helm/
    Note over GH: job deploy runs in environment dev, names and ids come from GitHub variables
    GH->>E: GitHub OIDC token for this repo, environment dev
    Note over E: federated credential on id-minij-github-dev
    E-->>GH: Azure token for id-minij-github-dev
    GH->>ACR: push images server and client tagged with the commit SHA
    Note over ACR: allowed by role AcrPush
    GH->>API: helm upgrade --install app into namespace app
    Note over API: Azure RBAC Writer on namespace app, plus Kubernetes RBAC for HTTPRoute and SecretProviderClass
    API->>C: Deployments now point at the new image tag
    C->>K: new ReplicaSet, new Pods placed on workload nodes
    K->>ACR: pull the new images
    K-->>API: new Pods Ready, old Pods stopped
    API-->>GH: helm --wait sees the rollout finish
    Note over GH,API: if not Ready within 5 minutes, --atomic rolls back to the previous revision
    GH->>FD: smoke test GET /api/hello
    FD-->>GH: 200 with version equal to the commit SHA
```

CI never runs Terraform. `id-minij-github-dev` trusts only the `dev` environment, and may only push images and write in namespace `app`. Infrastructure changes are applied from a laptop, as the person applying them.

`deploy/deploy-local.sh` runs the same `helm upgrade` from a laptop. It builds the images in ACR with `az acr build` instead of on the GitHub runner, and logs in with your Azure CLI session instead of OIDC.

---

## Terraform vocabulary

| Term | Meaning here |
|---|---|
| Resource | Something Terraform creates and owns, e.g. `azurerm_key_vault`. Destroying the root deletes it. |
| Data source | Something Terraform only *reads*, e.g. [`data.azurerm_client_config.current`](../infra/azure/provider_azurerm.tf#L19) (who is running Terraform) or [`data.http.gateway_api_crds`](../infra/cluster/kubernetes_gateway_api.tf#L4) (a download). |
| Root module | A folder you run `terraform apply` in. There are two: `infra/azure` and `infra/cluster`. |
| State | A JSON file mapping each resource in code to the real object in Azure. Without it Terraform would try to create everything again. |
| Backend | Where a root keeps its state. Both use `azurerm` (a blob in Azure Storage), configured from [`infra/backends/dev.json`](../infra/backends/dev.json) plus the `backend` block in each root's `main.tf` ([`infra/azure/main.tf:22`](../infra/azure/main.tf#L22), [`infra/cluster/main.tf:27`](../infra/cluster/main.tf#L27)). |
| Provider | A plugin that talks to one API: `azurerm`, `kubernetes`, `helm`, `random`, `time`, `http`. |
| Module | A reusable folder of resources. [`infra/modules/atoms/key-vault`](../infra/modules/atoms/key-vault) and [`infra/modules/atoms/workload-identity`](../infra/modules/atoms/workload-identity) are called from `infra/azure`. |
| Remote state | `infra/cluster` reads the outputs of `infra/azure` ([`infra/cluster/data_azure.tf:9`](../infra/cluster/data_azure.tf#L9)), so names like namespace `app` are defined in one place. |
| Plan / apply | A plan lists the changes. Applying a *saved* plan (`-out=azure.tfplan`) makes exactly those changes and nothing else. |
| Why two roots? | The `kubernetes` and `helm` providers connect to the cluster while planning. The cluster doesn't exist until `infra/azure` has been applied, so they can't share a root. |

---

## Part 1. Bootstrap: before Terraform

Terraform stores what it created in a **state file**. That file needs a home before the first `terraform init`, so `infra/bootstrap.sh` creates it with the Azure CLI, in `rg-minij-tfstate`. The script is idempotent: running it twice changes nothing.

`infra/scripts/destroy.sh` deletes everything in `rg-minij-dev` but keeps this part, so the stack can be rebuilt with two `terraform apply` runs.

### Resource provider registration `Microsoft.Cdn`

**Code.** [`infra/bootstrap.sh:40`](../infra/bootstrap.sh#L40), `az provider register`. Not in Terraform.

**What it is.** Azure services are grouped into *resource providers* (`Microsoft.Compute`, `Microsoft.Storage`, `Microsoft.Cdn`, ...). A subscription must register a provider before it can create resources of that kind.

**Problem it solves.** Front Door lives in `Microsoft.Cdn`. In a fresh subscription that provider is often not registered, and creating Front Door fails with `MissingSubscriptionRegistration`.

**In minijourney.** `az provider register -n Microsoft.Cdn --wait` in `infra/bootstrap.sh`. It is the only subscription-wide change the project makes.

**Good to know.** Registration is free and harmless, but it applies to the whole subscription, not one resource group. Terraform's `azurerm` provider can auto-register providers; this setup does it once in the script instead, so the change is visible.

### Resource group `rg-minij-tfstate`

**Code.** [`infra/bootstrap.sh:47`](../infra/bootstrap.sh#L47), `az group create`. The name comes from [`infra/backends/dev.json:3`](../infra/backends/dev.json#L3). Not in Terraform.

**What it is.** A resource group is a folder for Azure resources. Everything in Azure lives in exactly one group, and deleting the group deletes everything in it.

**Problem it solves.** The state must outlive the infrastructure it describes. Keeping it in its own group means `terraform destroy` on the app can never delete its own state.

**In minijourney.** Created by `infra/bootstrap.sh` in westeurope, tagged `CREATED_BY` and `purpose=minijourney`. Its name comes from `infra/backends/dev.json`.

**Good to know.** The teardown section of the README deletes this group last and by hand, after both Terraform roots are destroyed.

### Storage account `stminijtfstate`

**Code.** [`infra/bootstrap.sh:55`](../infra/bootstrap.sh#L55) creates it with the security settings, [`infra/bootstrap.sh:67`](../infra/bootstrap.sh#L67) turns on versioning. The name comes from [`infra/backends/dev.json:4`](../infra/backends/dev.json#L4). Not in Terraform.

**What it is.** Azure Storage: a service for blobs (files), queues, tables and file shares. A storage account is one named instance of it.

**Problem it solves.** Terraform state has to be shared (you today, CI later), durable, and protected. A local `terraform.tfstate` file on a laptop is none of those.

**In minijourney.**
- `Standard_LRS` (three copies in one datacenter), `StorageV2`.
- Shared-key access **off**: nobody can use the account's master keys; every request must carry an Entra ID token.
- Public blob access **off**, HTTPS only, minimum TLS 1.2.
- Blob versioning **on**: every write to the state keeps the previous version.

**Good to know.** Storage account names are global across all of Azure, 3–24 lowercase letters and digits. If the name is taken, the script stops and tells you to change `infra/backends/dev.json`. Versioning is your undo button: if a run corrupts the state, restore the previous blob version in the portal.

### Blob container `tfstate`

**Code.** [`infra/bootstrap.sh:86`](../infra/bootstrap.sh#L86). The blob names are the backend `key` in [`infra/azure/main.tf:23`](../infra/azure/main.tf#L23) and [`infra/cluster/main.tf:28`](../infra/cluster/main.tf#L28).

**What it is.** A container is a folder inside a storage account that holds blobs.

**Problem it solves.** Gives both Terraform roots one place for their state files.

**In minijourney.** Holds two blobs: `azure.tfstate` (root `infra/azure`) and `cluster.tfstate` (root `infra/cluster`). The blob name is the `key` in each root's `main.tf`.

**Good to know.** Terraform takes a **blob lease** on the state file during a plan or apply. That is the state lock: a second run waits or fails with "state blob is already locked" instead of corrupting the file. If a run crashes, the lease expires on its own or can be broken with `terraform force-unlock`.

### Role assignment: Storage Blob Data Contributor (you)

**Code.** [`infra/bootstrap.sh:76`](../infra/bootstrap.sh#L76), `az role assignment create`. Not in Terraform.

**What it is.** Permission for your user to read and write blobs in `stminijtfstate`.

**Problem it solves.** With shared keys disabled, being Owner of the subscription is not enough to read blob *data*. Azure separates the control plane (manage the account) from the data plane (read the files), and data-plane access needs its own role.

**In minijourney.** Granted by `infra/bootstrap.sh` to the signed-in user, then the script waits 60 s for it to propagate.

**Good to know.** Role assignments can take 1–5 minutes to take effect. A `403 AuthorizationPermissionMismatch` right after granting is normal; wait and retry.

---

## Part 2. Network and edge

These resources get a request from a browser to the cluster's front door, and stop anything else from getting in. Files: `infra/azure/azure_resource_group.tf`, `azure_network.tf`, `azure_front_door.tf`, `azure_front_door_waf.tf`.

### Resource group `rg-minij-dev`

**Code.** `azurerm_resource_group.main` in [`infra/azure/azure_resource_group.tf:1`](../infra/azure/azure_resource_group.tf#L1). The delete guard is in [`infra/azure/provider_azurerm.tf:13`](../infra/azure/provider_azurerm.tf#L13).

**What it is.** The folder for every app resource in the `dev` environment.

**Problem it solves.** One place to see, tag, bill and delete the whole environment.

**In minijourney.** Named `rg-${prefix}-${environment}`. The `azurerm` provider has `prevent_deletion_if_contains_resources = true`, so Terraform refuses to delete the group if something it doesn't manage is still inside.

**Good to know.** AKS creates a *second* group for its machines (see [Part 3](#part-3-resources-aks-creates-by-itself)). Cost reports should look at both.

### Virtual network `vnet-minij-dev`

**Code.** `azurerm_virtual_network.main` in [`infra/azure/azure_network.tf:1`](../infra/azure/azure_network.tf#L1).

**What it is.** A private network in Azure, like a home LAN in the cloud. Resources inside it talk over private IPs.

**Problem it solves.** The nodes need addresses to talk to each other and to the load balancer, without being directly reachable from the internet.

**In minijourney.** Address space `10.50.0.0/16` (65,536 addresses).

**Good to know.** Choose VNet ranges that don't overlap with networks you may later connect via peering or VPN. Larger setups plan these ranges up front, one block per environment.

### Subnet `snet-aks`

**Code.** `azurerm_subnet.aks` in [`infra/azure/azure_network.tf:11`](../infra/azure/azure_network.tf#L11). The node pools join it at [`infra/azure/azure_aks.tf:44`](../infra/azure/azure_aks.tf#L44) and [`infra/azure/azure_aks.tf:81`](../infra/azure/azure_aks.tf#L81).

**What it is.** A slice of the VNet. Every NIC (network card) attaches to exactly one subnet.

**Problem it solves.** Gives the AKS nodes their private IPs, and a place where network rules can apply.

**In minijourney.** `10.50.0.0/22`: 1,024 addresses, of which Azure reserves 5. No NSG on the subnet itself; AKS manages its own NSG (see [Network security group](#network-security-group-aks-agentpool--nsg)).

**Good to know.** Only **nodes** take addresses here. Because the cluster uses Azure CNI **overlay**, Pods get addresses from a separate range (`10.244.0.0/16`) that never touches the VNet, and Services use `10.51.0.0/16`. Without overlay, every Pod would consume a subnet IP and a /22 would fill up fast.

### Public IP `pip-minij-gateway-dev`

**Code.** `azurerm_public_ip.gateway` in [`infra/azure/azure_network.tf:20`](../infra/azure/azure_network.tf#L20). Traefik's Service adopts it with the annotations at [`infra/cluster/kubernetes_traefik.tf:39`](../infra/cluster/kubernetes_traefik.tf#L39).

**What it is.** A public IPv4 address you own as a resource, with an optional DNS name.

**Problem it solves.** Front Door needs a stable origin address. If AKS chose a random IP for Traefik, every reinstall of Traefik would change it and break Front Door.

**In minijourney.**
- Static, Standard SKU (Standard is required by the Standard load balancer).
- DNS label `minij-gw-dev` → `minij-gw-dev.westeurope.cloudapp.azure.com`. Front Door's origin points at this name.
- Traefik's Kubernetes Service *adopts* the IP with two annotations: `azure-pip-name` (which IP) and `azure-load-balancer-resource-group` (where it lives).

**Good to know.** The IP lives in `rg-minij-dev`, not in AKS's `MC_` group. That is why the AKS identity needs [Network Contributor](#network-contributor--aks-identity-on-rg-minij-dev) on `rg-minij-dev`: otherwise the Traefik Service stays `<pending>` forever.

### Front Door profile `afd-minij-dev`

**Code.** `azurerm_cdn_frontdoor_profile.main` in [`infra/azure/azure_front_door.tf:1`](../infra/azure/azure_front_door.tf#L1). Its `resource_guid` becomes output `frontdoor_id` ([`infra/azure/outputs.tf:65`](../infra/azure/outputs.tf#L65)), which the HTTPRoute matches at [`deploy/helm/app/templates/httproute.yaml:20`](../deploy/helm/app/templates/httproute.yaml#L20).

**What it is.** Azure Front Door is Microsoft's global edge network: points of presence close to users that accept HTTPS, apply rules, optionally cache, and forward to your backend. A profile is the top-level container for one Front Door setup.

**Problem it solves.**
- **TLS**: Front Door provides a valid certificate for its hostname, so the cluster needs no cert-manager and no certificate.
- **Protection**: the WAF and the origin lock-down (only Front Door may reach the IP) keep raw internet traffic away from the cluster.
- **Latency**: users connect to a nearby edge; the long hop to westeurope runs on Microsoft's backbone.

**In minijourney.** `Standard_AzureFrontDoor`. Premium is denied by a policy in the Playground subscription, which also means no Private Link to the origin and no managed WAF rule sets.

**Good to know.** The base fee (~€35/month) runs as long as the profile exists, even when the cluster is stopped. The profile's `resource_guid` is the value Front Door sends in the `X-Azure-FDID` header; the HTTPRoute matches on it.

### Front Door endpoint `minij-dev`

**Code.** `azurerm_cdn_frontdoor_endpoint.main` in [`infra/azure/azure_front_door.tf:8`](../infra/azure/azure_front_door.tf#L8). Output `frontdoor_endpoint_hostname` at [`infra/azure/outputs.tf:69`](../infra/azure/outputs.tf#L69).

**What it is.** A public hostname under `azurefd.net` that belongs to the profile.

**Problem it solves.** Gives users a URL. Routes and the WAF attach to it.

**In minijourney.** Name `minij-dev`; Azure appends a hash, giving something like `minij-dev-<hash>.<zone>.azurefd.net`. Output `frontdoor_endpoint_hostname`; the smoke test calls it.

**Good to know.** A custom domain (e.g. `app.example.com`) would be a separate `azurerm_cdn_frontdoor_custom_domain` resource. The HTTPRoute matches any host, so adding one needs no chart change.

### Front Door origin group `og-gateway`

**Code.** `azurerm_cdn_frontdoor_origin_group.gateway` in [`infra/azure/azure_front_door.tf:16`](../infra/azure/azure_front_door.tf#L16).

**What it is.** A pool of backends ("origins") plus how to balance across them and how to check their health.

**Problem it solves.** Front Door never routes to a single origin directly, always to a group. With several origins (e.g. two regions) the group decides which one gets traffic.

**In minijourney.** One origin, session affinity off, default load-balancing settings, **no health probe**.

**Good to know.** Azure recommends turning probes off for a single-origin group: there is nothing to fail over to, and probes would cost requests. Here they would also be rejected, because probes don't carry the `X-Azure-FDID` header the HTTPRoute requires.

### Front Door origin `gateway`

**Code.** `azurerm_cdn_frontdoor_origin.gateway` in [`infra/azure/azure_front_door.tf:24`](../infra/azure/azure_front_door.tf#L24).

**What it is.** One backend address inside an origin group.

**Problem it solves.** Tells Front Door where the cluster actually is.

**In minijourney.** Host `minij-gw-dev.westeurope.cloudapp.azure.com` (the public IP's DNS name), HTTP port 80, origin host header the same name, priority 1, weight 1000.

**Good to know.** `https_port = 443` and `certificate_name_check_enabled` are set but unused, because the route forwards over HTTP only.

### Front Door route `default`

**Code.** `azurerm_cdn_frontdoor_route.default` in [`infra/azure/azure_front_door.tf:38`](../infra/azure/azure_front_door.tf#L38).

**What it is.** A rule that says: requests for these paths on this endpoint go to that origin group, with these protocol and caching settings.

**Problem it solves.** Connects the public hostname to the backend.

**In minijourney.**
- Pattern `/*` (everything).
- Accepts HTTP and HTTPS; HTTP is **redirected** to HTTPS.
- Forwards to the origin over **HTTP only**: TLS ends at Front Door.
- No cache block, so caching is off; every request reaches nginx or Fastify.

**Good to know.** The edge-to-origin hop is plain HTTP over the internet. For a playground that is accepted (see README "Security notes"). In production you would use HTTPS to the origin or Front Door Premium with Private Link.

### Front Door WAF policy `wafminijdev`

**Code.** `azurerm_cdn_frontdoor_firewall_policy.main[0]` in [`infra/azure/azure_front_door_waf.tf:3`](../infra/azure/azure_front_door_waf.tf#L3). The threshold is `waf_rate_limit_per_minute` in [`infra/azure/variables.tf:95`](../infra/azure/variables.tf#L95).

**What it is.** A web application firewall policy: rules evaluated on every request at the edge, before it reaches your origin.

**Problem it solves.** Stops a single client from flooding the app.

**In minijourney.** Mode `Prevention` (block, don't just log). One custom rule, `RateLimitPerIp`:
- Type `RateLimitRule`, window 1 minute, threshold `waf_rate_limit_per_minute` (300).
- Match condition: client address is **not** in `255.255.255.255/32`, so it matches every request. (A regex `.*` was rejected by Azure because it matches the empty string.)
- Action `Block`.

**Good to know.** The Standard tier allows custom rules only. Managed rule sets (OWASP, bot protection) need Premium. Toggle the whole policy with `waf_enabled`.

### Front Door security policy `waf-default`

**Code.** `azurerm_cdn_frontdoor_security_policy.main[0]` in [`infra/azure/azure_front_door_waf.tf:34`](../infra/azure/azure_front_door_waf.tf#L34). The switch is `waf_enabled` in [`infra/azure/variables.tf:89`](../infra/azure/variables.tf#L89).

**What it is.** The link that attaches a WAF policy to one or more endpoints or domains.

**Problem it solves.** A WAF policy on its own does nothing. The security policy says which hostnames it protects.

**In minijourney.** Attaches `wafminijdev` to the endpoint for pattern `/*`.

**Good to know.** Created only when `waf_enabled = true`, like the policy itself (`count = var.waf_enabled ? 1 : 0`).

---

## Part 3. Resources AKS creates by itself

When AKS starts, it creates and manages a **node resource group** named `MC_rg-minij-dev_aks-minij-dev_westeurope` (AKS's default naming). Terraform doesn't manage anything in it. Don't edit it by hand; AKS overwrites changes, and deleting the cluster deletes the group.

### Node resource group `MC_rg-minij-dev_aks-minij-dev_westeurope`

**Code.** Not declared. AKS creates it with the cluster ([`infra/azure/azure_aks.tf:1`](../infra/azure/azure_aks.tf#L1)). The cluster doesn't set `node_resource_group`, so AKS picks its default name.

**What it is.** A resource group owned by AKS.

**Problem it solves.** Keeps the machine-level plumbing (VMs, disks, load balancer) separate from the resources you manage.

**In minijourney.** Created with the cluster. Contains everything below.

**Good to know.** Costs for the nodes show up here, not in `rg-minij-dev`. Look at both when checking the bill.

### Virtual machine scale sets `aks-system-*-vmss`, `aks-workload-*-vmss`

**Code.** Not declared. AKS creates one per node pool: `default_node_pool` at [`infra/azure/azure_aks.tf:39`](../infra/azure/azure_aks.tf#L39) (system) and `azurerm_kubernetes_cluster_node_pool.workload` at [`infra/azure/azure_aks.tf:76`](../infra/azure/azure_aks.tf#L76).

**What it is.** A VM scale set is a group of identical VMs that can grow or shrink. Each AKS node pool is one scale set; each VM is one Kubernetes node.

**Problem it solves.** The containers need real machines to run on.

**In minijourney.** One per node pool. The cluster autoscaler changes the workload scale set's instance count between 1 and 2.

**Good to know.** `az aks stop` deallocates every VM, which stops their compute billing. Disks and IPs still bill.

### OS disks

**Code.** Not declared. AKS creates one per node, sized for `system_vm_size` ([`infra/azure/variables.tf:66`](../infra/azure/variables.tf#L66)) and `workload_vm_size` ([`infra/azure/variables.tf:72`](../infra/azure/variables.tf#L72)).

**What it is.** A managed disk per node that holds the operating system and the container images it has pulled.

**Problem it solves.** Nodes need somewhere to boot from and cache images.

**In minijourney.** AKS picks the disk type and size. The v6 VM sizes used here attach disks through **NVMe**, not the older SCSI controller.

**Good to know.** Disks keep billing while the cluster is stopped.

### Load balancer `kubernetes`

**Code.** Not declared. AKS creates it because of `load_balancer_sku` and `outbound_type` at [`infra/azure/azure_aks.tf:33`](../infra/azure/azure_aks.tf#L33). The inbound rules come from Traefik's `type = "LoadBalancer"` Service at [`infra/cluster/kubernetes_traefik.tf:36`](../infra/cluster/kubernetes_traefik.tf#L36).

**What it is.** An Azure Standard load balancer: a layer-4 (TCP/UDP) device that spreads connections across VMs.

**Problem it solves.** Two jobs:
- **Inbound**: moves traffic from the gateway public IP to the nodes running Traefik.
- **Outbound**: gives the nodes a way to reach the internet (because `outbound_type = "loadBalancer"`).

**In minijourney.** Created with the cluster for outbound traffic. When Traefik's Service of `type: LoadBalancer` appears, AKS adds a frontend with `pip-minij-gateway-dev` and rules for port 80.

**Good to know.** If the Traefik Service is stuck `<pending>`, run `kubectl -n traefik describe svc traefik`. The events usually say AKS couldn't attach the IP, often a missing Network Contributor grant.

### Network security group `aks-agentpool-*-nsg`

**Code.** Not declared. AKS creates and manages it. The Front Door-only rule comes from the annotation at [`infra/cluster/kubernetes_traefik.tf:42`](../infra/cluster/kubernetes_traefik.tf#L42).

**What it is.** An NSG is a stateful firewall: an ordered list of allow and deny rules by source, destination, port and protocol.

**Problem it solves.** Without it, anyone on the internet could call the gateway IP directly and skip Front Door and its WAF.

**In minijourney.** AKS manages the rules. The annotation `service.beta.kubernetes.io/azure-allowed-service-tags: AzureFrontDoor.Backend` on Traefik's Service replaces the default "allow Internet" rule with "allow only Front Door's backend IP ranges" on port 80. AKS names the rule `k8s-azure-lb_allow_IPv4_<hash>` (priority 500), with the gateway IP as its destination.

The NSG is attached to the **network cards of the nodes** in both scale sets. It is not on `snet-aks` and not on the load balancer: an Azure load balancer has no NSG of its own, so the filtering happens when a packet reaches a node.

**Good to know.** This is the first of two locks. The second is the HTTPRoute's `X-Azure-FDID` match, which rejects other customers' Front Doors (they come from the same IP ranges). If Front Door returns 502/504, check this NSG first.

### Outbound public IP

**Code.** Not declared. AKS creates it because of `outbound_type = "loadBalancer"` at [`infra/azure/azure_aks.tf:34`](../infra/azure/azure_aks.tf#L34).

**What it is.** A second public IP on the load balancer, used as the source address for traffic **leaving** the cluster.

**Problem it solves.** Nodes and Pods need to reach the internet: pulling from ACR, getting Entra ID tokens, reading Key Vault, downloading node updates.

**In minijourney.** Created automatically because `outbound_type = "loadBalancer"`.

**Good to know.** It is not the same IP as the gateway IP. Outbound traffic from all Pods appears to come from this one address.

### Kubelet identity `aks-minij-dev-agentpool`

**Code.** Not declared. AKS creates it. Terraform reads it as `azurerm_kubernetes_cluster.main.kubelet_identity[0]` at [`infra/azure/azure_aks.tf:107`](../infra/azure/azure_aks.tf#L107) to grant AcrPull.

**What it is.** A user-assigned managed identity that AKS creates for the **kubelet**, the agent on every node.

**Problem it solves.** The kubelet pulls images from ACR. It needs an identity to authenticate as, instead of a registry password.

**In minijourney.** Created by AKS in the `MC_` group. Terraform grants it [AcrPull](#acrpull--kubelet-identity-on-the-registry).

**Good to know.** This identity belongs to the *node*, not to Pods. App Pods never use it; they use workload identity (see [Part 5](#part-5-identities-and-federated-credentials)).

### Key Vault add-on identity `azurekeyvaultsecretsprovider-aks-minij-dev`

**Code.** Not declared. AKS creates it because the Key Vault secrets provider add-on is on: `key_vault_secrets_provider` at [`infra/azure/azure_aks.tf:21`](../infra/azure/azure_aks.tf#L21).

**What it is.** A user-assigned managed identity that AKS creates for the Secrets Store CSI driver add-on and attaches to the node scale sets.

**Problem it solves.** It lets the CSI driver read Key Vault as the *node* when a SecretProviderClass sets `useVMManagedIdentity: "true"`. That's the simpler, older way to give the driver access.

**In minijourney.** Created by AKS in the `MC_` group and **unused**. It has no role assignments. The SecretProviderClass uses workload identity instead (`clientID` of `id-minij-server-dev`, [`deploy/helm/app/templates/secretproviderclass.yaml:12`](../deploy/helm/app/templates/secretproviderclass.yaml#L12)).

**Good to know.** Don't grant it access to the vault. It belongs to the nodes, so any SecretProviderClass in any namespace could then read the vault. Workload identity limits access to one ServiceAccount.

---

## Part 4. Compute: AKS and the registry

Files: `infra/azure/azure_aks.tf`, `infra/azure/azure_container_registry.tf`.

### AKS cluster `aks-minij-dev`

**Code.** `azurerm_kubernetes_cluster.main` in [`infra/azure/azure_aks.tf:1`](../infra/azure/azure_aks.tf#L1). The settings below: `sku_tier` [`line 7`](../infra/azure/azure_aks.tf#L7), Entra-only login [`line 14`](../infra/azure/azure_aks.tf#L14) and [`line 16`](../infra/azure/azure_aks.tf#L16), node provisioning [`line 55`](../infra/azure/azure_aks.tf#L55), identity [`line 59`](../infra/azure/azure_aks.tf#L59), ignored version [`line 67`](../infra/azure/azure_aks.tf#L67).

**What it is.** Azure Kubernetes Service: managed Kubernetes. Azure runs the control plane (API server, etcd, scheduler, controllers); you run and pay for the worker nodes.

**Problem it solves.** You get the Kubernetes API without operating etcd, certificates, or control-plane upgrades yourself.

**In minijourney.**
- `sku_tier = "Free"`: no control-plane fee, and no uptime SLA.
- Login only through Entra ID: `local_account_disabled = true`, Azure RBAC for Kubernetes on.
- Node provisioning `Manual`: node pools are defined in Terraform, no Karpenter-style auto-provisioning.
- System-assigned managed identity (see [AKS cluster identity](#aks-cluster-identity-system-assigned)).
- No Container Insights, to save cost.
- `kubernetes_version` is ignored after creation, because patch auto-upgrades move it.

The cluster also turns on several features. Each is a separate concept:

#### Feature: OIDC issuer

**Code.** `oidc_issuer_enabled` at [`infra/azure/azure_aks.tf:12`](../infra/azure/azure_aks.tf#L12). The issuer URL is used at [`infra/azure/integration_server.tf:14`](../infra/azure/integration_server.tf#L14).

**What it is.** A public URL where the cluster publishes the public keys that sign its ServiceAccount tokens (`oidc_issuer_enabled = true`).

**Problem it solves.** Lets something *outside* the cluster, here Entra ID, check that a token really came from this cluster.

**Good to know.** Workload identity doesn't work without it. The URL is an output of the cluster resource and is used as the `issuer` of the server's federated credential.

#### Feature: workload identity

**Code.** `workload_identity_enabled` at [`infra/azure/azure_aks.tf:13`](../infra/azure/azure_aks.tf#L13). The Pod label is at [`deploy/helm/app/templates/server-deployment.yaml:20`](../deploy/helm/app/templates/server-deployment.yaml#L20).

**What it is.** An AKS feature (`workload_identity_enabled = true`) that installs a mutating webhook. For Pods labelled `azure.workload.identity/use: "true"`, it injects environment variables and a projected token file.

**Problem it solves.** Pods can get Azure tokens without any client secret stored in the cluster.

**Good to know.** The label must be on the **Pod template**, not the Deployment. That's a common mistake and is commented in `deploy/helm/app/templates/server-deployment.yaml`.

#### Feature: Key Vault secrets provider

**Code.** `key_vault_secrets_provider` at [`infra/azure/azure_aks.tf:21`](../infra/azure/azure_aks.tf#L21). The volume that uses it is at [`deploy/helm/app/templates/server-deployment.yaml:59`](../deploy/helm/app/templates/server-deployment.yaml#L59).

**What it is.** The managed add-on version of the Secrets Store CSI driver plus its Azure provider (`key_vault_secrets_provider`).

**Problem it solves.** Mounts Key Vault secrets into Pods as files, so the app reads a file and never calls Key Vault itself.

**Good to know.** `secret_rotation_enabled = true` makes the driver re-read secrets periodically (AKS default: every 2 minutes) and update the mounted file.

#### Feature: Azure CNI overlay with Cilium

**Code.** `network_profile` at [`infra/azure/azure_aks.tf:25`](../infra/azure/azure_aks.tf#L25).

**What it is.** The network plugin (`azure`, mode `overlay`) and data plane (`cilium`, eBPF-based).

**Problem it solves.** Pods get IPs from a private overlay range instead of the VNet, so the subnet stays small. Cilium also enforces Kubernetes NetworkPolicies.

**Good to know.** Ranges: Pods `10.244.0.0/16`, Services `10.51.0.0/16`, cluster DNS at `10.51.0.10`. None of these may overlap the VNet `10.50.0.0/16`. No NetworkPolicies are defined yet, so all Pods can talk to each other.

#### Feature: automatic upgrades

**Code.** Both channels at [`infra/azure/azure_aks.tf:9`](../infra/azure/azure_aks.tf#L9). Surge settings at [`infra/azure/azure_aks.tf:49`](../infra/azure/azure_aks.tf#L49) (system) and [`infra/azure/azure_aks.tf:92`](../infra/azure/azure_aks.tf#L92) (workload).

**What it is.** `automatic_upgrade_channel = "patch"` upgrades Kubernetes patch versions (e.g. 1.33.1 → 1.33.4). `node_os_upgrade_channel = "NodeImage"` rolls out new node OS images.

**Problem it solves.** Security fixes arrive without anyone remembering to upgrade.

**Good to know.** Upgrades replace nodes one at a time (`max_surge = 1`): a new node is added, Pods move, the old one is removed. With one replica per app, expect a few seconds of downtime per node.

### System node pool `system`

**Code.** The `default_node_pool` block of `azurerm_kubernetes_cluster.main`, at [`infra/azure/azure_aks.tf:39`](../infra/azure/azure_aks.tf#L39). Size: `system_vm_size` in [`infra/azure/variables.tf:66`](../infra/azure/variables.tf#L66).

**What it is.** The default node pool, created with the cluster. AKS runs its own add-ons here.

**Problem it solves.** Keeps cluster-critical Pods (CoreDNS, metrics-server, Cilium, the CSI driver, konnectivity) separate from app Pods, so a misbehaving app can't starve DNS.

**In minijourney.**
- 1 × `Standard_D2als_v6` (2 vCPU, 4 GB).
- `only_critical_addons_enabled = true` adds the taint `CriticalAddonsOnly=true:NoSchedule`. Only Pods that tolerate it (AKS add-ons) land here.
- `temporary_name_for_rotation = "systemtmp"`: lets Terraform change the VM size by creating a temporary pool, moving Pods, and replacing the original.

**Good to know.** The size was changed twice during the first apply: `Standard_B2s` is not offered to this subscription in westeurope, and the `Basv2` family has 0 vCPU quota. Check with `az vm list-usage -l westeurope` before picking a size.

### Workload node pool `workload`

**Code.** `azurerm_kubernetes_cluster_node_pool.workload` in [`infra/azure/azure_aks.tf:76`](../infra/azure/azure_aks.tf#L76). Size and node counts: [`infra/azure/variables.tf:72`](../infra/azure/variables.tf#L72). Pods pick it with `nodeSelector` in [`deploy/helm/app/values.yaml:44`](../deploy/helm/app/values.yaml#L44) and [`infra/cluster/kubernetes_traefik.tf:46`](../infra/cluster/kubernetes_traefik.tf#L46).

**What it is.** A second pool (`mode = "User"`) for your own Pods.

**Problem it solves.** Gives Traefik and the app somewhere to run, with room to grow.

**In minijourney.**
- `Standard_D2as_v6` (2 vCPU, 8 GB).
- Cluster autoscaler on, 1 to 2 nodes. Terraform ignores `node_count` because the autoscaler owns it.
- Node label `pool=workload`. Traefik and both app Deployments use `nodeSelector: {pool: workload}`.

**Good to know.** Peak vCPU = system 2 + workload 2×2 + 2 for an upgrade surge node = 8, within the subscription's 10-vCPU regional limit.

### Container registry `acrminijdev`

**Code.** `azurerm_container_registry.main` in [`infra/azure/azure_container_registry.tf:3`](../infra/azure/azure_container_registry.tf#L3).

**What it is.** Azure Container Registry: a private Docker/OCI image registry.

**Problem it solves.** The cluster needs to pull the app's images from somewhere private, fast, and without passwords.

**In minijourney.**
- Basic SKU, `admin_enabled = false` (no shared username/password).
- Images `minijourney/server:<sha>` and `minijourney/client:<sha>`, tagged with the Git commit.
- CI pushes with [AcrPush](#acrpush--github-identity-on-the-registry); nodes pull with [AcrPull](#acrpull--kubelet-identity-on-the-registry).

**Good to know.** The name must be globally unique and alphanumeric only, hence no dashes. `deploy/deploy-local.sh` builds images *inside* ACR (`az acr build`), so you don't need Docker on your laptop.

---

## Part 5. Identities and federated credentials

A **managed identity** is an Entra ID principal with no password; Azure handles its credentials. A **federated credential** on it says "trust tokens from this outside issuer, for this exact subject". Together they remove every stored secret from the setup.

Module: `infra/modules/atoms/workload-identity` (identity + one federated credential + role assignments). Used in `infra/azure/integration_server.tf` and `integration_github.tf`.

### AKS cluster identity (system-assigned)

**Code.** The `identity` block of `azurerm_kubernetes_cluster.main`, at [`infra/azure/azure_aks.tf:59`](../infra/azure/azure_aks.tf#L59).

**What it is.** An identity created *with* the cluster and deleted with it (`identity { type = "SystemAssigned" }`).

**Problem it solves.** AKS itself needs to call Azure: create the load balancer, attach public IPs, manage the NSG, use the subnet.

**In minijourney.** Gets [Network Contributor](#network-contributor--aks-identity-on-rg-minij-dev) on `rg-minij-dev`.

**Good to know.** Inside its own `MC_` group AKS already has the rights it needs. The extra grant is only for resources *outside* that group: the subnet and the gateway public IP.

### Managed identity `id-minij-server-dev`

**Code.** `module.server_identity` in [`infra/azure/integration_server.tf:4`](../infra/azure/integration_server.tf#L4). The module creates it at [`infra/modules/atoms/workload-identity/main.tf:4`](../infra/modules/atoms/workload-identity/main.tf#L4), so its address is `module.server_identity.azurerm_user_assigned_identity.default`. Its client id is used at [`infra/cluster/integration_server.tf:8`](../infra/cluster/integration_server.tf#L8) and [`deploy/helm/app/templates/secretproviderclass.yaml:12`](../deploy/helm/app/templates/secretproviderclass.yaml#L12).

**What it is.** A user-assigned managed identity for the server Pod.

**Problem it solves.** The server (through the CSI driver) needs to read Key Vault. User-assigned means the identity exists independently of any Pod: Pods come and go, the identity and its grants stay.

**In minijourney.** Its client id goes into the ServiceAccount annotation `azure.workload.identity/client-id` and into the SecretProviderClass `clientID`.

**Good to know.** Grants: [Key Vault Secrets User](#key-vault-secrets-user--server-identity-on-the-vault). Nothing else, so a compromised server Pod can read secrets but change nothing.

### Federated credential `aks-app-server`

**Code.** Inputs at [`infra/azure/integration_server.tf:12`](../infra/azure/integration_server.tf#L12), resource at [`infra/modules/atoms/workload-identity/main.tf:11`](../infra/modules/atoms/workload-identity/main.tf#L11): `module.server_identity.azurerm_federated_identity_credential.default`. Namespace and ServiceAccount names come from [`infra/azure/local.tf:12`](../infra/azure/local.tf#L12).

**What it is.** A trust rule on `id-minij-server-dev`:
- issuer = the AKS cluster's OIDC issuer URL
- subject = `system:serviceaccount:app:server`
- audience = `api://AzureADTokenExchange`

**Problem it solves.** Lets exactly one Kubernetes ServiceAccount exchange its token for an Entra token as this identity. A Pod in another namespace, or with another ServiceAccount, is refused.

**In minijourney.** `infra/azure/integration_server.tf`. The namespace and ServiceAccount names come from `infra/azure/local.tf`, and `infra/cluster` reads them from outputs, so the two sides can't drift apart.

**Good to know.** The exchange: the Pod's projected token → Entra ID checks the signature against the issuer's public keys and compares issuer, subject and audience → Entra returns an access token for the identity.

### Managed identity `id-minij-github-dev`

**Code.** `module.github_identity` in [`infra/azure/integration_github.tf:12`](../infra/azure/integration_github.tf#L12), created at [`infra/modules/atoms/workload-identity/main.tf:4`](../infra/modules/atoms/workload-identity/main.tf#L4): `module.github_identity.azurerm_user_assigned_identity.default`.

**What it is.** A user-assigned managed identity for GitHub Actions.

**Problem it solves.** CI needs to push images and deploy, with rights limited to exactly that.

**In minijourney.** Grants: [AcrPush](#acrpush--github-identity-on-the-registry), [AKS Cluster User Role](#azure-kubernetes-service-cluster-user-role--github-identity-on-the-cluster), [AKS RBAC Writer on namespace `app`](#azure-kubernetes-service-rbac-writer--github-identity-on-namespace-app), [Reader](#reader--github-identity-on-rg-minij-dev), plus Kubernetes RBAC for two CRDs ([Part 8](#clusterrole-httproute-writer)). The workflow reads its client id from the GitHub environment variable `AZURE_CLIENT_ID`, which [`infra/scripts/set-github-vars.sh`](../infra/scripts/set-github-vars.sh) copies from the Terraform output `github_identity_client_id`, together with every other name the deploy needs.

**Good to know.** Inside Kubernetes, a managed identity appears as a `User` named by its **object id** (`github_identity_principal_id`), which is why the RoleBindings use that value.

### Federated credential `github-dev`

**Code.** Inputs at [`infra/azure/integration_github.tf:20`](../infra/azure/integration_github.tf#L20), resource at [`infra/modules/atoms/workload-identity/main.tf:11`](../infra/modules/atoms/workload-identity/main.tf#L11): `module.github_identity.azurerm_federated_identity_credential.default`. The subject is picked at [`infra/azure/integration_github.tf:5`](../infra/azure/integration_github.tf#L5) from `github_oidc_subject` in [`infra/azure/vars/dev.tfvars:9`](../infra/azure/vars/dev.tfvars#L9).

**What it is.** A trust rule on `id-minij-github-dev`:
- issuer = `https://token.actions.githubusercontent.com`
- subject = `repo:quang-pham-codeleap@173035195/minijourney@1454223792:environment:dev`

**Problem it solves.** CI logs in with GitHub's short-lived OIDC token instead of a client secret. There is nothing in GitHub to leak or rotate.

**In minijourney.** The subject is set by `github_oidc_subject` in `infra/azure/vars/dev.tfvars`. This account sends **immutable-ID** subjects (`owner@id/repo@id`), not the default `repo:owner/repo:...`.

**Good to know.** Only jobs that run in the GitHub **environment** `dev` get a matching token, so a workflow on another environment or a fork can't log in. A subject mismatch shows up in Actions as `AADSTS700213`. Check the format with `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`.

---

## Part 6. Role assignments

A role assignment has three parts: **who** (principal), **what** (role) and **where** (scope). The scope can be a subscription, a resource group, one resource, or, for AKS, one Kubernetes namespace. Roles granted at a scope apply to everything below it.

This part lists the grants Terraform makes. The one bootstrap grant (yours on the state) is in Part 1.

### AcrPull → kubelet identity, on the registry

**Code.** `azurerm_role_assignment.kubelet_acr_pull` in [`infra/azure/azure_aks.tf:104`](../infra/azure/azure_aks.tf#L104).

**Problem it solves.** Nodes can pull app images without a registry password or `imagePullSecrets`.

**Good to know.** If Pods show `ImagePullBackOff` with `401 Unauthorized`, this grant is missing or still propagating.

### Network Contributor → AKS identity, on `rg-minij-dev`

**Code.** `azurerm_role_assignment.aks_network_contributor` in [`infra/azure/azure_aks.tf:112`](../infra/azure/azure_aks.tf#L112).

**Problem it solves.** AKS can attach `pip-minij-gateway-dev` to its load balancer and join nodes to `snet-aks`, both of which live outside its `MC_` group.

**Good to know.** Without it, Traefik's Service stays `EXTERNAL-IP <pending>`.

### Azure Kubernetes Service RBAC Cluster Admin → you, on the cluster

**Code.** `azurerm_role_assignment.user_aks_cluster_admin` in [`infra/azure/azure_aks.tf:121`](../infra/azure/azure_aks.tf#L121). The principal is whoever runs Terraform ([`data.azurerm_client_config.current`](../infra/azure/provider_azurerm.tf#L19)).

**Problem it solves.** Local accounts are disabled and Azure RBAC decides who may do what inside Kubernetes. Being subscription **Owner** gives you no rights inside the cluster; this role does.

**In minijourney.** You use it for `kubectl` (through `kubelogin`) and to apply `infra/cluster`.

**Good to know.** Right after the first apply, `kubectl` and `terraform -chdir=infra/cluster apply` may say `Forbidden` for a few minutes while the grant propagates. Wait and run them again.

### AcrPush → GitHub identity, on the registry

**Code.** Entry `acr_push` at [`infra/azure/integration_github.tf:27`](../infra/azure/integration_github.tf#L27): `module.github_identity.azurerm_role_assignment.default["acr_push"]`. Every entry in that map becomes one role assignment at [`infra/modules/atoms/workload-identity/rbac.tf:2`](../infra/modules/atoms/workload-identity/rbac.tf#L2).

**Problem it solves.** CI can push the images it builds. AcrPush includes pull.

### Azure Kubernetes Service Cluster User Role → GitHub identity, on the cluster

**Code.** Entry `aks_cluster_user` at [`infra/azure/integration_github.tf:32`](../infra/azure/integration_github.tf#L32): `module.github_identity.azurerm_role_assignment.default["aks_cluster_user"]`.

**Problem it solves.** Lets CI run `az aks get-credentials` to fetch a kubeconfig.

**Good to know.** This role grants **nothing** inside Kubernetes. It only hands out the cluster address and CA. What CI may do comes from the next grant.

### Azure Kubernetes Service RBAC Writer → GitHub identity, on namespace `app`

**Code.** Entry `aks_rbac_writer_app` at [`infra/azure/integration_github.tf:37`](../infra/azure/integration_github.tf#L37): `module.github_identity.azurerm_role_assignment.default["aks_rbac_writer_app"]`.

**Problem it solves.** CI can create and update Deployments, Services, ConfigMaps and the like, but only in `app`. It can't touch `traefik`, `kube-system`, or cluster-wide objects.

**In minijourney.** The scope is `<cluster id>/namespaces/app`.

**Good to know.** Azure RBAC for Kubernetes covers built-in types only. HTTPRoutes and SecretProviderClasses are CRDs, so they get plain Kubernetes RBAC in [Part 8](#clusterrole-httproute-writer).

### Reader → GitHub identity, on `rg-minij-dev`

**Code.** Entry `rg_reader` at [`infra/azure/integration_github.tf:41`](../infra/azure/integration_github.tf#L41): `module.github_identity.azurerm_role_assignment.default["rg_reader"]`.

**Problem it solves.** CI can look up resources by name (e.g. the cluster for `aks-set-context`) without being able to change them.

### Key Vault Secrets User → server identity, on the vault

**Code.** Entry `kv_secrets_user` at [`infra/azure/integration_server.tf:20`](../infra/azure/integration_server.tf#L20): `module.server_identity.azurerm_role_assignment.default["kv_secrets_user"]`.

**Problem it solves.** The CSI driver, acting as the server identity, can read secret **values**. It can't list, write or delete them.

### Key Vault Secrets Officer → you, on the vault

**Code.** `module.key_vault.azurerm_role_assignment.admin` in [`infra/modules/atoms/key-vault/rbac.tf:3`](../infra/modules/atoms/key-vault/rbac.tf#L3). The principal is whoever runs Terraform, passed in at [`infra/azure/azure_key_vault.tf:11`](../infra/azure/azure_key_vault.tf#L11).

**Problem it solves.** Whoever runs Terraform (you, on a laptop) needs to write `demo-secret`. With RBAC-mode vaults, owning the vault doesn't give data access; this role does.

**In minijourney.** Followed by a 90 s wait ([`time_sleep`](#time_sleep-rbac_propagation)).

---

## Part 7. Secrets

Files: `infra/azure/azure_key_vault.tf`, `infra/modules/atoms/key-vault/`, `infra/azure/integration_server.tf`.

### Key Vault `kv-minij-dev-xxxx`

**Code.** `module.key_vault` in [`infra/azure/azure_key_vault.tf:4`](../infra/azure/azure_key_vault.tf#L4), resource at [`infra/modules/atoms/key-vault/main.tf:11`](../infra/modules/atoms/key-vault/main.tf#L11): `module.key_vault.azurerm_key_vault.default`. Purge and recover behaviour: [`infra/azure/provider_azurerm.tf:7`](../infra/azure/provider_azurerm.tf#L7).

**What it is.** Azure Key Vault: a managed store for secrets, encryption keys and certificates, with access logging and per-identity permissions.

**Problem it solves.** Secrets stay out of images, Helm values, environment files and Git. Access is granted per identity and can be revoked without redeploying.

**In minijourney.**
- SKU `standard`.
- `rbac_authorization_enabled = true`: access by Azure role assignments, not the older per-vault access policies.
- Soft delete 7 days; purge protection off.
- The provider never purges on destroy and recovers a soft-deleted vault with the same name.

**Good to know.** After `terraform destroy`, the vault sits soft-deleted for 7 days and its name stays reserved. That is why the name has a random suffix.

### `random_string` suffix

**Code.** `module.key_vault.random_string.suffix` in [`infra/modules/atoms/key-vault/main.tf:5`](../infra/modules/atoms/key-vault/main.tf#L5).

**What it is.** A Terraform resource that generates a random string once and keeps it in state.

**Problem it solves.** Vault names are global across Azure. A fixed name would collide with your own soft-deleted vault after a destroy and re-create.

**In minijourney.** 4 lowercase letters and digits, appended to `kv-minij-dev-`.

**Good to know.** The value only changes if the resource is replaced, so the vault keeps its name across applies.

### `time_sleep` rbac_propagation

**Code.** `module.key_vault.time_sleep.rbac_propagation` in [`infra/modules/atoms/key-vault/rbac.tf:11`](../infra/modules/atoms/key-vault/rbac.tf#L11). The `id` output that waits for it: [`infra/modules/atoms/key-vault/outputs.tf:1`](../infra/modules/atoms/key-vault/outputs.tf#L1).

**What it is.** A Terraform resource from the `time` provider that waits a fixed time when created.

**Problem it solves.** The Secrets Officer grant takes time to spread. Writing a secret straight after granting can fail with `403 Forbidden`.

**In minijourney.** 90 s after `azurerm_role_assignment.admin`. The vault module's `id` output depends on it, so anything that uses the vault waits automatically.

**Good to know.** Sleeps are a blunt tool, but there is no API to ask "has this grant propagated yet?".

### `random_password` demo_secret

**Code.** `random_password.demo_secret` in [`infra/azure/integration_server.tf:29`](../infra/azure/integration_server.tf#L29).

**What it is.** A Terraform resource that generates a random password once.

**Problem it solves.** Gives the demo a real secret to mount, without anyone typing one.

**In minijourney.** 32 characters, no special characters.

**Good to know.** The value is stored in the Terraform state (protected: Entra ID-only blob access). That is acceptable for a playground. For real secrets, create them outside Terraform (portal, CLI, or the owning service) so they never enter the state.

### Key Vault secret `demo-secret`

**Code.** `azurerm_key_vault_secret.demo` in [`infra/azure/integration_server.tf:34`](../infra/azure/integration_server.tf#L34). Mounted through [`deploy/helm/app/values.yaml:31`](../deploy/helm/app/values.yaml#L31) and [`deploy/helm/app/templates/secretproviderclass.yaml:19`](../deploy/helm/app/templates/secretproviderclass.yaml#L19), read by the server at [`server/src/app.ts:29`](../server/src/app.ts#L29).

**What it is.** One named secret value in the vault.

**Problem it solves.** Proves the full chain works: vault → workload identity → CSI driver → file in the Pod.

**In minijourney.** Listed in `keyVault.secrets` in `deploy/helm/app/values.yaml`. The server Pod sees it at `/mnt/secrets-store/demo-secret`. `/api/secret-check` reports only whether it exists and its length, never the value.

---

## Part 8. Inside the cluster: `infra/cluster`

This root installs the shared platform that the app chart relies on. It uses the `kubernetes` and `helm` providers, which log in with `kubelogin` through your Azure CLI session. Files: `infra/cluster/*.tf`.

### Gateway API CRDs

**Code.** `data.http.gateway_api_crds` downloads the bundle ([`infra/cluster/kubernetes_gateway_api.tf:4`](../infra/cluster/kubernetes_gateway_api.tf#L4)), `kubernetes_manifest.gateway_api["<kind>/<name>"]` applies each manifest ([`infra/cluster/kubernetes_gateway_api.tf:22`](../infra/cluster/kubernetes_gateway_api.tf#L22)). Version: `gateway_api_version` in [`infra/cluster/variables.tf:1`](../infra/cluster/variables.tf#L1).

**What it is.** CustomResourceDefinitions add new object types to the Kubernetes API. The Gateway API is the successor to Ingress, with types like `GatewayClass`, `Gateway` and `HTTPRoute`.

**Problem it solves.** Kubernetes doesn't ship Gateway API types. Recent Traefik charts don't install them either, so without these CRDs the HTTPRoute in the app chart would fail with "no matches for kind HTTPRoute".

**In minijourney.** `infra/cluster/kubernetes_gateway_api.tf`. A `data "http"` source downloads `standard-install.yaml` for v1.6.1 (`gateway_api_version`). Every manifest in it becomes one `kubernetes_manifest` resource. The bundle also contains an upstream ValidatingAdmissionPolicy that guards safe CRD upgrades.

**Good to know.** "Standard channel" means types and fields the project has declared stable. In v1.6.1 that bundle holds 10 CRDs: `GatewayClass`, `Gateway`, `HTTPRoute`, `GRPCRoute`, `ReferenceGrant`, `BackendTLSPolicy`, `ListenerSet`, `TCPRoute`, `TLSRoute` and `UDPRoute`. minijourney uses only the first three. Fields still in development need the separate experimental bundle.

### Namespace `traefik`

**Code.** `kubernetes_namespace_v1.traefik` in [`infra/cluster/kubernetes_traefik.tf:1`](../infra/cluster/kubernetes_traefik.tf#L1).

**What it is.** A namespace is a folder for Kubernetes objects. Names must be unique within a namespace, and RBAC and quotas can apply per namespace.

**Problem it solves.** Keeps the gateway apart from the app, so CI (which can write only in `app`) can't break it.

### Helm release `traefik`

**Code.** `helm_release.traefik` in [`infra/cluster/kubernetes_traefik.tf:57`](../infra/cluster/kubernetes_traefik.tf#L57). Its values are `local.traefik_values` at [`infra/cluster/kubernetes_traefik.tf:9`](../infra/cluster/kubernetes_traefik.tf#L9); the chart version is `traefik_chart_version` in [`infra/cluster/variables.tf:7`](../infra/cluster/variables.tf#L7).

**What it is.** A Helm release is one installed instance of a chart, with a revision history. Traefik is a reverse proxy and Gateway API implementation.

**Problem it solves.** Something must receive traffic from the load balancer and route it to the right Service by path and header. That is Traefik's job.

**In minijourney.**
- Chart `traefik` 42.1.3 from `https://traefik.github.io/charts`, 1 replica.
- Ingress provider off, Gateway API provider on.
- Port `websecure` (443) not exposed, because TLS ends at Front Door.
- Service `type: LoadBalancer` with the three annotations that adopt the static IP and restrict the NSG to Front Door.
- `nodeSelector: {pool: workload}`; requests 100m CPU / 128Mi, limits 500m / 256Mi.
- `atomic = true` and `wait = true`: Terraform waits until the Service has its IP and rolls back if the install fails.

**Good to know.** With one replica, a Traefik restart drops traffic for a few seconds. Production would run two or more with a PodDisruptionBudget.

### Gateway `traefik-gateway`

**Code.** Not a Terraform resource. The Traefik chart creates it from the `gateway` values at [`infra/cluster/kubernetes_traefik.tf:20`](../infra/cluster/kubernetes_traefik.tf#L20). The app's HTTPRoute attaches to it at [`deploy/helm/app/templates/httproute.yaml:9`](../deploy/helm/app/templates/httproute.yaml#L9).

**What it is.** A Gateway is a listener: "accept HTTP on port X for these routes". It belongs to the platform team; HTTPRoutes from app teams attach to it.

**Problem it solves.** Separates *who runs the entry point* (platform) from *who decides the routes* (app).

**In minijourney.** Created by the Traefik chart (`gateway.enabled = true`) in namespace `traefik`. Listener `web` on port 8000 (the chart default: Traefik's `web` entry point), `namespacePolicy.from = All`, so routes from any namespace may attach. The Traefik Service maps the public port 80 to it. The app's HTTPRoute references it with `parentRefs` and `sectionName: web`.

**Good to know.** Check it with `kubectl get gateway -A`; `PROGRAMMED=True` means Traefik has accepted it.

### Namespace `app`

**Code.** `kubernetes_namespace_v1.app` in [`infra/cluster/kubernetes_app_namespace.tf:5`](../infra/cluster/kubernetes_app_namespace.tf#L5). The name comes from [`infra/azure/local.tf:12`](../infra/azure/local.tf#L12).

**What it is.** The namespace for the app's workloads.

**Problem it solves.** Gives CI a fenced area: its Azure RBAC and Kubernetes RBAC are scoped to `app` only.

**In minijourney.** `infra/cluster/kubernetes_app_namespace.tf`. Labelled `app.kubernetes.io/part-of: minijourney`. The name comes from `infra/azure/local.tf`.

**Good to know.** The platform owns the namespace; the chart owns what's inside. That's why the namespace is in Terraform, not in the chart.

### LimitRange `defaults`

**Code.** `kubernetes_limit_range_v1.app_defaults` in [`infra/cluster/kubernetes_app_namespace.tf:15`](../infra/cluster/kubernetes_app_namespace.tf#L15).

**What it is.** A namespace policy that sets default resource requests or limits for containers that don't set their own.

**Problem it solves.** A container with no CPU or memory request is treated as needing nothing. The scheduler might pack too many on a small node. The LimitRange fills in sane defaults.

**In minijourney.** In `app`: default requests 50m CPU and 64Mi memory per container.

**Good to know.** Both app containers already set their own requests in `values.yaml`, so this is a safety net only.

### ServiceAccount `server`

**Code.** `kubernetes_service_account_v1.server` in [`infra/cluster/integration_server.tf:3`](../infra/cluster/integration_server.tf#L3). The server Pod uses it at [`deploy/helm/app/templates/server-deployment.yaml:24`](../deploy/helm/app/templates/server-deployment.yaml#L24).

**What it is.** A ServiceAccount is the identity a Pod runs as inside Kubernetes. The API server signs tokens for it.

**Problem it solves.** It is the Kubernetes half of workload identity: its token is what Entra ID trusts through the [federated credential](#federated-credential-aks-app-server).

**In minijourney.** `infra/cluster/integration_server.tf`, in `app`, annotated `azure.workload.identity/client-id: <server identity client id>`. The server Deployment sets `serviceAccountName: server`.

**Good to know.** It's created by Terraform, not the chart, because its name is baked into the federated credential subject. If the chart could rename it, workload identity would silently break.

### ClusterRole `httproute-writer`

**Code.** `kubernetes_cluster_role_v1.httproute_writer` in [`infra/cluster/integration_github.tf:5`](../infra/cluster/integration_github.tf#L5).

**What it is.** A ClusterRole is a named set of Kubernetes permissions (API group + resource + verbs). "Cluster" means it's defined cluster-wide, not that its grant is.

**Problem it solves.** Azure RBAC Writer doesn't cover CRDs. Without this, `helm upgrade` from CI would fail creating the HTTPRoute.

**In minijourney.** `infra/cluster/integration_github.tf`. All verbs on `httproutes` in `gateway.networking.k8s.io`.

### ClusterRole `secretproviderclass-writer`

**Code.** `kubernetes_cluster_role_v1.secretproviderclass_writer` in [`infra/cluster/integration_github.tf:17`](../infra/cluster/integration_github.tf#L17).

**What it is.** Same idea, for `secretproviderclasses` in `secrets-store.csi.x-k8s.io`.

**Problem it solves.** Lets CI create and update the SecretProviderClass in the chart.

### RoleBindings `github-deploy-httproute-writer`, `github-deploy-secretproviderclass-writer`

**Code.** `kubernetes_role_binding_v1.github_crd_writers["httproute-writer"]` and `["secretproviderclass-writer"]`, both from [`infra/cluster/integration_github.tf:36`](../infra/cluster/integration_github.tf#L36). The subject is output `github_identity_principal_id` ([`infra/azure/outputs.tf:30`](../infra/azure/outputs.tf#L30)).

**What it is.** A RoleBinding grants a Role or ClusterRole to a subject **inside one namespace**.

**Problem it solves.** Gives the GitHub identity the two CRD permissions, but only in `app`.

**In minijourney.** `infra/cluster/integration_github.tf`. Namespace `app`, subject `kind: User`, name = the GitHub identity's object id.

**Good to know.** ClusterRole + RoleBinding is the standard pattern for "define once, grant per namespace". A ClusterRoleBinding would grant it everywhere.

---

## What it costs

Rough list prices for westeurope with the cluster running 24/7. These are estimates, not quotes. See `PLAN.md` section 7.

| Item | Billed | Approx. per month |
|---|---|---|
| Workload node(s), D2as_v6 | Per second while running | ~€65 per node |
| System node, D2als_v6 | Per second while running | ~€55 |
| Front Door Standard base fee | Hourly, even with the cluster stopped | ~€35 |
| Load balancer + 2 public IPs | Hourly | ~€20 |
| OS disks | Hourly, even with the cluster stopped | ~€10 |
| ACR Basic | Daily | ~€5 |
| AKS control plane (Free tier) | Free | €0 |
| Key Vault, WAF rule, state storage, traffic | Per use | Cents |

`az aks stop -g rg-minij-dev -n aks-minij-dev` stops node billing. Front Door, the public IPs and the disks keep charging until you destroy them.
