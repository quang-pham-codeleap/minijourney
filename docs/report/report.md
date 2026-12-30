# Deploying a web application to Kubernetes on Azure

Project report

## Abstract

We deployed minijourney, a small two-container web application, to Azure Kubernetes Service (AKS) and made it reachable from the internet through Azure Front Door. The application is simple on purpose. The project is about the path a request takes from a browser to a container, and about closing every other way into the cluster. A request crosses two reverse proxies, Front Door and Traefik, and one address translation on the Node, done by iptables rules that kube-proxy writes. Two filters make Front Door the only way in: a network security group that admits only Front Door's addresses, and a header check that admits only our own Front Door. Terraform creates the Azure resources, a script installs everything inside the cluster with Helm, and GitHub Actions builds the images without a stored password. Automated tests confirmed the path and both filters. The main weakness is that traffic between Front Door and the cluster is not encrypted. All the code is at https://github.com/quang-pham-codeleap/minijourney, and the file paths in this report are relative to that repository.

## 1. Introduction

### 1.1 The problem

minijourney has two parts, which this report calls the web page and the API. The web page is built with React and served by nginx. The API is a small Node.js server, built with Fastify, that answers with JSON. In the cluster they run as `app-client` and `app-server`, and together they make up the application. Neither stores any data. The API's endpoint `/api/hello` returns a greeting and the Git commit of the running code, which we use in the tests.

Deploying a container to Kubernetes does not make it reachable from the internet. A Pod has only a private address inside the cluster, and that address changes whenever the Pod is replaced. Something has to connect a stable public address to whichever Pod is running, and keep everyone else out.

The application would fit on one virtual machine. We used Kubernetes anyway, because this path from a public address to a private Pod involves load balancing, address translation, and firewalls, which are the topics this project set out to learn.

### 1.2 Research questions

The main question of this report is:

> How can we deploy a few containers to Kubernetes on Azure and make them reachable from the internet through one controlled entrance?

We split it into four smaller questions:

1. How does a request from a browser reach a Pod that has only a private address? (Q1)
2. How do we make sure that Front Door is the only way in? (Q2)
3. How do new versions get built and deployed without a stored password? (Q3)
4. Can the whole system be rebuilt from code? (Q4)

### 1.3 Scope and constraints

There is one environment (`dev`) in one Azure region (West Europe). The application has no database and no user accounts, and high availability and monitoring are out of scope. 

The project ran in a shared test subscription with three limits that shaped the design:

- Front Door was allowed only in its Standard tier, which rules out Private Link, the feature that would let Front Door reach a cluster with no public address.
- Virtual machines were limited to 2 vCPUs each, within a regional quota of 10 vCPUs shared with other users. Our cluster needs at most 6 vCPUs: two Nodes, plus one more during an upgrade.
- The subscription has a budget of €200 a month. The stack costs about €135 a month while it runs (Appendix C), so we run it only while we work on this report and delete it afterwards. The addresses and URLs in this report were reachable while it was written, and won't be after that.

## 2. General information

This chapter explains the technologies that the rest of the report uses.

### 2.1 Kubernetes

Kubernetes runs containers on a group of machines called Nodes. We don't tell it to start a container. We describe the state we want, such as "one copy of the API should be running", and Kubernetes keeps comparing that description with reality and corrects any difference [1]. If a container crashes, Kubernetes replaces it.

A cluster has two parts: 
- The Control Plane stores the desired state and makes the decisions. 
- The Worker Nodes run the containers.

A Node is one machine, physical or virtual, that runs a container runtime and a small Kubernetes agent called the kubelet. 

The kubelet asks the Control Plane which Pods its Node should run and starts them. In our cluster, every Worker Node is an Azure virtual machine (Appendix D.1).

A Pod is how Kubernetes runs an application. It wraps one or more containers. Each of our Pods holds exactly one, so for this project a Pod is roughly the same as a container. Each Pod gets its own IP address (Appendix D.2).

![The Control Plane and the Worker Node in this project.](figures/figure-control-plane.png)

Figure 1. The Control Plane and the Worker Node in this project.

When we deploy a new version of the API, four things happen:

1. Helm sends the new description to the Kubernetes API server, which stores it in the etcd database.
2. The controller manager sees that the running Pods don't match the description and creates an entry for a new Pod.
3. The scheduler chooses a Node with enough free capacity.
4. The kubelet on that Node pulls the image and starts the container.

Requests from users never pass through the Control Plane. They go straight to the Worker Nodes.

The descriptions we send to Kubernetes are called objects. This project uses a few kinds:

- A Deployment keeps a set number of Pods running and replaces them one by one during an update (Appendix D.4).
- A Service gives a changing group of Pods one stable name and address. It finds its Pods by label and sends traffic only to Pods that pass their readiness check [2].
- A Namespace is a named area of the cluster. Permissions can be limited to one Namespace (Appendix D.3).

### 2.2 What AKS adds to Kubernetes

Section 2.1 describes Kubernetes in general. This section shows what AKS adds on top.

#### 2.2.1 Who runs what

With AKS, Azure runs the Control Plane, and we choose and pay for the Worker Nodes.

We work with AKS through two different APIs:

- Azure's API. Terraform and the `az` tool use it to manage the cluster as an Azure resource: its Node Pool, machine size, version, and who may log in.
- The Kubernetes API, served by the Control Plane. `kubectl` and Helm use it to manage what runs inside the cluster: Deployments, Services, and HTTPRoutes. Appendix D.5 shows both APIs describing the same cluster.

#### 2.2.2 Node Pools

AKS groups the Worker Nodes into Node Pools of identical machines. Kubernetes itself has no Node Pools. It sees each machine as a Node, with a label that names its pool (Appendix D.6). Every pool has one of two modes in AKS [3]:

- System. AKS may place its own services here, such as the cluster DNS. A cluster needs at least one System Pool. A setting on the pool can keep application Pods off it.
- User. For applications only. A cluster can have none.

A System Pool is still made of Worker Nodes. It has nothing to do with the Control Plane.

#### 2.2.3 Two resource groups

The project's Azure resources, which section 2.5 describes one by one, sit in two resource groups:

- `rg-minij-dev` holds what Terraform declares: the cluster object `aks-minij-dev`, the registry `acrminijdev`, Front Door `afd-minij-dev`, and the GitHub identity `id-minij-github-dev` (Appendix D.7).
- `MC_rg-minij-dev_aks-minij-dev_westeurope` holds what AKS creates by itself: the Node virtual machines, the VNet, the Load Balancer `kubernetes`, the NSG, two Public IPs, and the kubelet identity `aks-minij-dev-agentpool` (Appendix D.8). AKS owns this group. We change it only through Kubernetes objects or AKS settings, never by hand.

#### 2.2.4 AKS's own Pods

AKS also runs its own Pods in the Namespace `kube-system` (Appendix D.9). Some connect Kubernetes to Azure, and the rest are standard Kubernetes components and add-ons:

- `cloud-node-manager` links each Node to its Azure virtual machine.
- `azure-cns` hands out Pod addresses.
- `azure-ip-masq-agent` decides which outgoing traffic gets the Node's address as its source.
- `kube-proxy` translates Service addresses to Pod addresses (section 2.3.4).
- `csi-azuredisk-node` and `csi-azurefile-node` attach Azure disks and file shares. We don't use them.
- `konnectivity-agent` keeps a tunnel open to the Control Plane, which `kubectl logs` and `kubectl exec` use.
- `coredns` is the cluster DNS, and `metrics-server` provides the numbers behind `kubectl top`.

The Azure cloud provider is not in this list. It runs with the Control Plane, outside our subscription, and creates Azure resources for Services that need them (section 2.5.3).

### 2.3 Networking

This section explains the networking ideas that the rest of the report uses, first in general and then inside Kubernetes.

#### 2.3.1 Addresses and ranges

- A public address can be reached from anywhere on the internet. A private address, such as one starting with `10.`, works only inside the network that uses it.
- Address ranges are written in CIDR notation, an address followed by a slash and a number. The number says how many of the address's 32 bits are fixed.
- `10.224.0.0/16` fixes the first 16 bits, so it covers 65,536 addresses, from `10.224.0.0` to `10.224.255.255`. A smaller number fixes fewer bits and gives a larger range. `10.224.0.0/12` covers 1,048,576 addresses, from `10.224.0.0` to `10.239.255.255`, so it contains the `/16`.
- A network can be divided into subnets, smaller ranges inside its own range. Every machine gets its address from one subnet.

#### 2.3.2 Proxies and address translation

Two kinds of device can sit between a client and a server and change the addresses that the server sees:

- A reverse proxy ends the client's connection, reads the request, and opens a new connection to the server. Because it reads the request, it can route by path or header.
- Network address translation (NAT) rewrites the addresses of a connection without ending it. Rewriting the destination is called DNAT, and rewriting the source is called SNAT.

A Load Balancer that works at layer 4 behaves like NAT rather than like a proxy. It sees only addresses and ports, and passes connections on without reading them.

#### 2.3.3 Firewalls

A firewall decides which traffic may reach a machine. The kind used in this project works like this:

- It allows or drops traffic by source, destination, and port.
- It remembers connections, so replies are let through automatically.
- It checks its rules in order of priority and stops at the first rule that matches. The last rule usually drops everything that no earlier rule allowed.

#### 2.3.4 Pod networking

Our cluster uses Azure CNI Overlay, an AKS network mode in which Pod addresses come from `10.244.0.0/16`, a private range that exists only inside the cluster [4]. Pods can reach each other across Nodes, but nothing outside the cluster can reach a Pod directly. Outside traffic first arrives at a Node, and the Node passes it on to a Pod.

kube-proxy handles that last step, as in any standard Kubernetes cluster:

