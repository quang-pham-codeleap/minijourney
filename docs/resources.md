# Every resource in minijourney, and why it exists

A learning guide. Each resource has its own section with the same four parts:

- **What it is**: the thing itself, in plain words.
- **Problem it solves**: why the setup would break or be worse without it.
- **In minijourney**: how it is configured here, and in which file.
- **Good to know**: gotchas, limits, and links to related resources.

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
| 1 | `infra/bootstrap.sh` | Azure CLI | A home for Terraform's state |
| 2 | `infra/azure` | Terraform | Everything in Azure: network, Front Door, AKS, registry, vault, identities |
| 3 | `infra/cluster` | Terraform | The shared platform inside Kubernetes: Gateway API, Traefik, namespace, RBAC |
| 4 | `deploy/helm/app` | Helm (CI) | The app: Deployments, Services, HTTPRoute, SecretProviderClass |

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
    participant LB as Load balancer and NSG
    participant T as Traefik Gateway
    participant S as Service app-server
    participant P as Pod app-server

    U->>FD: GET https://minij-dev-….azurefd.net/api/hello
    Note over FD: TLS ends here
    FD->>WAF: check the rate limit for this client IP
    WAF-->>FD: allow, under 300 requests per minute
    FD->>LB: HTTP :80 to minij-gw-dev…, adds header X-Azure-FDID
    Note over LB: NSG admits only AzureFrontDoor.Backend
    LB->>T: forward to the node running Traefik
    Note over T: HTTPRoute app matches path /api and X-Azure-FDID
    T->>S: route to ClusterIP port 80
    S->>P: forward to a ready Pod on port 8080
    P-->>T: 200 JSON with message and version
    T-->>FD: 200
    FD-->>U: 200 over HTTPS
```

A request for any other path takes the same route but matches the `/` rule, which sends it to Service `app-client` and the nginx Pod. A request that arrives without the right `X-Azure-FDID` header gets a 404 from Traefik.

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

    Dev->>GH: git push to main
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

The manual first deploy (`deploy/deploy-local.sh`) runs the same `helm upgrade`. It builds the images in ACR with `az acr build` instead of on the GitHub runner, and logs in with your Azure CLI session instead of OIDC.

---

## Terraform vocabulary

| Term | Meaning here |
|---|---|
| Resource | Something Terraform creates and owns, e.g. `azurerm_key_vault`. Destroying the root deletes it. |
| Data source | Something Terraform only *reads*, e.g. `data.azurerm_client_config.current` (who is running Terraform) or `data.http.gateway_api_crds` (a download). |
| Root module | A folder you run `terraform apply` in. There are two: `infra/azure` and `infra/cluster`. |
| State | A JSON file mapping each resource in code to the real object in Azure. Without it Terraform would try to create everything again. |
| Backend | Where a root keeps its state. Both use `azurerm` (a blob in Azure Storage), configured from `infra/backends/dev.json`. |
| Provider | A plugin that talks to one API: `azurerm`, `kubernetes`, `helm`, `random`, `time`, `http`. |
| Module | A reusable folder of resources. `infra/modules/atoms/key-vault` and `infra/modules/atoms/workload-identity` are called from `infra/azure`. |
| Remote state | `infra/cluster` reads the outputs of `infra/azure` (`infra/cluster/data_azure.tf`), so names like namespace `app` are defined in one place. |
| Plan / apply | A plan lists the changes. Applying a *saved* plan (`-out=azure.tfplan`) makes exactly those changes and nothing else. |
| Why two roots? | The `kubernetes` and `helm` providers connect to the cluster while planning. The cluster doesn't exist until `infra/azure` has been applied, so they can't share a root. |

---

## Part 1. Bootstrap: before Terraform

Terraform stores what it created in a **state file**. That file needs a home before the first `terraform init`, so `infra/bootstrap.sh` creates it with the Azure CLI. The script is idempotent: running it twice changes nothing.

### Resource provider registration `Microsoft.Cdn`

**What it is.** Azure services are grouped into *resource providers* (`Microsoft.Compute`, `Microsoft.Storage`, `Microsoft.Cdn`, ...). A subscription must register a provider before it can create resources of that kind.

**Problem it solves.** Front Door lives in `Microsoft.Cdn`. In a fresh subscription that provider is often not registered, and creating Front Door fails with `MissingSubscriptionRegistration`.

**In minijourney.** `az provider register -n Microsoft.Cdn --wait` in `infra/bootstrap.sh`. It is the only subscription-wide change the project makes.

**Good to know.** Registration is free and harmless, but it applies to the whole subscription, not one resource group. Terraform's `azurerm` provider can auto-register providers; this setup does it once in the script instead, so the change is visible.

### Resource group `rg-minij-tfstate`

**What it is.** A resource group is a folder for Azure resources. Everything in Azure lives in exactly one group, and deleting the group deletes everything in it.

**Problem it solves.** The state must outlive the infrastructure it describes. Keeping it in its own group means `terraform destroy` on the app can never delete its own state.

**In minijourney.** Created by `infra/bootstrap.sh` in westeurope, tagged `CREATED_BY` and `purpose=minijourney`. Its name comes from `infra/backends/dev.json`.

**Good to know.** The teardown section of the README deletes this group last and by hand, after both Terraform roots are destroyed.

### Storage account `stminijtfstate`

**What it is.** Azure Storage: a service for blobs (files), queues, tables and file shares. A storage account is one named instance of it.

**Problem it solves.** Terraform state has to be shared (you today, CI later), durable, and protected. A local `terraform.tfstate` file on a laptop is none of those.

**In minijourney.**
- `Standard_LRS` (three copies in one datacenter), `StorageV2`.
- Shared-key access **off**: nobody can use the account's master keys; every request must carry an Entra ID token.
- Public blob access **off**, HTTPS only, minimum TLS 1.2.
- Blob versioning **on**: every write to the state keeps the previous version.

**Good to know.** Storage account names are global across all of Azure, 3–24 lowercase letters and digits. If the name is taken, the script stops and tells you to change `infra/backends/dev.json`. Versioning is your undo button: if a run corrupts the state, restore the previous blob version in the portal.

### Blob container `tfstate`

**What it is.** A container is a folder inside a storage account that holds blobs.

**Problem it solves.** Gives both Terraform roots one place for their state files.

**In minijourney.** Holds two blobs: `azure.tfstate` (root `infra/azure`) and `cluster.tfstate` (root `infra/cluster`). The blob name is the `key` in each root's `main.tf`.

**Good to know.** Terraform takes a **blob lease** on the state file during a plan or apply. That is the state lock: a second run waits or fails with "state blob is already locked" instead of corrupting the file. If a run crashes, the lease expires on its own or can be broken with `terraform force-unlock`.

### Role assignment: Storage Blob Data Contributor (you)

**What it is.** Permission for your user to read and write blobs in `stminijtfstate`.

**Problem it solves.** With shared keys disabled, being Owner of the subscription is not enough to read blob *data*. Azure separates the control plane (manage the account) from the data plane (read the files), and data-plane access needs its own role.

**In minijourney.** Granted by `infra/bootstrap.sh` to the signed-in user, then the script waits 60 s for it to propagate.

**Good to know.** Role assignments can take 1–5 minutes to take effect. A `403 AuthorizationPermissionMismatch` right after granting is normal; wait and retry.

---

## Part 2. Network and edge

These resources get a request from a browser to the cluster's front door, and stop anything else from getting in. Files: `infra/azure/azure_resource_group.tf`, `azure_network.tf`, `azure_front_door.tf`, `azure_front_door_waf.tf`.

### Resource group `rg-minij-dev`

**What it is.** The folder for every app resource in the `dev` environment.

**Problem it solves.** One place to see, tag, bill and delete the whole environment.

**In minijourney.** Named `rg-${prefix}-${environment}`. The `azurerm` provider has `prevent_deletion_if_contains_resources = true`, so Terraform refuses to delete the group if something it doesn't manage is still inside.

**Good to know.** AKS creates a *second* group for its machines (see [Part 3](#part-3-resources-aks-creates-by-itself)). Cost reports should look at both.

### Virtual network `vnet-minij-dev`

**What it is.** A private network in Azure, like a home LAN in the cloud. Resources inside it talk over private IPs.

**Problem it solves.** The nodes need addresses to talk to each other and to the load balancer, without being directly reachable from the internet.

**In minijourney.** Address space `10.50.0.0/16` (65,536 addresses).

**Good to know.** Choose VNet ranges that don't overlap with networks you may later connect via peering or VPN. Larger setups plan these ranges up front, one block per environment.

### Subnet `snet-aks`

**What it is.** A slice of the VNet. Every NIC (network card) attaches to exactly one subnet.

**Problem it solves.** Gives the AKS nodes their private IPs, and a place where network rules can apply.

**In minijourney.** `10.50.0.0/22`: 1,024 addresses, of which Azure reserves 5. No NSG on the subnet itself; AKS manages its own NSG (see [Network security group](#network-security-group-aks-agentpool--nsg)).

**Good to know.** Only **nodes** take addresses here. Because the cluster uses Azure CNI **overlay**, Pods get addresses from a separate range (`10.244.0.0/16`) that never touches the VNet, and Services use `10.51.0.0/16`. Without overlay, every Pod would consume a subnet IP and a /22 would fill up fast.

### Public IP `pip-minij-gateway-dev`

**What it is.** A public IPv4 address you own as a resource, with an optional DNS name.

**Problem it solves.** Front Door needs a stable origin address. If AKS chose a random IP for Traefik, every reinstall of Traefik would change it and break Front Door.

**In minijourney.**
- Static, Standard SKU (Standard is required by the Standard load balancer).
- DNS label `minij-gw-dev` → `minij-gw-dev.westeurope.cloudapp.azure.com`. Front Door's origin points at this name.
- Traefik's Kubernetes Service *adopts* the IP with two annotations: `azure-pip-name` (which IP) and `azure-load-balancer-resource-group` (where it lives).

**Good to know.** The IP lives in `rg-minij-dev`, not in AKS's `MC_` group. That is why the AKS identity needs [Network Contributor](#network-contributor--aks-identity-on-rg-minij-dev) on `rg-minij-dev`: otherwise the Traefik Service stays `<pending>` forever.

### Front Door profile `afd-minij-dev`

**What it is.** Azure Front Door is Microsoft's global edge network: points of presence close to users that accept HTTPS, apply rules, optionally cache, and forward to your backend. A profile is the top-level container for one Front Door setup.

**Problem it solves.**
- **TLS**: Front Door provides a valid certificate for its hostname, so the cluster needs no cert-manager and no certificate.
- **Protection**: the WAF and the origin lock-down (only Front Door may reach the IP) keep raw internet traffic away from the cluster.
- **Latency**: users connect to a nearby edge; the long hop to westeurope runs on Microsoft's backbone.

**In minijourney.** `Standard_AzureFrontDoor`. Premium is denied by a policy in the Playground subscription, which also means no Private Link to the origin and no managed WAF rule sets.

**Good to know.** The base fee (~€35/month) runs as long as the profile exists, even when the cluster is stopped. The profile's `resource_guid` is the value Front Door sends in the `X-Azure-FDID` header; the HTTPRoute matches on it.

### Front Door endpoint `minij-dev`

**What it is.** A public hostname under `azurefd.net` that belongs to the profile.

**Problem it solves.** Gives users a URL. Routes and the WAF attach to it.

**In minijourney.** Name `minij-dev`; Azure appends a hash, giving something like `minij-dev-<hash>.<zone>.azurefd.net`. Output `frontdoor_endpoint_hostname`; the smoke test calls it.

**Good to know.** A custom domain (e.g. `app.example.com`) would be a separate `azurerm_cdn_frontdoor_custom_domain` resource. The HTTPRoute matches any host, so adding one needs no chart change.

### Front Door origin group `og-gateway`

**What it is.** A pool of backends ("origins") plus how to balance across them and how to check their health.

**Problem it solves.** Front Door never routes to a single origin directly, always to a group. With several origins (e.g. two regions) the group decides which one gets traffic.

**In minijourney.** One origin, session affinity off, default load-balancing settings, **no health probe**.

**Good to know.** Azure recommends turning probes off for a single-origin group: there is nothing to fail over to, and probes would cost requests. Here they would also be rejected, because probes don't carry the `X-Azure-FDID` header the HTTPRoute requires.

### Front Door origin `gateway`

**What it is.** One backend address inside an origin group.

**Problem it solves.** Tells Front Door where the cluster actually is.

**In minijourney.** Host `minij-gw-dev.westeurope.cloudapp.azure.com` (the public IP's DNS name), HTTP port 80, origin host header the same name, priority 1, weight 1000.

**Good to know.** `https_port = 443` and `certificate_name_check_enabled` are set but unused, because the route forwards over HTTP only.

### Front Door route `default`

**What it is.** A rule that says: requests for these paths on this endpoint go to that origin group, with these protocol and caching settings.

**Problem it solves.** Connects the public hostname to the backend.

**In minijourney.**
- Pattern `/*` (everything).
- Accepts HTTP and HTTPS; HTTP is **redirected** to HTTPS.
- Forwards to the origin over **HTTP only**: TLS ends at Front Door.
- No cache block, so caching is off; every request reaches nginx or Fastify.

**Good to know.** The edge-to-origin hop is plain HTTP over the internet. For a playground that is accepted (see README "Security notes"). In production you would use HTTPS to the origin or Front Door Premium with Private Link.

### Front Door WAF policy `wafminijdev`

**What it is.** A web application firewall policy: rules evaluated on every request at the edge, before it reaches your origin.

**Problem it solves.** Stops a single client from flooding the app.

**In minijourney.** Mode `Prevention` (block, don't just log). One custom rule, `RateLimitPerIp`:
- Type `RateLimitRule`, window 1 minute, threshold `waf_rate_limit_per_minute` (300).
- Match condition: client address is **not** in `255.255.255.255/32`, so it matches every request. (A regex `.*` was rejected by Azure because it matches the empty string.)
- Action `Block`.

**Good to know.** The Standard tier allows custom rules only. Managed rule sets (OWASP, bot protection) need Premium. Toggle the whole policy with `waf_enabled`.

### Front Door security policy `waf-default`

**What it is.** The link that attaches a WAF policy to one or more endpoints or domains.

**Problem it solves.** A WAF policy on its own does nothing. The security policy says which hostnames it protects.

**In minijourney.** Attaches `wafminijdev` to the endpoint for pattern `/*`.

**Good to know.** Created only when `waf_enabled = true`, like the policy itself (`count = var.waf_enabled ? 1 : 0`).

---

## Part 3. Resources AKS creates by itself

When AKS starts, it creates and manages a **node resource group** named `MC_rg-minij-dev_aks-minij-dev_westeurope` (AKS's default naming). Terraform doesn't manage anything in it. Don't edit it by hand; AKS overwrites changes, and deleting the cluster deletes the group.

### Node resource group `MC_rg-minij-dev_aks-minij-dev_westeurope`

**What it is.** A resource group owned by AKS.

**Problem it solves.** Keeps the machine-level plumbing (VMs, disks, load balancer) separate from the resources you manage.

**In minijourney.** Created with the cluster. Contains everything below.

**Good to know.** Costs for the nodes show up here, not in `rg-minij-dev`. Look at both when checking the bill.

### Virtual machine scale sets `aks-system-*-vmss`, `aks-workload-*-vmss`

**What it is.** A VM scale set is a group of identical VMs that can grow or shrink. Each AKS node pool is one scale set; each VM is one Kubernetes node.

**Problem it solves.** The containers need real machines to run on.

**In minijourney.** One per node pool. The cluster autoscaler changes the workload scale set's instance count between 1 and 2.

**Good to know.** `az aks stop` deallocates every VM, which stops their compute billing. Disks and IPs still bill.

### OS disks

**What it is.** A managed disk per node that holds the operating system and the container images it has pulled.

**Problem it solves.** Nodes need somewhere to boot from and cache images.

**In minijourney.** AKS picks the disk type and size. The v6 VM sizes used here attach disks through **NVMe**, not the older SCSI controller.

**Good to know.** Disks keep billing while the cluster is stopped.

### Load balancer `kubernetes`

**What it is.** An Azure Standard load balancer: a layer-4 (TCP/UDP) device that spreads connections across VMs.

**Problem it solves.** Two jobs:
- **Inbound**: moves traffic from the gateway public IP to the nodes running Traefik.
- **Outbound**: gives the nodes a way to reach the internet (because `outbound_type = "loadBalancer"`).

**In minijourney.** Created with the cluster for outbound traffic. When Traefik's Service of `type: LoadBalancer` appears, AKS adds a frontend with `pip-minij-gateway-dev` and rules for port 80.

**Good to know.** If the Traefik Service is stuck `<pending>`, run `kubectl -n traefik describe svc traefik`. The events usually say AKS couldn't attach the IP, often a missing Network Contributor grant.

### Network security group `aks-agentpool-*-nsg`

**What it is.** An NSG is a stateful firewall: an ordered list of allow and deny rules by source, destination, port and protocol.

**Problem it solves.** Without it, anyone on the internet could call the gateway IP directly and skip Front Door and its WAF.

**In minijourney.** AKS manages the rules. The annotation `service.beta.kubernetes.io/azure-allowed-service-tags: AzureFrontDoor.Backend` on Traefik's Service replaces the default "allow Internet" rule with "allow only Front Door's backend IP ranges" on port 80.

**Good to know.** This is the first of two locks. The second is the HTTPRoute's `X-Azure-FDID` match, which rejects other customers' Front Doors (they come from the same IP ranges). If Front Door returns 502/504, check this NSG first.

### Outbound public IP

**What it is.** A second public IP on the load balancer, used as the source address for traffic **leaving** the cluster.

**Problem it solves.** Nodes and Pods need to reach the internet: pulling from ACR, getting Entra ID tokens, reading Key Vault, downloading node updates.

**In minijourney.** Created automatically because `outbound_type = "loadBalancer"`.

**Good to know.** It is not the same IP as the gateway IP. Outbound traffic from all Pods appears to come from this one address.

### Kubelet identity `aks-minij-dev-agentpool`

**What it is.** A user-assigned managed identity that AKS creates for the **kubelet**, the agent on every node.

**Problem it solves.** The kubelet pulls images from ACR. It needs an identity to authenticate as, instead of a registry password.

**In minijourney.** Created by AKS in the `MC_` group. Terraform grants it [AcrPull](#acrpull--kubelet-identity-on-the-registry).

**Good to know.** This identity belongs to the *node*, not to Pods. App Pods never use it; they use workload identity (see [Part 5](#part-5-identities-and-federated-credentials)).

---

## Part 4. Compute: AKS and the registry

Files: `infra/azure/azure_aks.tf`, `infra/azure/azure_container_registry.tf`.

### AKS cluster `aks-minij-dev`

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

**What it is.** A public URL where the cluster publishes the public keys that sign its ServiceAccount tokens (`oidc_issuer_enabled = true`).

**Problem it solves.** Lets something *outside* the cluster, here Entra ID, check that a token really came from this cluster.

**Good to know.** Workload identity doesn't work without it. The URL is an output of the cluster resource and is used as the `issuer` of the server's federated credential.

#### Feature: workload identity

**What it is.** An AKS feature (`workload_identity_enabled = true`) that installs a mutating webhook. For Pods labelled `azure.workload.identity/use: "true"`, it injects environment variables and a projected token file.

**Problem it solves.** Pods can get Azure tokens without any client secret stored in the cluster.

**Good to know.** The label must be on the **Pod template**, not the Deployment. That's a common mistake and is commented in `deploy/helm/app/templates/server-deployment.yaml`.

#### Feature: Key Vault secrets provider

**What it is.** The managed add-on version of the Secrets Store CSI driver plus its Azure provider (`key_vault_secrets_provider`).

**Problem it solves.** Mounts Key Vault secrets into Pods as files, so the app reads a file and never calls Key Vault itself.

**Good to know.** `secret_rotation_enabled = true` makes the driver re-read secrets periodically (AKS default: every 2 minutes) and update the mounted file.

#### Feature: Azure CNI overlay with Cilium

**What it is.** The network plugin (`azure`, mode `overlay`) and data plane (`cilium`, eBPF-based).

**Problem it solves.** Pods get IPs from a private overlay range instead of the VNet, so the subnet stays small. Cilium also enforces Kubernetes NetworkPolicies.

**Good to know.** Ranges: Pods `10.244.0.0/16`, Services `10.51.0.0/16`, cluster DNS at `10.51.0.10`. None of these may overlap the VNet `10.50.0.0/16`. No NetworkPolicies are defined yet, so all Pods can talk to each other.

#### Feature: automatic upgrades

**What it is.** `automatic_upgrade_channel = "patch"` upgrades Kubernetes patch versions (e.g. 1.33.1 → 1.33.4). `node_os_upgrade_channel = "NodeImage"` rolls out new node OS images.

**Problem it solves.** Security fixes arrive without anyone remembering to upgrade.

**Good to know.** Upgrades replace nodes one at a time (`max_surge = 1`): a new node is added, Pods move, the old one is removed. With one replica per app, expect a few seconds of downtime per node.

### System node pool `system`

**What it is.** The default node pool, created with the cluster. AKS runs its own add-ons here.

**Problem it solves.** Keeps cluster-critical Pods (CoreDNS, metrics-server, Cilium, the CSI driver, konnectivity) separate from app Pods, so a misbehaving app can't starve DNS.

**In minijourney.**
- 1 × `Standard_D2als_v6` (2 vCPU, 4 GB).
- `only_critical_addons_enabled = true` adds the taint `CriticalAddonsOnly=true:NoSchedule`. Only Pods that tolerate it (AKS add-ons) land here.
- `temporary_name_for_rotation = "systemtmp"`: lets Terraform change the VM size by creating a temporary pool, moving Pods, and replacing the original.

**Good to know.** The size was changed twice during the first apply: `Standard_B2s` is not offered to this subscription in westeurope, and the `Basv2` family has 0 vCPU quota. Check with `az vm list-usage -l westeurope` before picking a size.

### Workload node pool `workload`

**What it is.** A second pool (`mode = "User"`) for your own Pods.

**Problem it solves.** Gives Traefik and the app somewhere to run, with room to grow.

**In minijourney.**
- `Standard_D2as_v6` (2 vCPU, 8 GB).
- Cluster autoscaler on, 1 to 2 nodes. Terraform ignores `node_count` because the autoscaler owns it.
- Node label `pool=workload`. Traefik and both app Deployments use `nodeSelector: {pool: workload}`.

**Good to know.** Peak vCPU = system 2 + workload 2×2 + 2 for an upgrade surge node = 8, within the subscription's 10-vCPU regional limit.

### Container registry `acrminijdev`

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

**What it is.** An identity created *with* the cluster and deleted with it (`identity { type = "SystemAssigned" }`).

**Problem it solves.** AKS itself needs to call Azure: create the load balancer, attach public IPs, manage the NSG, use the subnet.

**In minijourney.** Gets [Network Contributor](#network-contributor--aks-identity-on-rg-minij-dev) on `rg-minij-dev`.

**Good to know.** Inside its own `MC_` group AKS already has the rights it needs. The extra grant is only for resources *outside* that group: the subnet and the gateway public IP.

### Managed identity `id-minij-server-dev`

**What it is.** A user-assigned managed identity for the server Pod.

**Problem it solves.** The server (through the CSI driver) needs to read Key Vault. User-assigned means the identity exists independently of any Pod: Pods come and go, the identity and its grants stay.

**In minijourney.** Its client id goes into the ServiceAccount annotation `azure.workload.identity/client-id` and into the SecretProviderClass `clientID`.

**Good to know.** Grants: [Key Vault Secrets User](#key-vault-secrets-user--server-identity-on-the-vault). Nothing else, so a compromised server Pod can read secrets but change nothing.

### Federated credential `aks-app-server`

**What it is.** A trust rule on `id-minij-server-dev`:
- issuer = the AKS cluster's OIDC issuer URL
- subject = `system:serviceaccount:app:server`
- audience = `api://AzureADTokenExchange`

**Problem it solves.** Lets exactly one Kubernetes ServiceAccount exchange its token for an Entra token as this identity. A Pod in another namespace, or with another ServiceAccount, is refused.

**In minijourney.** `infra/azure/integration_server.tf`. The namespace and ServiceAccount names come from `infra/azure/local.tf`, and `infra/cluster` reads them from outputs, so the two sides can't drift apart.

**Good to know.** The exchange: the Pod's projected token → Entra ID checks the signature against the issuer's public keys and compares issuer, subject and audience → Entra returns an access token for the identity.

### Managed identity `id-minij-github-dev`

**What it is.** A user-assigned managed identity for GitHub Actions.

**Problem it solves.** CI needs to push images and deploy, with rights limited to exactly that.

**In minijourney.** Grants: [AcrPush](#acrpush--github-identity-on-the-registry), [AKS Cluster User Role](#azure-kubernetes-service-cluster-user-role--github-identity-on-the-cluster), [AKS RBAC Writer on namespace `app`](#azure-kubernetes-service-rbac-writer--github-identity-on-namespace-app), [Reader](#reader--github-identity-on-rg-minij-dev), plus Kubernetes RBAC for two CRDs ([Part 8](#clusterrole-httproute-writer)). Its client id is the GitHub variable `AZURE_CLIENT_ID`.

**Good to know.** Inside Kubernetes, a managed identity appears as a `User` named by its **object id** (`github_identity_principal_id`), which is why the RoleBindings use that value.

### Federated credential `github-dev`

**What it is.** A trust rule on `id-minij-github-dev`:
- issuer = `https://token.actions.githubusercontent.com`
- subject = `repo:quang-pham-codeleap@173035195/minijourney@1454223792:environment:dev`

**Problem it solves.** CI logs in with GitHub's short-lived OIDC token instead of a client secret. There is nothing in GitHub to leak or rotate.

**In minijourney.** The subject is set by `github_oidc_subject` in `infra/azure/vars/dev.tfvars`. This account sends **immutable-ID** subjects (`owner@id/repo@id`), not the default `repo:owner/repo:...`.

**Good to know.** Only jobs that run in the GitHub **environment** `dev` get a matching token, so a workflow on another environment or a fork can't log in. A subject mismatch shows up in Actions as `AADSTS700213`. Check the format with `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`.

---

## Part 6. Role assignments

A role assignment has three parts: **who** (principal), **what** (role) and **where** (scope). The scope can be a subscription, a resource group, one resource, or, for AKS, one Kubernetes namespace. Roles granted at a scope apply to everything below it.

### AcrPull → kubelet identity, on the registry

**Problem it solves.** Nodes can pull app images without a registry password or `imagePullSecrets`.

**In minijourney.** `infra/azure/azure_aks.tf`, `kubelet_acr_pull`.

**Good to know.** If Pods show `ImagePullBackOff` with `401 Unauthorized`, this grant is missing or still propagating.

### Network Contributor → AKS identity, on `rg-minij-dev`

**Problem it solves.** AKS can attach `pip-minij-gateway-dev` to its load balancer and join nodes to `snet-aks`, both of which live outside its `MC_` group.

**In minijourney.** `infra/azure/azure_aks.tf`, `aks_network_contributor`.

**Good to know.** Without it, Traefik's Service stays `EXTERNAL-IP <pending>`.

### Azure Kubernetes Service RBAC Cluster Admin → you, on the cluster

**Problem it solves.** Local accounts are disabled and Azure RBAC decides who may do what inside Kubernetes. Being subscription **Owner** gives you no rights inside the cluster; this role does.

**In minijourney.** `infra/azure/azure_aks.tf`, `user_aks_cluster_admin`. Used by `kubectl` (through `kubelogin`) and by the `infra/cluster` Terraform root.

**Good to know.** Right after the first apply, `kubectl` may say `Forbidden` for a few minutes while the grant propagates.

### AcrPush → GitHub identity, on the registry

**Problem it solves.** CI can push the images it builds. AcrPush includes pull.

**In minijourney.** `infra/azure/integration_github.tf`, `acr_push`.

### Azure Kubernetes Service Cluster User Role → GitHub identity, on the cluster

**Problem it solves.** Lets CI run `az aks get-credentials` to fetch a kubeconfig.

**In minijourney.** `infra/azure/integration_github.tf`, `aks_cluster_user`.

**Good to know.** This role grants **nothing** inside Kubernetes. It only hands out the cluster address and CA. What CI may do comes from the next grant.

### Azure Kubernetes Service RBAC Writer → GitHub identity, on namespace `app`

**Problem it solves.** CI can create and update Deployments, Services, ConfigMaps and the like, but only in `app`. It can't touch `traefik`, `kube-system`, or cluster-wide objects.

**In minijourney.** `infra/azure/integration_github.tf`, `aks_rbac_writer_app`. The scope is `<cluster id>/namespaces/app`.

**Good to know.** Azure RBAC for Kubernetes covers built-in types only. HTTPRoutes and SecretProviderClasses are CRDs, so they get plain Kubernetes RBAC in [Part 8](#clusterrole-httproute-writer).

### Reader → GitHub identity, on `rg-minij-dev`

**Problem it solves.** CI can look up resources by name (e.g. the cluster for `aks-set-context`) without being able to change them.

**In minijourney.** `infra/azure/integration_github.tf`, `rg_reader`.

### Key Vault Secrets User → server identity, on the vault

**Problem it solves.** The CSI driver, acting as the server identity, can read secret **values**. It can't list, write or delete them.

**In minijourney.** `infra/azure/integration_server.tf`, `kv_secrets_user`.

### Key Vault Secrets Officer → you, on the vault

**Problem it solves.** Terraform runs as you and needs to write `demo-secret`. With RBAC-mode vaults, owning the vault doesn't give data access; this role does.

**In minijourney.** `infra/modules/atoms/key-vault/rbac.tf`, `admin`. Followed by a 90 s wait ([`time_sleep`](#time_sleep-rbac_propagation)).

---

## Part 7. Secrets

Files: `infra/azure/azure_key_vault.tf`, `infra/modules/atoms/key-vault/`, `infra/azure/integration_server.tf`.

### Key Vault `kv-minij-dev-xxxx`

**What it is.** Azure Key Vault: a managed store for secrets, encryption keys and certificates, with access logging and per-identity permissions.

**Problem it solves.** Secrets stay out of images, Helm values, environment files and Git. Access is granted per identity and can be revoked without redeploying.

**In minijourney.**
- SKU `standard`.
- `rbac_authorization_enabled = true`: access by Azure role assignments, not the older per-vault access policies.
- Soft delete 7 days; purge protection off.
- The provider never purges on destroy and recovers a soft-deleted vault with the same name.

**Good to know.** After `terraform destroy`, the vault sits soft-deleted for 7 days and its name stays reserved. That is why the name has a random suffix.

### `random_string` suffix

**What it is.** A Terraform resource that generates a random string once and keeps it in state.

**Problem it solves.** Vault names are global across Azure. A fixed name would collide with your own soft-deleted vault after a destroy and re-create.

**In minijourney.** 4 lowercase letters and digits, appended to `kv-minij-dev-`.

**Good to know.** The value only changes if the resource is replaced, so the vault keeps its name across applies.

### `time_sleep` rbac_propagation

**What it is.** A Terraform resource from the `time` provider that waits a fixed time when created.

**Problem it solves.** The Secrets Officer grant takes time to spread. Writing a secret straight after granting can fail with `403 Forbidden`.

**In minijourney.** 90 s after `azurerm_role_assignment.admin`. The vault module's `id` output depends on it, so anything that uses the vault waits automatically.

**Good to know.** Sleeps are a blunt tool, but there is no API to ask "has this grant propagated yet?".

### `random_password` demo_secret

**What it is.** A Terraform resource that generates a random password once.

**Problem it solves.** Gives the demo a real secret to mount, without anyone typing one.

**In minijourney.** 32 characters, no special characters.

**Good to know.** The value is stored in the Terraform state (protected: Entra ID-only blob access). That is acceptable for a playground. For real secrets, create them outside Terraform (portal, CLI, or the owning service) so they never enter the state.

### Key Vault secret `demo-secret`

**What it is.** One named secret value in the vault.

**Problem it solves.** Proves the full chain works: vault → workload identity → CSI driver → file in the Pod.

**In minijourney.** Listed in `keyVault.secrets` in `deploy/helm/app/values.yaml`. The server Pod sees it at `/mnt/secrets-store/demo-secret`. `/api/secret-check` reports only whether it exists and its length, never the value.

---

## Part 8. Inside the cluster: `infra/cluster`

This root installs the shared platform that the app chart relies on. It uses the `kubernetes` and `helm` providers, which log in with `kubelogin` and your Azure CLI session. Files: `infra/cluster/*.tf`.

### Gateway API CRDs

**What it is.** CustomResourceDefinitions add new object types to the Kubernetes API. The Gateway API is the successor to Ingress, with types like `GatewayClass`, `Gateway` and `HTTPRoute`.

**Problem it solves.** Kubernetes doesn't ship Gateway API types. Recent Traefik charts don't install them either, so without these CRDs the HTTPRoute in the app chart would fail with "no matches for kind HTTPRoute".

**In minijourney.** `infra/cluster/kubernetes_gateway_api.tf`. A `data "http"` source downloads `standard-install.yaml` for v1.6.1 (`gateway_api_version`). Every manifest in it becomes one `kubernetes_manifest` resource. The bundle also contains an upstream ValidatingAdmissionPolicy that guards safe CRD upgrades.

**Good to know.** "Standard channel" means types and fields the project has declared stable. In v1.6.1 that bundle holds 10 CRDs: `GatewayClass`, `Gateway`, `HTTPRoute`, `GRPCRoute`, `ReferenceGrant`, `BackendTLSPolicy`, `ListenerSet`, `TCPRoute`, `TLSRoute` and `UDPRoute`. minijourney uses only the first three. Fields still in development need the separate experimental bundle.

### Namespace `traefik`

**What it is.** A namespace is a folder for Kubernetes objects. Names must be unique within a namespace, and RBAC and quotas can apply per namespace.

**Problem it solves.** Keeps the gateway apart from the app, so CI (which can write only in `app`) can't break it.

**In minijourney.** `infra/cluster/kubernetes_traefik.tf`.

### Helm release `traefik`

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

**What it is.** A Gateway is a listener: "accept HTTP on port X for these routes". It belongs to the platform team; HTTPRoutes from app teams attach to it.

**Problem it solves.** Separates *who runs the entry point* (platform) from *who decides the routes* (app).

**In minijourney.** Created by the Traefik chart (`gateway.enabled = true`) in namespace `traefik`. Listener `web` on port 80, `namespacePolicy.from = All`, so routes from any namespace may attach. The app's HTTPRoute references it with `parentRefs` and `sectionName: web`.

**Good to know.** Check it with `kubectl get gateway -A`; `PROGRAMMED=True` means Traefik has accepted it.

### Namespace `app`

**What it is.** The namespace for the app's workloads.

**Problem it solves.** Gives CI a fenced area: its Azure RBAC and Kubernetes RBAC are scoped to `app` only.

**In minijourney.** `infra/cluster/kubernetes_app_namespace.tf`. Labelled `app.kubernetes.io/part-of: minijourney`. The name comes from `infra/azure/local.tf`.

**Good to know.** The platform owns the namespace; the chart owns what's inside. That's why the namespace is in Terraform, not in the chart.

### LimitRange `defaults`

**What it is.** A namespace policy that sets default resource requests or limits for containers that don't set their own.

**Problem it solves.** A container with no CPU or memory request is treated as needing nothing. The scheduler might pack too many on a small node. The LimitRange fills in sane defaults.

**In minijourney.** In `app`: default requests 50m CPU and 64Mi memory per container.

**Good to know.** Both app containers already set their own requests in `values.yaml`, so this is a safety net only.

### ServiceAccount `server`

**What it is.** A ServiceAccount is the identity a Pod runs as inside Kubernetes. The API server signs tokens for it.

**Problem it solves.** It is the Kubernetes half of workload identity: its token is what Entra ID trusts through the [federated credential](#federated-credential-aks-app-server).

**In minijourney.** `infra/cluster/integration_server.tf`, in `app`, annotated `azure.workload.identity/client-id: <server identity client id>`. The server Deployment sets `serviceAccountName: server`.

**Good to know.** It's created by Terraform, not the chart, because its name is baked into the federated credential subject. If the chart could rename it, workload identity would silently break.

### ClusterRole `httproute-writer`

**What it is.** A ClusterRole is a named set of Kubernetes permissions (API group + resource + verbs). "Cluster" means it's defined cluster-wide, not that its grant is.

**Problem it solves.** Azure RBAC Writer doesn't cover CRDs. Without this, `helm upgrade` from CI would fail creating the HTTPRoute.

**In minijourney.** `infra/cluster/integration_github.tf`. All verbs on `httproutes` in `gateway.networking.k8s.io`.

### ClusterRole `secretproviderclass-writer`

**What it is.** Same idea, for `secretproviderclasses` in `secrets-store.csi.x-k8s.io`.

**Problem it solves.** Lets CI create and update the SecretProviderClass in the chart.

**In minijourney.** `infra/cluster/integration_github.tf`.

### RoleBindings `github-deploy-httproute-writer`, `github-deploy-secretproviderclass-writer`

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