- It watches the Kubernetes API server for Services and turns them into iptables rules, the Linux kernel's packet filter (Appendix D.11).
- When a packet arrives for a Service address, such as the cluster's Public IP, the kernel applies those rules and rewrites the destination to a ready Pod [5]. This is DNAT.
- The packet never passes through the kube-proxy Pod itself. That Pod only writes the rules.

Appendix D.10 lists the cluster's Services and the Pod addresses behind them.

#### 2.3.5 HTTP routing inside the cluster

A Service forwards only by address and port. Routing by HTTP path or header needs a reverse proxy, and rules for it to follow.

The rules are Kubernetes objects from the Gateway API:

- A Gateway says where HTTP traffic enters the cluster, here on port 80.
- An HTTPRoute holds the routing rules, such as "requests for `/api` with this header go to the API's Service, `app-server`" [6]. Ours is part of the application's Helm chart (section 4.4, Appendix D.13).

The reverse proxy is Traefik [7]. It belongs to neither Kubernetes nor Azure, and runs as a single Pod (Appendix D.12):

- It watches the Kubernetes API server for Gateways and HTTPRoutes and builds its routing rules from them.
- Requests reach it through its own Service of type `LoadBalancer`. That Service is what gives the cluster its Public IP (section 2.5.3).
- For each request, it finds the matching rule and connects directly to a ready Pod behind that rule's Service.

### 2.4 Terraform and Helm

Terraform creates the infrastructure from files. Each block in a file describes one resource. This block, from `infra/azure/azure_resource_group.tf`, creates the resource group that holds the project:

```hcl
resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"   # rg-minij-dev
  location = var.location         # westeurope
  tags     = local.tags
}
```

A block has three parts:

- A resource type, here `azurerm_resource_group`.
- A name used inside the code, here `main`.
- Settings, here `name`, `location`, and `tags`.

Other blocks refer to this one as `azurerm_resource_group.main.name`. Terraform uses these references to decide the order in which to create things. Two commands do the work, and a state file connects them:

- `terraform plan` shows what would change.
- `terraform apply` makes the changes.
- A state file records what Terraform has created, so the next plan can compare against it [8].

Helm installs software into the cluster. It packages a set of Kubernetes objects as a chart, which has two parts:

- Templates, the object descriptions with blanks to fill in. For our own chart, they are in `deploy/helm/app/templates/`.
- Values, the settings that fill the blanks, such as the image version. For our own chart, they are in `deploy/helm/app/values.yaml`.

We use Helm for two charts (Appendix D.14):

- Traefik, from Traefik's public chart, with our settings in `deploy/traefik/values.yaml`.
- Our own chart, `deploy/helm/app`, which installs the web page and the API.

`helm upgrade --install` installs the chart, or upgrades it if it is already installed. Every install or upgrade is saved as a numbered revision, and `helm rollback` returns to an earlier revision if a new one is bad [9].

### 2.5 Azure services

This section describes the Azure resources in the project. Each subsection starts with what creates the resource.

#### 2.5.1 Resource groups

Created by Terraform (`rg-minij-dev`) and by AKS (the `MC_` group, together with the cluster).

A resource group is a folder for Azure resources. Permissions and costs can be read per group, and deleting a group deletes everything in it. Section 2.2.3 describes what each of our two groups holds (Appendix D.15). Deleting the cluster also deletes its `MC_` group.

#### 2.5.2 Azure Front Door

Created by Terraform, in `infra/azure/azure_front_door.tf`.

Front Door is Microsoft's global reverse proxy [10]. Browsers connect to an anycast address, so they reach a nearby Microsoft location, and Front Door ends the HTTPS connection there with a certificate that Microsoft manages. It then forwards the request to an origin, the server behind it, and adds the header `X-Azure-FDID` with the ID of the Front Door profile. A Front Door setup has four parts:

- The profile holds the other three parts and owns that ID.
- The endpoint is the public hostname that browsers use.
- The origin is the server that requests are forwarded to.
- The route decides which requests go to which origin, and over which protocol.

These shortened blocks create our Front Door:

```hcl
resource "azurerm_cdn_frontdoor_profile" "main" {
  name                = "afd-${local.name}"
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = "Standard_AzureFrontDoor" # policy: Premium is denied in our subscription
}

resource "azurerm_cdn_frontdoor_endpoint" "main" {
  name                     = local.name # -> <name>-<hash>.<zone>.azurefd.net
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main.id
}

resource "azurerm_cdn_frontdoor_origin" "gateway" {
  host_name          = local.gateway_fqdn   # minij-gw-dev.westeurope.cloudapp.azure.com
  origin_host_header = local.gateway_fqdn
  http_port          = 80
}

resource "azurerm_cdn_frontdoor_route" "default" {
  patterns_to_match      = ["/*"]
  https_redirect_enabled = true
  forwarding_protocol    = "HttpOnly" # TLS ends at Front Door
}
```

The route accepts every path, redirects HTTP to HTTPS, and forwards to the origin over plain HTTP (Appendix D.16). The origin is the hostname of the cluster's Public IP, described next (Appendix D.17).

#### 2.5.3 Public IP and Load Balancer

Created by AKS, in the `MC_` group.

A Public IP address is an Azure resource of its own:

- It can carry a DNS label, which gives it a name of the form `<label>.<region>.cloudapp.azure.com`.
- A DNS label must be unique within its region.

Azure Load Balancer works at layer 4 (section 2.3.2). It has three parts:

- A frontend IP, the Public IP address that connections arrive on.
- A backend pool, the machines that it forwards connections to. Here, the pool is our Nodes.
- A health probe, which checks the machines and takes any that stop answering out of the pool.

One Load Balancer setting matters for this project. With floating IP enabled, the Load Balancer forwards each packet without changing its destination address. The Node therefore still sees the Public IP as the destination. The iptables rules in step 5 of section 3.1 match on that address (Appendix D.18).

AKS creates the gateway IP, the Public IP that receives Front Door's traffic, for Traefik's Service, the only Service of type `LoadBalancer` in the cluster:

1. Helm creates the Service. Kubernetes gives it a cluster address, and its public address shows as `<pending>`.
2. The Azure cloud provider notices the Service. It creates a Public IP, adds a frontend, a rule, and a health probe to the Load Balancer, and writes an NSG rule (section 3.4).
3. The cloud provider writes the Public IP into the Service. kube-proxy adds the IP to its rules, and Traefik copies it to the Gateway.

Annotations on the Service control details such as the DNS label [11]. Section 4.3 shows the annotations we use.

#### 2.5.4 Virtual Network and NSG

Created by AKS, in the `MC_` group, together with the cluster.

A Virtual Network (VNet) is a private network in Azure. It has an address space and is divided into subnets (section 2.3.1).

A network security group (NSG) is Azure's firewall for virtual machines, and it works as section 2.3.3 describes. It can be attached to a whole subnet or to a single network interface.

A rule can name a service tag instead of an address range. A service tag is a list of IP ranges that Microsoft keeps up to date for one of its services. `AzureFrontDoor.Backend` is the tag for the addresses that Front Door uses to reach origins [12].

When AKS creates the network itself, as in our cluster, it attaches its NSG to the Node subnet. If we brought our own subnet, AKS would leave that subnet alone and change only the NSG settings of the network interfaces [13].

#### 2.5.5 Container registry

Created by Terraform, in `infra/azure/azure_container_registry.tf`.

Azure Container Registry is a private registry for container images:

- We use the Basic tier, the cheapest one.
- Password login is turned off, so every pull and push needs an Azure identity with the right role (section 2.5.6). Appendix D.19 shows both settings in the Azure portal.

This is the block:

```hcl
resource "azurerm_container_registry" "main" {
  name                = "acr${var.prefix}${var.environment}"   # acrminijdev
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Basic"
  admin_enabled       = false   # no password login
}
```

#### 2.5.6 Identities and role assignments

Created by Terraform, except the kubelet identity, which AKS creates together with the cluster.

Azure decides who may do what with two building blocks:

- A managed identity is an Azure account for a program instead of a person, so the program never handles a password.
- A role assignment gives one identity one role on one scope.

The scope can be a resource group or a single resource.

Three identities matter in this project:

- The Nodes use the cluster's kubelet identity to pull images from the registry.
- The pipeline uses a managed identity for GitHub to push images.
- The administrator uses their own account to run Terraform, deploy into the cluster, and manage it.

This assignment, from `infra/azure/azure_aks.tf`, lets the Nodes pull from the registry:

```hcl
resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
}
```

Read as who, what, and where, it says:

- Who: the kubelet identity (`principal_id`).
- What: the role `AcrPull`, which allows pulling images.
- Where: the registry (`scope`).

Appendix D.22 shows this assignment in the Azure portal, next to the GitHub identity's `AcrPush`.

The GitHub identity's assignments are in `infra/azure/integration_github.tf`. There are only two:

```hcl
role_assignments = {
  acr_push = {
    scope = azurerm_container_registry.main.id
    role  = "AcrPush"
  }
  rg_reader = {
    scope = azurerm_resource_group.main.id
    role  = "Reader"
  }
}
```

`AcrPush` lets the pipeline push images. `Reader` lets `az acr login` look the registry up by name (Appendix D.20).

The administrator's access is also in `infra/azure/azure_aks.tf`. This assignment lets the person who runs Terraform manage the cluster and deploy into it:

```hcl
resource "azurerm_role_assignment" "user_aks_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}
```

`principal_id` is whoever is logged in to Azure when Terraform runs. The assignment is needed because the cluster has no local admin account, and being an owner of the Azure subscription gives no rights inside Kubernetes (Appendix D.21).

Appendix B lists every role assignment.

### 2.6 Login without a stored password

A pipeline usually logs in to Azure with a stored password, which can leak. With OpenID Connect (OIDC), GitHub gives each job a short-lived signed token that says which repository and environment it comes from. Azure is set up in advance to trust tokens with exactly that description, and returns temporary access [14]. GitHub stores no password.

In minijourney, that setup is a federated credential on the GitHub identity from section 2.5.6:

```hcl
federated_credential = {
  name    = "github-${var.github_environment}"
  issuer  = "https://token.actions.githubusercontent.com"
  subject = local.github_oidc_subject
}
```

The identity accepts only tokens issued by GitHub whose subject names our repository and the environment `dev` (Appendix D.23).

## 3. Architecture

### 3.1 Following one request

Figure 2 shows the path of one request, `GET /api/hello`, in six numbered steps, and the list below follows the same numbers.

![One request from the browser to the API, in six numbered steps: Front Door, the Public IP and Load Balancer, the NSG, then the iptables rules, the Traefik Pod and the application's Pods inside the Worker Node. The Control Plane sits outside the path and sends rules to the kube-proxy Pod and the Traefik Pod](figures/figure-2-request-path.png)

Figure 2. One request from the browser to a Pod. The large frame is the Worker Node, an Azure virtual machine that AKS keeps in the `MC_` group. The tag under each box says what creates it: Terraform, AKS, or Helm. The figure shows ports and address ranges instead of single addresses, because the addresses change on every rebuild. The list below uses the addresses of the stack tested in chapter 5.

<!-- Source of the request-path figure: figures/figure-2-request-path.json, an archify architecture spec. Re-render and re-export the PNG with archify if the design changes. -->

1. Browser to Front Door. The browser looks up the Front Door hostname, `minij-dev-bhgsaqageed6a2gt.z02.azurefd.net`, and connects over HTTPS on port 443 to a nearby Microsoft location (section 2.5.2).
2. Front Door to the Public IP. Front Door ends the HTTPS connection and adds the header `X-Azure-FDID` with our profile's ID. It then opens a new HTTP connection to `minij-gw-dev.westeurope.cloudapp.azure.com` on port 80, which resolves to `135.236.115.152`. This is the first proxy.
3. Load Balancer to the Node. With floating IP (section 2.5.3), the packet reaches a Node still addressed to `135.236.115.152:80`. There is only one Node, so it is always the one that runs Traefik.
4. NSG. The NSG on the Node subnet drops the packet unless it comes from Front Door's addresses. This is the first filter (section 3.4).
5. Node to the Traefik Pod. The Node's iptables rules, written by the kube-proxy Pod, rewrite the destination to the Traefik Pod, `10.244.0.240:8000`, and the source to the Node, `10.224.0.4`. The connection stays the same. This is the address translation. The source changes because Traefik's Service keeps the default `externalTrafficPolicy: Cluster` (Appendix D.24), which lets any Node forward the packet, even to a Pod on another Node. Traefik's reply therefore goes back to the forwarding Node, which undoes both changes [15].
6. Traefik Pod to the API Pod. Traefik answers 404 unless `X-Azure-FDID` holds our ID. This is the second filter. The path starts with `/api`, so Traefik opens a new connection to a ready API Pod, `10.244.0.123:8080`. Any other path would go to the web page's Pod. This is the second proxy.

Table 1 shows the addresses after each step.

| Step | Source | Destination | Changed by |
|---|---|---|---|
| 1 | Browser | Front Door, port 443 | |
| 2 to 4 | Front Door | `135.236.115.152:80` | Proxy (new connection) |
| 5 | `10.224.0.4` | `10.244.0.240:8000` | DNAT and SNAT (same connection) |
| 6 | `10.244.0.240` | `10.244.0.123:8080` | Proxy (new connection) |

Table 1. The addresses at each step.

The list leaves out two details:

- The response. The API answers with JSON and its version, and the response goes back the same way.
- The Control Plane. It gave the kube-proxy Pod the Services and the Traefik Pod the HTTPRoutes ahead of time, as the dashed arrows from the Control Plane show.

Section 5.2 shows how we checked these steps on the running system.

### 3.2 What runs where

The cluster has one Node, and every Pod runs on it. During the tests in chapter 5 it ran 17 Pods, and only three of them were ours (Appendix D.25).

![The Pods on the Node.](figures/figure-pods-on-node.png)

Figure 3. The Pods on the Node.

The AKS Pods are of two kinds, and section 2.2.4 says what each one does:

- Agents. Every Node runs one copy of each of six AKS agents. A second Node would add six more Pods.
- Services. AKS also runs cluster-wide services, such as the cluster DNS (`coredns`). Each is one Deployment for the whole cluster, with one or two replicas on any Node.

All these Pods share one Node Pool, named `system`:

- The pool is in System mode, so AKS may place its own Pods there (section 2.2.2). It also accepts any other Pod, so ours run next to AKS's.
- The pool has one Node. When the Pods' resource requests no longer fit on it, the autoscaler adds a second Node, the pool's maximum.
- The one Node has room to spare. During the tests in chapter 5 it used 6% of its CPU and 24% of its memory (Appendix D.26).

A separate Node just for AKS's Pods would therefore mostly sit idle. Section 3.5 explains why we accepted one shared pool.

### 3.3 Address plan

| Range | Used for | Example |
|---|---|---|
| `10.224.0.0/16` | The Node subnet `aks-subnet`, in the VNet `aks-vnet-13829910` (`10.224.0.0/12`) that AKS creates | `10.224.0.4`, the Node |
| `10.244.0.0/16` | Pods (overlay, outside the VNet) | `10.244.0.240`, the Traefik Pod |
| `10.51.0.0/16` | Kubernetes Services (virtual addresses) | `10.51.0.10`, the cluster DNS |

Table 2. Address ranges.

The ranges must not overlap, or routing would be ambiguous. We let AKS create the Node network, because nothing else in the project needs to share it. With the overlay, Pods take no addresses from it, so the subnet only has to fit the Nodes. Azure keeps the first four addresses of every subnet for itself, which is why the Node's address is `10.224.0.4`.

The Load Balancer `kubernetes` (section 2.2.3) has two Public IPs:

- `135.236.115.152`, the gateway IP, has the name `minij-gw-dev.westeurope.cloudapp.azure.com`. It receives Front Door's traffic and passes it on to Traefik (Appendix D.27).
- `20.13.98.178` has no name. AKS creates it with the cluster and uses it for traffic that the Nodes send out to the internet.

### 3.4 Restricting access

The gateway IP can be reached from anywhere, so two filters protect it.

| Filter | Where | Lets through |
|---|---|---|
| NSG rule | The Node subnet, step 4 | Only traffic from Front Door's addresses |
| Header check | Traefik (the HTTPRoute), step 6 | Only requests with our Front Door's ID in `X-Azure-FDID` |

Table 3. The two filters.

The NSG is called `aks-agentpool-13829910-nsg` and sits on `aks-subnet` (Appendix D.28). Its incoming rules, in the order they are checked, are:

1. Priority 500, written by AKS for Traefik's Service. It allows TCP traffic from `AzureFrontDoor.Backend` to `135.236.115.152` on port 80.
2. Priority 65000, a default rule. It allows traffic from inside the VNet.
3. Priority 65001, a default rule. It allows the Load Balancer's health probe.
4. Priority 65500, a default rule. It denies all other incoming traffic.

A request from the internet that doesn't come from Front Door matches none of the first three rules, so the last rule drops it.

The NSG alone is not enough, because Front Door's addresses are shared by every Front Door customer, and an attacker could point their own Front Door at our IP. The header check closes that gap, since only our Front Door sends our ID. Microsoft recommends this combination for origins that can't use Private Link [12]. The header check in turn depends on the NSG. The ID is not a secret, so without the NSG anyone who knew it could send the header themselves.

### 3.5 Why it looks like this

**AKS instead of one virtual machine.** A virtual machine behind Front Door would cost about €115 a month instead of about €135, and it would be simpler to run. We chose AKS for the reason given in section 1.1. For this application alone, AKS costs more than it needs to.

**A Public IP instead of a private connection.** The cleanest design would give the cluster no public address, and Front Door would reach it through Private Link, which section 1.3 rules out. With a Public IP, the two filters (NSG rule and Header check) in section 3.4 are necessary.

**HTTPS only up to Front Door.** Front Door provides the certificate, so the cluster needs none. The cost is that the hop from Front Door to the cluster is plain HTTP. We accepted that for a test environment.

**A fixed hostname instead of a fixed IP.** Front Door needs an origin address that survives a rebuild:

- The problem. AKS creates the Public IP and deletes it when the cluster is rebuilt, so the address changes.
- Our choice. Front Door points at the IP's hostname, `minij-gw-dev.westeurope.cloudapp.azure.com`, which stays the same.
- The alternative. A fixed IP created in Terraform would need two more annotations on Traefik's Service, `azure-pip-name` and `azure-load-balancer-resource-group`, and the Network Contributor role on `rg-minij-dev` for the cluster's identity.
- The remaining risk. A DNS label is unique within its region (section 2.5.3). If someone else takes `minij-gw-dev` while our stack is deleted, we have to choose a new one.

**One Node Pool instead of two.** We chose a smaller setup than AKS recommends:

- The recommendation. AKS recommends a separate System Pool for its own components [3].
- Our choice. One pool runs both AKS's Pods and ours.
- The reason. For a cluster this small, a second pool doubled the Node cost, and section 3.2 shows that the extra Node would mostly sit idle.
- The remaining risk. Our single pool is below Microsoft's minimums for production, which are at least two Nodes and machines with at least 4 vCPUs [3]. That is acceptable for a test environment, but not for a real one.

**Deploys from a laptop instead of from the pipeline.** A deploy needs rights inside the cluster, and someone has to hold them:

- The alternative. Deploying from GitHub Actions would give its identity rights in two systems, an Azure role for the Namespace `app` and a separate Kubernetes role for HTTPRoutes, which the Azure role doesn't cover.
- Our choice. A deploy runs from a laptop with the administrator's own login, so the pipeline needs no access to the cluster at all.
- The cost. A deploy is a manual step.

## 4. Setup

### 4.1 Build order

One script, `infra/scripts/up.sh`, builds the whole system from a laptop. It runs three steps in order, because each one needs the one before it.

| Step | Tool | Creates |
|---|---|---|
| 1. Azure resources | `terraform apply` | Front Door, cluster, registry, GitHub identity |
| 2. Inside the cluster | `deploy/deploy-local.sh` (kubectl, Helm) | Gateway API object types, Traefik, the application |
| 3. GitHub variables | `infra/scripts/set-github-vars.sh` | The five values the build pipeline reads |

Table 4. Build steps.

Each step converges, which makes the script safe to repeat:

- Each step compares what exists with the code and changes only the difference.
- Running `up.sh` again on a live stack is therefore safe.
- After a failure, the whole script can run again.

Terraform's state stays on the laptop:

- The state is a file on the laptop that runs the script.
- One person builds the stack from one laptop, so a shared copy in Azure would add a storage account without solving a problem.

Tearing down is one command, `infra/scripts/destroy.sh`:

- It runs `terraform destroy`.
- Deleting the cluster deletes its `MC_` group (section 2.5.1), and with it the gateway IP and the Load Balancer.
- So nothing inside the cluster has to be removed first.

### 4.2 Azure resources

One `terraform apply` creates the resources that section 2.5 lists as created by Terraform, and AKS then adds its own. These cluster settings produce the address ranges in Table 2 and the Node Pool in section 3.2:

```hcl
resource "azurerm_kubernetes_cluster" "main" {
  sku_tier               = "Free"
  local_account_disabled = true   # log in with an Azure identity only

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"   # Azure CNI Overlay: Pod IPs outside the VNet
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.51.0.0/16"
  }

  default_node_pool {
    name                 = "system"
    vm_size              = var.node_vm_size     # Standard_D2as_v6: 2 vCPU, 8 GB
    auto_scaling_enabled = true
    min_count            = var.node_min_count   # 1
    max_count            = var.node_max_count   # 2
  }
}
```

We set no `network_data_plane`, so AKS uses its default data plane, kube-proxy with iptables, rather than Cilium (Appendix D.29).

Section 2.5 shows the code for Front Door, the registry, and the role assignments. At this point the cluster exists, but nothing answers at the gateway hostname yet.

### 4.3 Cluster platform

`deploy/deploy-local.sh` first fetches the cluster's credentials with the administrator's own Entra ID login. It then installs everything inside the cluster, in this order:

1. The Gateway API object types, version 1.6.1, with `kubectl apply --server-side`. They are not part of Kubernetes itself, and the Traefik chart doesn't include them.
2. Traefik, chart version 42.1.3, with `helm upgrade --install`. Helm creates the Namespace `traefik`.
3. The application (section 4.4).

The script passes two annotations to Traefik's Service that connect the gateway IP to the rest of the design:

```
# Give the public IP the hostname minij-gw-dev.westeurope.cloudapp.azure.com
"service.beta.kubernetes.io/azure-dns-label-name": $label,
# Create the NSG rule: only Front Door may connect
"service.beta.kubernetes.io/azure-allowed-service-tags": "AzureFrontDoor.Backend"
```

The first gives the IP the hostname that Front Door points at. The script reads the label from Terraform's outputs, so Front Door's origin and the IP's name can't disagree. The second creates the NSG filter from section 3.4. Appendix D.24 shows both annotations on the running Service.

### 4.4 Application

The Helm chart creates two Deployments, two Services, and one HTTPRoute, all in the Namespace `app`, which Helm creates. The HTTPRoute holds both the routing and the header check. This is its rule for the API:

```yaml
- matches:
    - path: { type: PathPrefix, value: /api }
      headers:
        - { type: Exact, name: X-Azure-FDID, value: "<our Front Door ID>" }
  backendRefs:
    - name: app-server
      port: 80
```

A second rule sends all other paths to the web page, with the same header check. A request that matches neither rule gets a 404. The containers run without root rights and with a read-only file system. They get no Kubernetes token, because they never call the Kubernetes API server.

### 4.5 Build pipeline

Changes reach Azure along two paths, shown in Figure 4.

![Who changes what. No arrow leads from GitHub to the cluster.](figures/figure-who-changes-what.png)

Figure 4. Who changes what. No arrow leads from GitHub to the cluster.

**The pipeline.** The workflow `.github/workflows/build.yaml` runs when code under `server/` or `client/` changes on the `main` branch:

- It logs in to Azure with OIDC (section 2.6).
- It builds the two images.
- It pushes them to the registry, tagged with the Git commit.

The OIDC login needed one detail:

- GitHub sends this repository's tokens with numeric IDs in the subject, `repo:quang-pham-codeleap@173035195/minijourney@1454223792:environment:dev`.
- The federated credential therefore has to name those IDs too.

**The deploy.** A deploy runs from a laptop with `deploy-local.sh`:

- The script builds its own images inside the registry with `az acr build`, so the laptop needs no Docker.
- It tags them with the commit and installs them with `helm upgrade --install --atomic`.
- If the new Pods aren't ready within five minutes, Helm rolls back to the previous revision.

The deploy doesn't use the pipeline's images, so the pipeline mainly proves that every commit on `main` builds.

## 5. Results

### 5.1 How we tested

We rebuilt the stack from code and tested the running system with `curl`, `kubectl`, and `az`. Each test ran once, and we did no load testing.

### 5.2 Request path (Q1)

| Test | Expected | Result |
|---|---|---|
| Open the web page over HTTPS | 200 | Pass |
| Open it over HTTP | Redirect to HTTPS | Pass |
| Open a deep link in the web page | 200 | Pass |
| Call `/api/hello` | JSON with the version | Pass |

Table 5. Request path tests.

#### 5.2.1 From the browser

Two tests from outside the cluster check the two ends of the path:

- The web page loads in a browser (Figure 5).
- `curl` gets the redirect from HTTP to HTTPS and the API's answer (Figure 6).

![The web page at https://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net/.](figures/web-page.png)

Figure 5. The web page at https://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net/.

![The redirect from HTTP to HTTPS, and the API's answer.](figures/terminal-curl-redirect-and-api.png)

Figure 6. The redirect from HTTP to HTTPS, and the API's answer.

The commands in Figure 6:

- `curl -sI` asks for the headers of the plain HTTP address. `-I` asks only for headers, and `-s` hides curl's progress meter.
- `curl -s` calls `/api/hello` over HTTPS.

The output shows:

- `307 Temporary Redirect`, with a Location header that points at the same address over HTTPS. Front Door answers this itself, because its route redirects HTTP to HTTPS (section 2.5.2).
- `x-azure-ref`, an ID that Front Door adds to every response it sends.
- The API's JSON answer, with the version `a34a5d7c7ee7`, the commit that had been deployed.

So a request reaches the API Pod and the answer comes back. However, these curl requests can't show the steps in between, steps 2 to 6 in section 3.1, because those happen inside Azure and inside the cluster.

#### 5.2.2 Inside the cluster

Here, we will look how the traffic is being routed inside the Cluster. Two records inside the cluster show what happens between Front Door and the API:

- The Node's connection table, for steps 2 to 5.
- The API's log, for step 6.

Both records already exist, so they needed no extra setup. We sent one more request to `/api/hello` and read both right after it.

**The Node's connection table.** The Linux kernel on the Node keeps this table for the address translation in step 5:

- It has one entry for every connection that the Node translates.
- Each entry holds the addresses before and after the translation.
- The kube-proxy Pod uses the Node's own network, so a command run inside that Pod sees the Node's table.

The command in Figure 7:

- `kubectl exec -n kube-system ds/kube-proxy --` runs a command inside the kube-proxy Pod.
- `conntrack -L` lists the table, and `-d 135.236.115.152` keeps only the connections to the gateway IP.

![The Node's entry for a connection from Front Door to the gateway IP.](figures/terminal-conntrack-entry.png)

Figure 7. The Node's entry for a connection from Front Door to the gateway IP.

The output starts with two lines that only say which container kubectl chose and how many entries matched. The entry itself has two halves:

- The first half is the connection as it arrived, from `69.15.14.175` to `135.236.115.152` on port `80`. The source lies in `69.15.0.0/16`, one of the ranges in the service tag `AzureFrontDoor.Backend`. Therefore, we can conclude that:
	- Front Door opened the connection (step 2)
	- The Load Balancer passed it on with the destination unchanged (step 3)
	- The NSG let it through (step 4).
- The second half is the connection after the translation, written the way the reply travels, from the Traefik Pod `10.244.0.240:8000` to the Node `10.224.0.4`. So the kernel changed the destination to the Traefik Pod and the source to the Node (step 5).
- `ESTABLISHED` means the connection was still open. Front Door keeps its connections to the origin open and reuses them for later requests.

The connection table stops at the Traefik Pod. What Traefik does next shows up in the API's log.

**The API's log.** The API writes one line for every request it receives, including the address the request came from.

The command in Figure 8:

- `kubectl logs -n app deploy/app-server` prints the log of the API Pod.
- `--since=1m` keeps only the last minute, so the output holds our request and not the earlier ones.
- `grep /api/hello` keeps only the lines for requests to `/api/hello`, which drops the Node's health checks on `/api/healthz`.

![The API's log line for our request to `/api/hello`.](figures/terminal-api-log-line.png)

Figure 8. The API's log line for our request to `/api/hello`.

The line shows:

- `host` `minij-gw-dev.westeurope.cloudapp.azure.com`, the hostname that Front Door connected to in step 2. Traefik passed it on unchanged.
- `remoteAddress` `10.244.0.240`, the Traefik Pod. The request came from Traefik on a new connection, not from the Node (step 6).

Together, the two records give the addresses of every step inside Azure:

- Steps 2 to 4. Front Door, `69.15.14.175`, to the gateway IP, `135.236.115.152:80`.
- Step 5. The Node, `10.224.0.4`, to the Traefik Pod, `10.244.0.240:8000`.
- Step 6. The Traefik Pod, `10.244.0.240`, to the API Pod.

These are the same addresses as in Table 1 in section 3.1.

### 5.3 Access restriction (Q2)

| Test | Expected | Result | Shows |
|---|---|---|---|
| Call the gateway hostname directly from the internet | No connection | Pass | The NSG works |
| Call Traefik from inside the cluster, without the header | 404 | Pass | The header check works |

Table 6. Access restriction tests.

Section 3.4 puts two filters in front of the gateway IP. Each test checks one filter on its own:

- The NSG, which lets through only traffic from Front Door's addresses.
- The header check in Traefik, which lets through only requests with our Front Door's ID.

**The NSG.** The first test calls the gateway hostname straight from a laptop, without going through Front Door.

The command in Figure 9:

- `curl` calls `http://minij-gw-dev.westeurope.cloudapp.azure.com`, the hostname of the gateway IP.
- `-m 5` makes curl give up after 5 seconds.

![A direct call to the gateway hostname times out.](figures/terminal-nsg-timeout.png)

Figure 9. A direct call to the gateway hostname times out.

The output shows:

- `Connection timed out` after about 5 seconds.
- No answer at all, not even an error page. The NSG drops the packets without replying, so curl waits until it gives up.

This shows that the NSG works. It can't show that the header check works, because the request never reaches Traefik. The second test therefore starts inside the cluster, where the NSG doesn't apply.

**The header check.** The second test calls Traefik from a Pod inside the cluster, without the header `X-Azure-FDID`.

The command in Figure 10:

- `kubectl run test --image=curlimages/curl` starts a one-off Pod named `test` from an image that contains curl.
- `--restart=Never` runs the Pod once. `-i` prints its output in the terminal, and `--rm` deletes it when it finishes.
- `curl -si http://traefik.traefik/api/hello` calls Traefik through its cluster DNS name, the Service `traefik` in the Namespace `traefik`. `-i` includes the response headers, and `-s` hides curl's progress meter.

![Traefik rejects a request without our Front Door's ID.](figures/terminal-header-check-404.png)

Figure 10. Traefik rejects a request without our Front Door's ID.

The output shows:

- `HTTP/1.1 404 Not Found` and the body `404 page not found`. No rule in the HTTPRoute matches a request without the header, so Traefik has nowhere to send it.
- `pod "test" deleted`, so the test leaves nothing behind.

Each filter blocks on its own. A request reaches the application only if it passes both, so only requests through our own Front Door get in.

### 5.4 Build and deploy (Q3)

| Test                                                                    | Expected | Result |
| ----------------------------------------------------------------------- | -------- | ------ |
| Does the GitHub identity hold exactly the roles `AcrPush` and `Reader`? | Yes      | Pass   |

Table 7. Pipeline permission test.

Section 4.5 describes two ways that a new version reaches Azure. This section checks both:

- The pipeline builds and pushes images after it logs in with OIDC.
- The deploy script builds its own images and installs them from a laptop.

**The pipeline.** Pushing the commit `a34a5d7` to `main` started the workflow `build.yaml`. Figure 11 shows its run on GitHub.

![The pipeline run for the commit `a34a5d7` on GitHub.](figures/github-build-run.png)

Figure 11. The pipeline run for the commit `a34a5d7` on GitHub.

The page shows:

- The job Build and push images, which succeeded in 52 seconds.
- The step Azure login (OIDC), where the job logs in with a short-lived token from GitHub instead of a stored password (section 2.6).
- The steps Build and push server image and Build and push client image, which push both images to the registry, tagged with the full commit.

The pipeline's identity can push images and look up resources in `rg-minij-dev`, but it has no access to the cluster. Table 7 checks its role assignments (Appendix D.20).

**The registry.** The registry shows which images exist and which build made each one.

The command in Figure 12:

- `az acr repository show-tags` lists the tags of one image.
- `-n acrminijdev` names the registry, and `--repository minijourney/server` names the image.

![The tags of the image `minijourney/server` in the registry.](figures/terminal-acr-tags.png)

Figure 12. The tags of the image `minijourney/server` in the registry.

The output shows:

- `a34a5d7c7ee79b0e0fd8312f82264743b70661f0`, the full commit, which the pipeline uses as its tag.
- `a34a5d7c7ee7`, the short commit, which the deploy script uses as its tag.
- `2232816aee5e`, an image from an older commit.

Two tags for the same commit mean two separate builds. The deploy script built its own images with `az acr build` and didn't use the pipeline's (section 4.5).

### 5.5 Rebuild (Q4)

The whole stack was deleted and rebuilt from code. The rebuild ran in this order, in local time:

- 11:20. Terraform created the resource group.
- 11:28. Helm finished installing Traefik and the application, about eight minutes after the start.
- 11:48. A second deploy upgraded both Helm releases (Figure 13).

All the tests in sections 5.2 to 5.4 ran on this rebuilt stack and passed.

![`helm history app -n app` lists the application's two revisions, the install at 11:28 and the upgrade at 11:48. Revision 2 is `deployed`, and `helm rollback app 1 -n app` would return to revision 1.](figures/terminal-helm-history.png)

Figure 13. `helm history app -n app` lists the application's two revisions, the install at 11:28 and the upgrade at 11:48. Revision 2 is `deployed`, and `helm rollback app 1 -n app` would return to revision 1.

### 5.6 Answers and limitations

The four questions have these answers:

- Q1. A request passes two reverse proxies, Front Door and Traefik, and one address translation on the Node. The Node's connection table and the API's log in section 5.2.2 show each of these steps on a real request.
- Q2. The NSG drops traffic that doesn't come from Front Door, and the header check rejects requests from any other Front Door profile. One test per filter confirmed this (section 5.3).
- Q3. No password is stored anywhere. The pipeline logs in with a short-lived OIDC token and has no access to the cluster, as Table 7 confirms. A person deploys with their own Entra ID login (section 4.3).
- Q4. Yes. The stack was rebuilt from code in about eight minutes and passed every test (section 5.5).

The design has these limitations:

- Traffic between Front Door and the cluster is not encrypted.
- Nothing limits how many requests one client can send.
- There is no filtering between Pods. Any Pod can connect to any other Pod.
- Each component runs as a single copy, on a single Node. If the Node fails, the application is down until AKS replaces it.
- There is no monitoring. Problems are found only by looking.
- Deploys are manual. A merge to `main` builds new images but doesn't put them in the cluster.

The next steps, in order, are: encrypt the hop from Front Door to Traefik, add network policies so that only Traefik can reach the application, run two copies of each component, and add monitoring.

## 6. Conclusion

### 6.1 What we set out to build

We started with a bigger goal than the system in this report. We wanted to rebuild a production-style Azure hosting setup, the kind used for real projects, and learn each part by running it ourselves. The initial version had:

- Two Node Pools, one for AKS's components and one for the application, with the Cilium data plane instead of kube-proxy.
- Our own VNet with a dedicated subnet for the cluster, and a fixed Public IP created in Terraform.
- A web application firewall (WAF) on Front Door, with a rate limit per client address.
- Key Vault, with a secret that the API read through the Key Vault CSI driver and workload identity.
- A pipeline that also deployed into the cluster, with its own Kubernetes roles.
- Terraform state in an Azure storage account, shared instead of kept on one laptop.

### 6.2 What we cut, and why

The first version worked, but it had more parts than we could understand, test, and explain in a project of this size. Over the weeks we removed every part that didn't serve the four research questions.

| Removed                                          | Why                                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Key Vault, the CSI driver, and workload identity | Getting a secret into a Pod has nothing to do with networking, our main focus.                                                                                                                                                                                                                                                                                                      |
| The Front Door WAF                               | Its only rule was the rate limit, which is part of neither the routing nor the two filters.                                                                                                                                                                                                                                                                                         |
| Our own VNet, subnet, and fixed Public IP        | AKS already creates a VNet and a subnet for the Nodes by itself (section 3.3). Our own would only matter if something else had to share the cluster's network, such as a database, a peered network, or an office connection, and nothing does. Only Front Door connects to the cluster, and it uses a hostname that survives a rebuild, so the IP itself can change (section 3.5). |
| The second Node Pool                             | It doubled the Node cost, and the second Node would mostly sit idle (section 3.2).                                                                                                                                                                                                                                                                                                  |
| Cilium                                           | We didn't need it. AKS's default, kube-proxy, already does the address translation with standard iptables rules (section 2.3.4). Cilium pays off in larger clusters that need rules for which Pods may talk to each other, or that run many Services.                                                                                                                              |
| Deploys from the pipeline                        | The pipeline needed rights in both Azure and Kubernetes (section 3.5).                                                                                                                                                                                                                                                                                                              |
| The remote Terraform state                       | One laptop builds the stack, so a shared copy added a storage account without solving a problem (section 4.1).                                                                                                                                                                                                                                                                      |

Table 8. Parts removed from the first design.

None of these cuts changed the request path or the two filters. Some of them show up as limitations in section 5.6:

- Without the WAF, nothing limits how many requests one client can send.
- With one Node Pool, AKS's components and ours share one Node.

### 6.3 Difficulties

Most problems came from the limits of the shared test subscription and from details that the tools don't make obvious:

- Machine sizes. The first sizes we chose were either not offered in West Europe or had no quota in the subscription. We moved to `Standard_D2as_v6`, which fits the limit of 2 vCPUs.
- The WAF rule. A rule that should match every request was rejected, because Front Door doesn't accept the regular expression `.*`, which also matches an empty string. We had to match every request in a roundabout way, with a reversed IP match.
- The OIDC login. The subject that GitHub sends for this repository contains numeric IDs, so the federated credential has to name them too (section 4.5).
- Running without root. Kubernetes could only confirm that the API runs without root rights once the image used a numeric user ID, `65532`, instead of a user name.
- Tool changes. The Traefik chart no longer includes the Gateway API object types, so the deploy script installs them first (section 4.3).
- Slow permissions. A new Azure role assignment takes a few minutes to take effect. The first `terraform apply` failed when it wrote the Key Vault secret right after granting itself access, so we added a 90-second wait.
- Cost. At about €135 a month, the stack used most of the €200 budget (section 1.3). We deleted it between work sessions and rebuilt it from code when we needed it again.

### 6.4 What we learned

- Kubernetes on Azure is two systems working together. Azure runs the machines, the network, and the public addresses, and Kubernetes runs what is on them. Some Kubernetes objects, such as a Service of type `LoadBalancer`, make Azure create resources.
- Reaching a container from the internet takes several network hops. A request typically passes a proxy at the edge, a public IP and a load balancer, a firewall, an address translation on the Node, and a proxy inside the cluster.
- Each hop either forwards a connection or opens a new one. Knowing which is which explains the addresses that each part sees, and where to look when a request gets lost. It matters for security too. Behind a proxy, a firewall sees only the proxy's address and not the client's, and after the hop where HTTPS ends, anyone on the path can read the traffic.
- Protection works best in layers. A network filter decides who may connect, and a check in the proxy decides which requests are accepted.
- The managed defaults are a good place to start. Your own network design is only needed when the cluster has to share a network with other systems.
- Logs and connection tables show what really happened to traffic, which configuration alone can't.

## References

[1] Kubernetes documentation, "Kubernetes Components". https://kubernetes.io/docs/concepts/overview/components/

[2] Kubernetes documentation, "Service". https://kubernetes.io/docs/concepts/services-networking/service/

[3] Microsoft Learn, "Use system node pools in Azure Kubernetes Service (AKS)". https://learn.microsoft.com/en-us/azure/aks/use-system-pools

[4] Microsoft Learn, "Overview of Azure CNI Overlay networking in Azure Kubernetes Service (AKS)". https://learn.microsoft.com/en-us/azure/aks/concepts-network-azure-cni-overlay

[5] Kubernetes documentation, "Virtual IPs and Service Proxies". https://kubernetes.io/docs/reference/networking/virtual-ips/

[6] Kubernetes documentation, "Gateway API". https://kubernetes.io/docs/concepts/services-networking/gateway/

[7] Traefik documentation, "Kubernetes Gateway API". https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-gateway/

[8] HashiCorp, "State", Terraform documentation. https://developer.hashicorp.com/terraform/language/state

[9] Helm documentation, "Using Helm". https://helm.sh/docs/intro/using_helm/

[10] Microsoft Learn, "Azure Front Door overview". https://learn.microsoft.com/en-us/azure/frontdoor/front-door-overview

[11] Cloud Provider Azure documentation, "Azure LoadBalancer". https://cloud-provider-azure.sigs.k8s.io/topics/loadbalancer/

[12] Microsoft Learn, "Secure traffic to origins". https://learn.microsoft.com/en-us/azure/frontdoor/origin-security

[13] Microsoft Learn, "AKS frequently asked questions". https://learn.microsoft.com/en-us/azure/aks/faq

[14] GitHub Docs, "Configuring OpenID Connect in Azure". https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-azure

[15] Kubernetes documentation, "Using Source IP". https://kubernetes.io/docs/tutorials/services/source-ip/

## Appendix A: Glossary

| Term | Meaning |
|---|---|
| AKS | Azure Kubernetes Service, Azure's managed Kubernetes |
| Anycast | One IP address announced from many locations |
| CIDR notation | A way to write an address range as an address and the number of fixed bits, such as `10.224.0.0/16` |
| Cloud provider | The Azure component that creates Load Balancer rules, Public IPs, and NSG rules for Kubernetes Services |
| DNS label | The first part of the name `<label>.<region>.cloudapp.azure.com` that Azure gives a Public IP |
| DNAT, SNAT | Rewriting the destination or the source address of a packet |
| Front Door | Azure's global reverse proxy |
| Gateway API | The Kubernetes standard for HTTP entry points and routing |
| Helm | A package manager for Kubernetes applications |
| iptables | The Linux kernel's packet filter, which can also rewrite addresses |
| kube-proxy | The Kubernetes component that runs as a Pod on every Node and writes the iptables rules that translate Service addresses to Pod addresses |
| Managed identity | An Azure account for a program instead of a person |
| Node resource group | The `MC_` resource group where AKS keeps the resources it manages |
| NSG | Network security group, Azure's firewall for virtual machines |
| OIDC | OpenID Connect, a standard for signed identity tokens |
| Overlay network | A network in which Pods have addresses outside the Azure network's range |
| Role assignment | One role for one identity on one scope |
| Service tag | A list of IP ranges maintained by Microsoft |
| Subnet | A smaller address range inside a VNet. Every virtual machine gets its address from one subnet |
| Terraform state | Terraform's record of the resources it created |
| Traefik | The reverse proxy that routes requests inside the cluster |
| VNet | Virtual Network, a private network in Azure with its own address space |

## Appendix B: Roles

| Who | Role | Where | Purpose |
|---|---|---|---|
| Nodes (kubelet identity) | AcrPull | Registry | Pull images |
| GitHub | AcrPush | Registry | Push images |
| GitHub | Reader | Resource group `rg-minij-dev` | Look up resources |
| Administrator | AKS RBAC Cluster Admin | Cluster | Manage the cluster |

## Appendix C: Running costs

These are estimates based on list prices, with one Node.

| Item | Per month, about | When the cluster is stopped |
|---|---|---|
| Node (Standard_D2as_v6) | €65 | €0 |
| Front Door | €35 | €35 |
| Load Balancer and Public IPs | €20 | €20 |
| Disks | €10 | €10 |
| Container registry | €5 | €5 |
| Total | €135 | €70 |

## Appendix D: Command evidence

This appendix holds the commands and screenshots behind statements in chapters 2 to 4. Each entry names the section it supports, explains the command, shows its output, and explains what the output shows. All outputs come from the stack tested in chapter 5.

### D.1 The Node (section 2.1)

`kubectl get nodes` lists the Nodes, and `-o wide` adds columns such as the internal IP and the OS image.

![The cluster's single Node.](figures/terminal-nodes.png)

Figure D.1. The cluster's single Node.

The output shows:

- One row, so the cluster runs on a single Node.
- INTERNAL-IP `10.224.0.4`, which lies in the Node subnet `10.224.0.0/16` (section 3.3).
- EXTERNAL-IP `<none>`, because the Node has no public address of its own.
- OS-IMAGE and KERNEL-VERSION, which show an ordinary Ubuntu virtual machine with an Azure kernel.
- CONTAINER-RUNTIME containerd, the program that starts the containers.
- ROLES `<none>`, because AKS doesn't label its Nodes with a role.

### D.2 The application's Pods (section 2.1)

`kubectl get pods` lists Pods in the same way. `-n app` limits the list to the Namespace `app`.

![The API and web page Pods.](figures/terminal-app-pods.png)

Figure D.2. The API and web page Pods.

The output shows:

- READY `1/1`, so each Pod has one container and that container is ready.
- IP `10.244.0.190` for the web page and `10.244.0.123` for the API, both from the Pod range `10.244.0.0/16`.
- NODE, the Node from D.1, for both Pods.
- NOMINATED NODE and READINESS GATES `<none>`, because this project doesn't use those scheduling features.

### D.3 Namespaces (section 2.1)

`kubectl get namespaces` lists the Namespaces.

![The cluster's Namespaces.](figures/terminal-namespaces.png)

Figure D.3. The cluster's Namespaces.

The output shows:

- Six Namespaces. Helm created `app` and `traefik`, and the other four exist in every Kubernetes cluster.
- `kube-system`, one of those four, which holds AKS's own Pods (section 2.2.4).
- STATUS `Active` for all of them.

### D.4 The objects in app (section 2.1)

`kubectl get` accepts several object kinds at once, separated by commas. `deploy` and `svc` are short names for Deployments and Services.

![The Deployments, Services, and Pods in the Namespace app.](figures/terminal-app-objects.png)

Figure D.4. The Deployments, Services, and Pods in the Namespace app.

The output shows:

- READY `1/1` for each Deployment, one ready copy out of one wanted.
- TYPE ClusterIP for both Services, so they get only an address from the Service range `10.51.0.0/16` and no public address.
- The same two Pods as in D.2.

### D.5 One cluster, two APIs (section 2.2.1)

The two commands ask two different APIs about the same cluster:

- `az aks show` asks Azure's API about the cluster.
- `-g` names the resource group and `-n` names the cluster.
- `--query fqdn` picks one field, the API server's hostname. FQDN stands for fully qualified domain name, the complete hostname with every label up to the top-level domain, so DNS can resolve it without guessing a suffix.
- `kubectl cluster-info` asks the Kubernetes API where the Control Plane runs.

In this, we expect both answers to contain the same hostname.

![The API server's hostname from Azure's API and from the Kubernetes API.](figures/terminal-api-server-fqdn.png)

Figure D.5. The API server's hostname from Azure's API and from the Kubernetes API.

The output shows:

- Azure's answer, the hostname of the API server that Azure runs for us.
- The first line of `kubectl cluster-info`, with the same hostname on port 443.
- The other lines, which point at two add-ons, CoreDNS and metrics-server, that the API server can pass requests on to.

### D.6 The Node Pool (section 2.2.2)

`az aks nodepool list` lists the cluster's Node Pools, and `-o table` prints the answer as a table instead of JSON. On the Kubernetes side, `-L` adds one column for each label it names.

![The Node Pool system from Azure's side and from the Kubernetes side.](figures/terminal-node-pool.png)

Figure D.6. The Node Pool system from Azure's side and from the Kubernetes side.

The output shows:

- One pool in Azure's view, `system`, in mode System, with the machine size Standard_D2as_v6 and one Node at the moment.
- MaxPods `250`, the number of Pods one Node may run with Azure CNI Overlay.
- The same pool in the Kubernetes view, only as two labels on the Node, `agentpool=system` and `kubernetes.azure.com/mode=system`.

### D.7 The rg-minij-dev resource group (section 2.2.3)

`az resource list` lists every resource in a resource group, and `-g` names the group.

![The resources that Terraform created in rg-minij-dev.](figures/terminal-rg-resources.png)

Figure D.7. The resources that Terraform created in rg-minij-dev.

The output shows:

- The four resources from section 2.2.3: Front Door `afd-minij-dev`, the cluster object `aks-minij-dev`, the registry `acrminijdev`, and the GitHub identity `id-minij-github-dev`.
- A fifth row, `afd-minij-dev/minij-dev`, the Front Door endpoint. Azure lists it as a resource of its own, inside the Front Door profile.
- No Nodes, VNet, or Load Balancer. AKS keeps those in the `MC_` group (D.8).

### D.8 The MC_ resource group (section 2.2.3)

The command from D.7 lists the resources in the `MC_` group when `-g` names that group.

![The resources that AKS created in the MC_ group.](figures/terminal-mc-resources.png)

Figure D.8. The resources that AKS created in the MC_ group.

The output shows:

- Seven resources, all created by AKS. They are the scale set that runs the Nodes, the VNet, the NSG, the Load Balancer `kubernetes`, two Public IPs, and the kubelet identity.
- The Public IP `kubernetes-a5b3…`, which is the gateway IP, and one with a random name, which is the outbound IP (section 3.3).
- ResourceGroup in lower case on some rows, because Azure treats resource group names as case-insensitive.

### D.9 AKS's own Pods (section 2.2.4)

The command from D.2 lists AKS's own Pods when it points at the Namespace `kube-system`.

![AKS's own Pods, all on the one Node.](figures/terminal-kube-system-pods.png)

Figure D.9. AKS's own Pods, all on the one Node.

The output shows:

- 14 Pods, all on the same Node.
- IP `10.224.0.4`, the Node's own address, for the agents that must run on every Node, such as kube-proxy and azure-cns. They use the Node's network directly.
- IPs from the Pod range for the others, such as coredns and metrics-server.
- READY values such as `2/2` or `4/4`, which mean that a Pod has several containers.

### D.10 Services and EndpointSlices (section 2.3.4)

`-A` lists objects in all Namespaces. An EndpointSlice lists the Pod addresses behind one Service.

![All Services, and the Pod addresses behind the two Services in app.](figures/terminal-services-endpointslices.png)

Figure D.10. All Services, and the Pod addresses behind the two Services in app.

The output shows:

- TYPE LoadBalancer and an EXTERNAL-IP only for Traefik's Service, which holds the gateway IP `135.236.115.152` (section 2.5.3).
- PORT(S) `80:30746/TCP`, which means port 80 on the Service, plus port 30746 on every Node, a NodePort that Kubernetes opens for every LoadBalancer Service.
- A CLUSTER-IP from `10.51.0.0/16` for every other Service, including `kubernetes`, the API server, and `kube-dns`, the cluster DNS at `10.51.0.10`.
- ENDPOINTS, where `app-client` and `app-server` each lead to one Pod address on port 8080. The containers listen on 8080, although the Services themselves listen on port 80.

### D.11 kube-proxy's mode (section 2.3.4)

`kubectl logs` prints a Pod's log. `ds/kube-proxy` lets kubectl pick the kube-proxy Pod by itself, and `grep Proxier` keeps the line that names the mode.

![The kube-proxy log line `Using iptables Proxier`.](figures/terminal-kube-proxy-mode.png)

Figure D.11. The kube-proxy log line `Using iptables Proxier`.

The output shows that kube-proxy runs in iptables mode, so it writes the Services into the Node's iptables rules.

### D.12 The Traefik Pod (section 2.3.5)

The command from D.2 lists the Pods in the Namespace `traefik`.

![The single Traefik Pod.](figures/terminal-traefik-pod.png)

Figure D.12. The single Traefik Pod.

The output shows:

- One Traefik Pod, with the IP `10.244.0.240`.
- The address that step 5 in section 3.1 translates the gateway IP to.

### D.13 The Gateway and the HTTPRoute (section 2.3.5)

Three commands look at the two Gateway API objects that bring traffic into the app. The first two list the objects. The third prints the routing rules of the HTTPRoute.

The input:

- `kubectl get gateway -n traefik` lists the Gateways in the Namespace `traefik`. `-n` picks the Namespace. The Traefik chart creates its Gateway there.
- `kubectl get httproute -n app` lists the HTTPRoutes in the Namespace `app`, where our Helm chart creates its HTTPRoute.
- `kubectl describe httproute app -n app` prints the HTTPRoute named `app` in detail. The name comes from the Helm release name. `kubectl get` prints only one summary line per object, so the rules need `describe`.
- `| grep -A 28 Rules:` keeps only the routing rules, since the rest of the output is metadata and status that this section doesn't need. The two rules take up 28 lines.

![The Gateway, the HTTPRoute, and its two rules with their path and header matches.](figures/terminal-gateway-httproute.png)

Figure D.13. The Gateway, the HTTPRoute, and its two rules with their path and header matches.

The output shows:

- One Gateway, `traefik-gateway`, in the Namespace `traefik`.
- CLASS `traefik`, the GatewayClass. It names the controller that handles the Gateway, here Traefik.
- ADDRESS, the gateway IP, which Traefik copies from its Service (section 2.5.3).
- PROGRAMMED `True`, which means Traefik has accepted the Gateway and serves it.
- One HTTPRoute, `app`, with no HOSTNAMES, so it matches requests for any hostname.
- Two rules under `Rules:`. Each rule has Backend Refs, where a matching request goes, and Matches, which requests the rule accepts.
- Backend Refs of Kind `Service` on Port `80`, `app-server` in the first rule and `app-client` in the second. The empty Group means the core Kubernetes API group, where Services live.
- Weight `1`, so each rule sends all its traffic to its one Service.
- A header match of Type `Exact` on `X-Azure-FDID` in both rules, with our Front Door ID as the Value. A request must carry this header with exactly this value. Front Door adds it to every request it forwards, so a request that skips Front Door matches no rule.
- A path match of Type `PathPrefix`, `/api` in the first rule and `/` in the second. A prefix matches whole path segments, so `/api` matches `/api/users` but not `/apix`, and `/` matches every path.
- No conflict between the two paths. When both rules match, the Gateway API picks the rule with the longer path, so `/api/users` goes to `app-server` whatever the order of the rules.

### D.14 Helm releases (section 2.4)

`helm list -A` lists the Helm releases in all Namespaces.

![Our two Helm releases, and a third that AKS manages.](figures/terminal-helm-releases.png)

Figure D.14. Our two Helm releases, and a third that AKS manages.

The output shows:

- REVISION `2` for both of our releases, because the second deploy at 11:48 upgraded them (section 5.5).
- CHART, the chart and version of each release, such as `traefik-42.1.3` for Traefik.
- `aks-managed-overlay-upgrade-data` in `kube-system`, a release that AKS owns and updates on its own, so its revision number keeps growing.

### D.15 The resource groups in the Azure portal (section 2.5.1)

The Azure portal lists the resource groups of the Playground subscription, here filtered by the name `minij`.

![The project's two resource groups in the Azure portal, filtered by name.](figures/portal-resource-groups.png)

Figure D.15. The project's two resource groups in the Azure portal, filtered by name.

The page shows:

- Only the two groups of this project.
- `rg-minij-dev`, which holds what Terraform creates, and `MC_rg-minij-dev_aks-minij-dev_westeurope`, which holds what AKS creates (section 2.2.3).
- West Europe as the location of both.

### D.16 Front Door manager (section 2.5.2)

Front Door manager in the Azure portal lists each endpoint with its routes.

![Front Door manager, with the endpoint and the route default, which forwards to the origin group og-gateway.](figures/portal-front-door-manager.png)

Figure D.16. Front Door manager, with the endpoint and the route default, which forwards to the origin group og-gateway.

The page shows:

- The endpoint `minij-dev-bhgsaqageed6a2gt.z02.azurefd.net`, enabled.
- One route, `default`, which sends requests to the origin group `og-gateway`.
- No security policy, because the project uses no web application firewall.

### D.17 The Front Door origin (section 2.5.2)

The origin group `og-gateway` in Front Door manager lists its origins, and opening an origin shows its settings.

![The origin `gateway`, which points Front Door at the gateway hostname.](figures/portal-front-door-origin.png)

Figure D.17. The origin `gateway`, which points Front Door at the gateway hostname.

The page shows:

- Host name `minij-gw-dev.westeurope.cloudapp.azure.com`, the DNS name of the gateway IP (Appendix D.27).
- The same name as the origin host header.
- HTTP port `80`, the port Front Door uses because the route forwards over plain HTTP.
- The origin is enabled.

### D.18 The Load Balancer rule (section 2.5.3)

The Load balancing rules page of a Load Balancer lists its rules, and opening a rule shows its settings.

![The rule that AKS created for Traefik's Service, with floating IP enabled.](figures/portal-lb-rule.png)

Figure D.18. The rule that AKS created for Traefik's Service, with floating IP enabled.

The page shows:

- Protocol TCP, with port `80` on both the frontend and the backend.
- The frontend IP configuration of the gateway IP, and the backend pool `kubernetes`, which holds the Node.
- A health probe for the rule.
- Floating IP enabled, the setting that section 2.5.3 relies on.

### D.19 The container registry (section 2.5.5)

The Overview page of a container registry shows its tier, and the Access keys page shows whether password login is on.

![The registry acrminijdev's Overview page, with the Basic pricing plan.](figures/portal-acr-overview.png)

![The registry acrminijdev's Access keys page, with the admin user turned off.](figures/portal-acr-access-keys.png)
Figure D.19. The registry `acrminijdev`, on the Basic tier and with the admin user turned off.

The pages show:

- Pricing tier Basic.
- Login server `acrminijdev.azurecr.io`.
- Admin user turned off, so the registry has no username and password to log in with. This is what `admin_enabled = false` sets in Terraform.

### D.20 The GitHub identity's roles (section 2.5.6)

`az role assignment list` lists role assignments. `--assignee` takes the principal ID of the GitHub identity, and `--all` searches every scope instead of only the subscription.

![The GitHub identity's two role assignments.](figures/terminal-github-identity-roles.png)

Figure D.20. The GitHub identity's two role assignments.

The output shows:

- Exactly two roles, AcrPush on the registry `acrminijdev` and Reader on the resource group `rg-minij-dev`. Neither scope includes the cluster.
- Principal `73bc6395…`, the identity's client ID. It differs from the principal ID that `--assignee` takes, although both name the same identity.

### D.21 The administrator's access (section 2.5.6)

`kubectl auth whoami` shows which user kubectl acts as. `kubectl auth can-i` asks the API server whether that user may perform one action, here creating Deployments in `app`.

![kubectl acts as the administrator's Entra ID account.](figures/terminal-auth-whoami.png)

Figure D.21. kubectl acts as the administrator's Entra ID account.

The output shows:

- Username, the administrator's Entra ID account, so kubectl acts as a person and not as a shared admin account, which the cluster doesn't have.
- Groups, the Entra ID groups of that account, plus `system:authenticated`, which Kubernetes adds for every signed-in user.
- The answer `yes`, which comes from the role assignment Azure Kubernetes Service RBAC Cluster Admin in section 2.5.6.

### D.22 The registry's role assignments (section 2.5.6)

The Access control (IAM) page of a resource in the Azure portal lists who holds which role on it.

![The two role assignments on the registry acrminijdev.](figures/portal-acr-role-assignments.png)

Figure D.22. The two role assignments on the registry acrminijdev.

The page shows:

- `AcrPull` for `aks-minij-dev-agentpool`, the kubelet identity, so the Nodes can pull images.
- `AcrPush` for `id-minij-github-dev`, the GitHub identity, so the pipeline can push images.
- No other assignments on the registry itself.

### D.23 The federated credential (section 2.6)

The Federated credentials page of the GitHub identity lists the external identities it trusts. The page is widened so that the whole subject fits.

![The federated credential and the exact subject that Azure trusts.](figures/portal-federated-credential.png)

Figure D.23. The federated credential and the exact subject that Azure trusts.

The page shows:

- One credential, `github-dev`.
- Issuer, GitHub's token service.
- Subject, which names the repository and the environment `dev`, with the numeric IDs that GitHub adds (section 4.5).

### D.24 Traefik's Service (section 3.1)

`kubectl describe svc` prints one Service in detail.

![Traefik's Service, as `kubectl describe` prints it.](figures/terminal-traefik-service.png)

Figure D.24. Traefik's Service, as `kubectl describe` prints it.

The output shows:

- The two annotations from section 4.3, the DNS label `minij-gw-dev` and the service tag `AzureFrontDoor.Backend`.
- LoadBalancer Ingress `135.236.115.152` and Port `80`, where the traffic arrives.
- Endpoints `10.244.0.240:8000`, the Traefik Pod, where the traffic goes after step 5.
- External Traffic Policy `Cluster`, the reason the source address changes too.

### D.25 All Pods on the Node (section 3.2)

The command from D.2, with `-A` instead of `-n`, lists the Pods in all Namespaces.

![Every Pod in the cluster and the Node it runs on.](figures/terminal-all-pods.png)

Figure D.25. Every Pod in the cluster and the Node it runs on.

The output shows:

- 17 Pods, all on the same Node.
- Three of them ours, in `app` and `traefik`, and 14 that belong to AKS in `kube-system`, the same split as in Figure 3.

### D.26 The Node's load (section 3.2)

`kubectl top node` shows how much CPU and memory each Node uses at the moment. The numbers come from metrics-server (section 2.2.4).

![CPU and memory use of the single Node.](figures/terminal-node-top.png)

Figure D.26. CPU and memory use of the single Node.

The output shows:

- CPU(%) `6%`, so the Node's 2 vCPUs are mostly idle.
- MEMORY(%) `24%`.
- One reading taken during the tests. The numbers change from moment to moment.

### D.27 The gateway IP (section 3.3)

The overview page of a Public IP in the Azure portal shows its address, its DNS name, and what it is attached to.

![The gateway IP and its DNS name in the Azure portal.](figures/portal-public-ip.png)

Figure D.27. The gateway IP and its DNS name in the Azure portal.

The page shows:

- IP address `135.236.115.152`.
- DNS name `minij-gw-dev.westeurope.cloudapp.azure.com`.
- The `MC_` resource group, and the Load Balancer `kubernetes` under "Associated to".
- Tags, which show that AKS manages the IP for the cluster `aks-minij-dev`.

### D.28 The NSG's inbound rules (section 3.4)

The Azure portal lists an NSG's inbound rules in the order it checks them.

![The NSG's inbound rules in the Azure portal.](figures/portal-nsg-inbound.png)

Figure D.28. The NSG's inbound rules in the Azure portal.

The four rules match the list in section 3.4, in the same order.

### D.29 The cluster's network settings (section 4.2)

The Networking page of an AKS cluster in the Azure portal shows its network plugin and address ranges.

![The cluster's Networking page, with Azure CNI Overlay and the Pod and Service ranges.](figures/portal-aks-networking.png)

Figure D.29. The cluster's Networking page, with Azure CNI Overlay and the Pod and Service ranges.

The page shows:

- Network configuration Azure CNI Overlay.
- Pod CIDR `10.244.0.0/16`, Service CIDR `10.51.0.0/16`, and DNS service IP `10.51.0.10`.
- Cilium dataplane not enabled, which matches the kube-proxy data plane in section 4.2.

## Appendix E: Task assignment

Two authors worked on this project. The table lists the author responsible for each part.

| Part | What it covers | Responsible |
|---|---|---|
| Azure resources | The Terraform code in `infra/azure/`: resource group, AKS cluster, container registry, Front Door, GitHub identity, and role assignments | Author A |
| Build and teardown | The scripts `infra/scripts/up.sh`, `destroy.sh`, and `set-github-vars.sh` | Author A |
| Cluster platform | `deploy/deploy-local.sh`, the Gateway API object types, and Traefik with its settings in `deploy/traefik/values.yaml` | Author A |
| Helm chart | `deploy/helm/app`: the two Deployments, the two Services, and the HTTPRoute with the header check | Author A |
| Build pipeline | `.github/workflows/build.yaml` and its OIDC login | Author A |
| Application | The web page in `client/` (React, served by nginx) and the API in `server/` (Fastify) | Author B |
| Testing and evidence | The tests in chapter 5 and the command evidence in Appendix D | Author B |
| Report | This document | Author B |

## Appendix F: Self-grading

We would give this project a grade of **80 out of 100**. We set out to do a challenging project with many unknowns, from Azure to Kubernetes.

**Why not lower.** We put a lot of effort into learning these technologies and getting the whole system to work. All four research questions have an answer that we tested on the running system (section 5.6). We can follow a request through every step from the browser to the Pod, and each of the two filters blocks traffic on its own (sections 5.2 and 5.3). The whole stack was also rebuilt from code in about eight minutes (section 5.5).

**Why not higher.** We over-engineered the first design. It had more parts than we could understand, test, and explain, so we had to cut many of them (section 6.2). Our progress report was also not very good. Security still has gaps: traffic between Front Door and the cluster is not encrypted, nothing limits how many requests one client can send, and any Pod can connect to any other Pod (section 5.6).

## Appendix G: AI usage

We used two AI coding assistants that work in the terminal, omp and Claude Code. Both ran Anthropic's Claude models, mainly Claude Opus 5.5 and Claude Opus 5.6, with Claude Haiku 4.5 for a few small tasks. The assistants could read the repository and, when the authors asked them to, run commands such as `kubectl` and `az` under the authors' own logins. This appendix states where we used them and how far. The scale has four levels:

- None. No AI use.
- Low. The AI explained concepts or errors, or suggested small changes.
- Medium. The AI drafted parts that the authors then reviewed and changed.
- High. The AI produced most of the first version, and the authors directed, reviewed, and corrected it.

<!-- Fill in the two rows marked "…" with None, Low, Medium, or High, and adjust the descriptions if they don't match what you did. -->

| Activity | Extent | What the AI did | What the authors did |
|---|---|---|---|
| Design decisions | … | | Chose the architecture and the tradeoffs in section 3.5 |
| Infrastructure and application code | … | | Wrote, deployed, and tested the code in the repository |
| Report structure | Low | Suggested changes to the structure and restructured chapters as the authors directed | Decided on the chapters, their order, and what each one covers |
| Report text | High | Drafted and rewrote the text over several rounds and suggested wording | Set the content, checked every technical claim, and made the final edits |
| Figures and screenshots | Medium | Rendered the diagrams from their sources and captured the Azure portal screenshots | Chose what each figure shows and checked it against the running system |
| Command evidence | Medium | Suggested the commands and drafted the explanations of their output | Ran the commands and took the terminal screenshots |

Every address, name, number, and test result in this report comes from the running stack, either through commands or through the Azure portal. None of them comes from an AI tool's own knowledge.

Both tools keep a log of every conversation. At the time of writing, 8 omp conversations and 14 Claude Code conversations belong to this project. We can share them on request. They contain account IDs and e-mail addresses, so we would remove those first.
