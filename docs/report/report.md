# Deploying a web application to Kubernetes on Azure

System and Network Administration, project report

<!-- DRAFT. Comments like this one are notes for us; remove them before copying to Google Docs. -->

<!-- Live values in chapters 2, 3 and 5 come from the stack running on 29 Dec 2026 (gateway IP 135.236.115.152). They change on every rebuild; if you rebuild before taking screenshots, update them with kubectl get nodes,pods,svc -A -o wide and az network public-ip list on the MC_ group. -->

<!-- The Portal and web screenshots in figures/ were captured on 29 Dec 2026 from the live stack. Diagram sources are figures/*.mmd, rendered with mermaid.ink. Each "Example (terminal output)" comment holds the exact command to run; paste a screenshot of its output there. -->

## Abstract

We deployed minijourney, a small two-container web application, to Azure Kubernetes Service (AKS) and made it reachable from the internet through Azure Front Door. The application is simple on purpose. The project is about the path a request takes from a browser to a container, and about closing every other way into the cluster. A request crosses two reverse proxies, Front Door and Traefik, and one address translation on the Node, done by iptables rules that kube-proxy writes. Two filters make Front Door the only way in: a network security group that admits only Front Door's addresses, and a header check that admits only our own Front Door. Terraform creates the Azure resources, a script installs everything inside the cluster with Helm, and GitHub Actions builds the images without a stored password. Automated tests confirmed the path and both filters. The main weakness is that traffic between Front Door and the cluster is not encrypted.

## 1. Introduction

### 1.1 The problem

minijourney has two parts, which this report calls the web page and the API. The web page is built with React and served by nginx. The API is a small Node.js server, built with Fastify, that answers with JSON. In the cluster they run as `app-client` and `app-server`, and together they make up the application. Neither stores any data. The API's endpoint `/api/hello` returns a greeting and the Git commit of the running code, which we use in the tests.

Deploying a container to Kubernetes does not make it reachable from the internet. A Pod has only a private address inside the cluster, and that address changes whenever the Pod is replaced. Something has to connect a stable public address to whichever Pod is running, and keep everyone else out.

The application would fit on one virtual machine. We used Kubernetes anyway, because this path from a public address to a private Pod involves load balancing, address translation, and firewalls, which all are relevant to this course.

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

The kubelet asks the Control Plane which Pods its Node should run and starts them. In our cluster, every Worker Node is an Azure virtual machine.

`kubectl get nodes` lists the Nodes, and `-o wide` adds columns such as the internal IP and the OS image.

<!-- Example (terminal output). Run: kubectl get nodes -o wide -->

Figure 1. The cluster's single Node.

A Pod is how Kubernetes runs an application. It wraps one or more containers. Each of our Pods holds exactly one, so for this project a Pod is roughly the same as a container. Each Pod gets its own IP address.

`kubectl get pods` lists Pods in the same way. `-n app` limits the list to the Namespace `app`.

<!-- Example (terminal output). Run: kubectl get pods -n app -o wide -->

Figure 2. The API and web page Pods.

![The Control Plane and the Worker Node in this project.](figures/figure-control-plane.png)

Figure 3. The Control Plane and the Worker Node in this project.

When we deploy a new version of the API, four things happen:

1. Helm sends the new description to the Kubernetes API server, which stores it in the etcd database.
2. The controller manager sees that the running Pods don't match the description and creates an entry for a new Pod.
3. The scheduler chooses a Node with enough free capacity.
4. The kubelet on that Node pulls the image and starts the container.

<!-- Example (terminal output): kubectl get events -n app --sort-by=.lastTimestamp right after a deploy, showing Scheduled, Pulling, Pulled, Created and Started, which match steps 3 and 4. -->

Requests from users never pass through the Control Plane. They go straight to the Worker Nodes.

The descriptions we send to Kubernetes are called objects. This project uses a few kinds:

- A Deployment keeps a set number of Pods running and replaces them one by one during an update.
- A Service gives a changing group of Pods one stable name and address. It finds its Pods by label and sends traffic only to Pods that pass their readiness check [2].
- A Namespace is a named area of the cluster. Permissions can be limited to one Namespace.

`kubectl get namespaces` lists the Namespaces. `kubectl get` also accepts several object kinds at once, separated by commas, and `deploy` and `svc` are short names for Deployments and Services.

<!-- Example (terminal output). Run: kubectl get namespaces ; then kubectl get deploy,svc,pods -n app -->

Figure 4. The Namespaces, and the objects in the Namespace app.

### 2.2 What AKS adds to Kubernetes

Section 2.1 describes Kubernetes in general. This section shows what AKS adds on top.

#### 2.2.1 Who runs what

With AKS, Azure runs the Control Plane, and we choose and pay for the Worker Nodes.

We work with AKS through two different APIs:

- Azure's API. Terraform and the `az` tool use it to manage the cluster as an Azure resource: its Node Pool, machine size, version, and who may log in.
- The Kubernetes API, served by the Control Plane. `kubectl` and Helm use it to manage what runs inside the cluster: Deployments, Services, and HTTPRoutes.

`az aks show` asks Azure's API about the cluster. `-g` names the resource group and `-n` the cluster. `--query fqdn` picks one field, the API server's hostname, and `-o tsv` prints it as plain text. `kubectl cluster-info` asks the Kubernetes API where the Control Plane runs. Both answers contain the same hostname.

<!-- Example (terminal output). Run: az aks show -g rg-minij-dev -n aks-minij-dev --query fqdn -o tsv ; then kubectl cluster-info -->

Figure 5. The API server's hostname from Azure's API and from the Kubernetes API.

#### 2.2.2 Node Pools

AKS groups the Worker Nodes into Node Pools of identical machines. Kubernetes itself has no Node Pools. It sees each machine as a Node, with a label that names its pool. Every pool has one of two modes in AKS [3]:

- System. AKS may place its own services here, such as the cluster DNS. A cluster needs at least one System Pool. A setting on the pool can keep application Pods off it.
- User. For applications only. A cluster can have none.

A System Pool is still made of Worker Nodes. It has nothing to do with the Control Plane.

`az aks nodepool list` lists the cluster's Node Pools, and `-o table` prints the answer as a table instead of JSON. On the Kubernetes side, `-L` adds one column for each label it names.

<!-- Example (terminal output). Run: az aks nodepool list -g rg-minij-dev --cluster-name aks-minij-dev -o table ; then kubectl get nodes -L agentpool,kubernetes.azure.com/mode -->

Figure 6. The Node Pool system from Azure's side and from the Kubernetes side.

#### 2.2.3 Two resource groups

The project's Azure resources, which section 2.5 describes one by one, sit in two resource groups:

- `rg-minij-dev` holds what Terraform declares: the cluster object `aks-minij-dev`, the registry `acrminijdev`, Front Door `afd-minij-dev`, and the GitHub identity `id-minij-github-dev`.
- `MC_rg-minij-dev_aks-minij-dev_westeurope` holds what AKS creates by itself: the Node virtual machines, the VNet, the Load Balancer `kubernetes`, the NSG, two Public IPs, and the kubelet identity `aks-minij-dev-agentpool`. AKS owns this group. We change it only through Kubernetes objects or AKS settings, never by hand.

`az resource list` lists every resource in a resource group.

<!-- Example (terminal output). Run: az resource list -g MC_rg-minij-dev_aks-minij-dev_westeurope -o table -->

Figure 7. The resources that AKS created in the MC_ group.

#### 2.2.4 AKS's own Pods

AKS also runs its own Pods in the Namespace `kube-system`. Some connect Kubernetes to Azure, and the rest are standard Kubernetes components and add-ons:

- `cloud-node-manager` links each Node to its Azure virtual machine.
- `azure-cns` hands out Pod addresses.
- `azure-ip-masq-agent` decides which outgoing traffic gets the Node's address as its source.
- `kube-proxy` translates Service addresses to Pod addresses (section 2.3.4).
- `csi-azuredisk-node` and `csi-azurefile-node` attach Azure disks and file shares. We don't use them.
- `konnectivity-agent` keeps a tunnel open to the Control Plane, which `kubectl logs` and `kubectl exec` use.
- `coredns` is the cluster DNS, and `metrics-server` provides the numbers behind `kubectl top`.

The Azure cloud provider is not in this list. It runs with the Control Plane, outside our subscription, and creates Azure resources for Services that need them (section 2.5.3).

The command from Figure 2 lists AKS's own Pods when it points at the Namespace `kube-system`.

<!-- Example (terminal output). Run: kubectl get pods -n kube-system -o wide -->

Figure 8. AKS's own Pods, all on the one Node.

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

- It watches the Kubernetes API server for Services and turns them into iptables rules, the Linux kernel's packet filter.
- When a packet arrives for a Service address, such as the cluster's Public IP, the kernel applies those rules and rewrites the destination to a ready Pod [5]. This is DNAT.
- The packet never passes through the kube-proxy Pod itself. That Pod only writes the rules.

`-A` lists objects in all Namespaces. An EndpointSlice lists the Pod addresses behind one Service.

<!-- Example (terminal output). Run: kubectl get svc -A ; then kubectl get endpointslices -n app -->

Figure 9. All Services, and the Pod addresses behind the two Services in app.

#### 2.3.5 HTTP routing inside the cluster

A Service forwards only by address and port. Routing by HTTP path or header needs a reverse proxy, and rules for it to follow.

The rules are Kubernetes objects from the Gateway API:

- A Gateway says where HTTP traffic enters the cluster, here on port 80.
- An HTTPRoute holds the routing rules, such as "requests for `/api` with this header go to the API's Service, `app-server`" [6]. Ours is part of the application's Helm chart (section 4.4).

The reverse proxy is Traefik [7]. It belongs to neither Kubernetes nor Azure, and runs as a single Pod:

- It watches the Kubernetes API server for Gateways and HTTPRoutes and builds its routing rules from them.
- Requests reach it through its own Service of type `LoadBalancer`. That Service is what gives the cluster its Public IP (section 2.5.3).
- For each request, it finds the matching rule and connects directly to a ready Pod behind that rule's Service.

The same command lists the Pods in the Namespace `traefik`.

<!-- Example (terminal output). Run: kubectl get pods -n traefik -o wide -->

Figure 10. The single Traefik Pod.

`kubectl describe` prints one object in detail. `grep -A 28 Rules:` keeps the line `Rules:` and the 28 lines after it, which hold both routing rules.

<!-- Example (terminal output). Mask the Front Door ID to match section 4.4. Run: kubectl get gateway -n traefik ; then kubectl get httproute -n app ; then kubectl describe httproute app -n app | grep -A 28 Rules: -->

Figure 11. The Gateway, the HTTPRoute, and its two rules with their path and header matches.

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

<!-- Example (terminal output, optional): the summary line at the end of a terraform plan ("Plan: N to add, 0 to change, 0 to destroy"). -->

Helm installs software into the cluster. It packages a set of Kubernetes objects as a chart, which has two parts:

- Templates, the object descriptions with blanks to fill in. For our own chart, they are in `deploy/helm/app/templates/`.
- Values, the settings that fill the blanks, such as the image version. For our own chart, they are in `deploy/helm/app/values.yaml`.

We use Helm for two charts:

- Traefik, from Traefik's public chart, with our settings in `deploy/traefik/values.yaml`.
- Our own chart, `deploy/helm/app`, which installs the web page and the API.

`helm upgrade --install` installs the chart, or upgrades it if it is already installed. Every install or upgrade is saved as a numbered revision, and `helm rollback` returns to an earlier revision if a new one is bad [9].

`helm list -A` lists the Helm releases in all Namespaces.

<!-- Example (terminal output). Run: helm list -A -->

Figure 12. Our two Helm releases, and a third that AKS manages.

### 2.5 Azure services

This section describes the Azure resources in the project. Each subsection starts with what creates the resource.

#### 2.5.1 Resource groups

Created by Terraform (`rg-minij-dev`) and by AKS (the `MC_` group, together with the cluster).

A resource group is a folder for Azure resources. Permissions and costs can be read per group, and deleting a group deletes everything in it. Section 2.2.3 describes what each of our two groups holds. Deleting the cluster also deletes its `MC_` group.

![The project's two resource groups in the Azure portal, filtered by name.](figures/portal-resource-groups.png)

Figure 13. The project's two resource groups in the Azure portal, filtered by name.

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

The route accepts every path, redirects HTTP to HTTPS, and forwards to the origin over plain HTTP. The origin is the hostname of the cluster's Public IP, described next.

![Front Door manager, with the endpoint and the route default, which forwards to the origin group og-gateway.](figures/portal-front-door-manager.png)

Figure 14. Front Door manager, with the endpoint and the route default, which forwards to the origin group og-gateway.

#### 2.5.3 Public IP and Load Balancer

Created by AKS, in the `MC_` group.

A Public IP address is an Azure resource of its own:

- It can carry a DNS label, which gives it a name of the form `<label>.<region>.cloudapp.azure.com`.
- A DNS label must be unique within its region.

Azure Load Balancer works at layer 4 (section 2.3.2). It has three parts:

- A frontend IP, the Public IP address that connections arrive on.
- A backend pool, the machines that it forwards connections to. Here, the pool is our Nodes.
- A health probe, which checks the machines and takes any that stop answering out of the pool.

One Load Balancer setting matters for this project. With floating IP enabled, the Load Balancer forwards each packet without changing its destination address. The Node therefore still sees the Public IP as the destination. The iptables rules in step 5 of section 3.1 match on that address.

AKS creates the gateway IP, the Public IP that receives Front Door's traffic, for Traefik's Service, the only Service of type `LoadBalancer` in the cluster:

1. Helm creates the Service. Kubernetes gives it a cluster address, and its public address shows as `<pending>`.
2. The Azure cloud provider notices the Service. It creates a Public IP, adds a frontend, a rule, and a health probe to the Load Balancer, and writes an NSG rule (section 3.4).
3. The cloud provider writes the Public IP into the Service. kube-proxy adds the IP to its rules, and Traefik copies it to the Gateway.

Annotations on the Service control details such as the DNS label [11]. Section 4.3 shows the annotations we use.

<!-- Example (terminal output, optional): kubectl get svc -n traefik -w while deploy-local.sh runs, showing EXTERNAL-IP change from <pending> to the gateway IP. -->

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
- Password login is turned off, so every pull and push needs an Azure identity with the right role (section 2.5.6).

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

`AcrPush` lets the pipeline push images. `Reader` lets `az acr login` look the registry up by name.

`az role assignment list` lists role assignments. `--assignee` takes the principal ID of the GitHub identity, and `--all` searches every scope instead of only the subscription.

<!-- Example (terminal output). Run: az role assignment list --assignee 76d179f9-70b4-4042-9d1f-691757700dca --all -o table -->

Figure 15. The GitHub identity's two role assignments.

The administrator's access is also in `infra/azure/azure_aks.tf`. This assignment lets the person who runs Terraform manage the cluster and deploy into it:

```hcl
resource "azurerm_role_assignment" "user_aks_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}
```

`principal_id` is whoever is logged in to Azure when Terraform runs. The assignment is needed because the cluster has no local admin account, and being an owner of the Azure subscription gives no rights inside Kubernetes.

`kubectl auth whoami` shows which user kubectl acts as. `kubectl auth can-i` asks the API server whether that user may perform one action, here creating Deployments in `app`.

<!-- Example (terminal output). Run: kubectl auth whoami ; then kubectl auth can-i create deployments -n app -->

Figure 16. kubectl acts as the administrator's Entra ID account.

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

The identity accepts only tokens issued by GitHub whose subject names our repository and the environment `dev`.

![The federated credential and the exact subject that Azure trusts.](figures/portal-federated-credential.png)

Figure 17. The federated credential and the exact subject that Azure trusts.

## 3. Architecture

### 3.1 Following one request

Figure 18 shows the path of one request, `GET /api/hello`, in six numbered steps, and the list below follows the same numbers.

![One request from the browser to the API, in six numbered steps: Front Door, the Public IP and Load Balancer, the NSG, then the iptables rules, the Traefik Pod and the application's Pods inside the Worker Node. The Control Plane sits outside the path and sends rules to the kube-proxy Pod and the Traefik Pod](figures/figure-2-request-path.png)

Figure 18. One request from the browser to a Pod. The large frame is the Worker Node, an Azure virtual machine that AKS keeps in the `MC_` group. The tag under each box says what creates it: Terraform, AKS, or Helm. The figure shows ports and address ranges instead of single addresses, because the addresses change on every rebuild. The list below uses the addresses of the stack tested in chapter 5.

<!-- Source of the request-path figure: figures/figure-2-request-path.json, an archify architecture spec. Re-render and re-export the PNG with archify if the design changes. -->

1. Browser to Front Door. The browser looks up the Front Door hostname, `minij-dev-bhgsaqageed6a2gt.z02.azurefd.net`, and connects over HTTPS on port 443 to a nearby Microsoft location (section 2.5.2).
2. Front Door to the Public IP. Front Door ends the HTTPS connection and adds the header `X-Azure-FDID` with our profile's ID. It then opens a new HTTP connection to `minij-gw-dev.westeurope.cloudapp.azure.com` on port 80, which resolves to `135.236.115.152`. This is the first proxy.
3. Load Balancer to the Node. With floating IP (section 2.5.3), the packet reaches a Node still addressed to `135.236.115.152:80`. There is only one Node, so it is always the one that runs Traefik.
4. NSG. The NSG on the Node subnet drops the packet unless it comes from Front Door's addresses. This is the first filter (section 3.4).
5. Node to the Traefik Pod. The Node's iptables rules, written by the kube-proxy Pod, rewrite the destination to the Traefik Pod, `10.244.0.240:8000`, and the source to the Node, `10.224.0.4`. The connection stays the same. This is the address translation. The source changes because Traefik's Service keeps the default `externalTrafficPolicy: Cluster`, which lets any Node forward the packet, even to a Pod on another Node. Traefik's reply therefore goes back to the forwarding Node, which undoes both changes [15].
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

The cluster has one Node, and every Pod runs on it. During the tests in chapter 5 it ran 17 Pods, and only three of them were ours.

![The Pods on the Node.](figures/figure-pods-on-node.png)

Figure 19. The Pods on the Node.

The AKS Pods are of two kinds, and section 2.2.4 says what each one does:

- Agents. Every Node runs one copy of each of six AKS agents. A second Node would add six more Pods.
- Services. AKS also runs cluster-wide services, such as the cluster DNS (`coredns`). Each is one Deployment for the whole cluster, with one or two replicas on any Node.

Our cluster has one Node Pool, named `system`. It is in System mode and accepts any Pod, so AKS's Pods and ours share it. During the same tests the Node used 6% of its CPU and 24% of its memory, so a separate Node for AKS's components would mostly sit idle. The autoscaler adds a second Node, the pool's maximum, when the Pods' resource requests no longer fit on one.

The command from Figure 2, with `-A` instead of `-n`, lists the Pods in all Namespaces.

<!-- Example (terminal output). Run: kubectl get pods -A -o wide -->

Figure 20. Every Pod in the cluster and the Node it runs on.

### 3.3 Address plan

| Range | Used for | Example |
|---|---|---|
| `10.224.0.0/16` | The Node subnet `aks-subnet`, in the VNet `aks-vnet-13829910` (`10.224.0.0/12`) that AKS creates | `10.224.0.4`, the Node |
| `10.244.0.0/16` | Pods (overlay, outside the VNet) | `10.244.0.240`, the Traefik Pod |
| `10.51.0.0/16` | Kubernetes Services (virtual addresses) | `10.51.0.10`, the cluster DNS |

Table 2. Address ranges.

The ranges must not overlap, or routing would be ambiguous. We let AKS create the Node network, because nothing else in the project needs to share it. With the overlay, Pods take no addresses from it, so the subnet only has to fit the Nodes. Azure keeps the first four addresses of every subnet for itself, which is why the Node's address is `10.224.0.4`.

The Load Balancer `kubernetes` (section 2.2.3) has two Public IPs:

- `135.236.115.152`, the gateway IP, has the name `minij-gw-dev.westeurope.cloudapp.azure.com`. It receives Front Door's traffic and passes it on to Traefik.
- `20.13.98.178` has no name. AKS creates it with the cluster and uses it for traffic that the Nodes send out to the internet.

![The gateway IP and its DNS name in the Azure portal.](figures/portal-public-ip.png)

Figure 21. The gateway IP and its DNS name in the Azure portal.

### 3.4 Restricting access

The gateway IP can be reached from anywhere, so two filters protect it.

| Filter | Where | Lets through |
|---|---|---|
| NSG rule | The Node subnet, step 4 | Only traffic from Front Door's addresses |
| Header check | Traefik (the HTTPRoute), step 6 | Only requests with our Front Door's ID in `X-Azure-FDID` |

Table 3. The two filters.

The NSG is called `aks-agentpool-13829910-nsg` and sits on `aks-subnet`. Its incoming rules, in the order they are checked, are:

1. Priority 500, written by AKS for Traefik's Service. It allows TCP traffic from `AzureFrontDoor.Backend` to `135.236.115.152` on port 80.
2. Priority 65000, a default rule. It allows traffic from inside the VNet.
3. Priority 65001, a default rule. It allows the Load Balancer's health probe.
4. Priority 65500, a default rule. It denies all other incoming traffic.

A request from the internet that doesn't come from Front Door matches none of the first three rules, so the last rule drops it.

![The NSG's inbound rules in the Azure portal.](figures/portal-nsg-inbound.png)

Figure 22. The NSG's inbound rules in the Azure portal.

The NSG alone is not enough, because Front Door's addresses are shared by every Front Door customer, and an attacker could point their own Front Door at our IP. The header check closes that gap, since only our Front Door sends our ID. Microsoft recommends this combination for origins that can't use Private Link [12]. The header check in turn depends on the NSG. The ID is not a secret, so without the NSG anyone who knew it could send the header themselves.

### 3.5 Why it looks like this

**AKS instead of one virtual machine.** A virtual machine behind Front Door would cost about €115 a month instead of about €135, and it would be simpler to run. We chose AKS for the reason given in section 1.1. For this application alone, AKS costs more than it needs to.

**A Public IP instead of a private connection.** The cleanest design would give the cluster no public address, and Front Door would reach it through Private Link, which section 1.3 rules out. With a Public IP, the two filters in section 3.4 are necessary.

**HTTPS only up to Front Door.** Front Door provides the certificate, so the cluster needs none. The cost is that the hop from Front Door to the cluster is plain HTTP. We accepted that for a test environment.

**A fixed hostname instead of a fixed IP.** AKS creates the Public IP and deletes it when the cluster is rebuilt, so the address changes. Front Door therefore points at the IP's hostname, `minij-gw-dev.westeurope.cloudapp.azure.com`, which stays the same. A fixed IP created in Terraform would need two more annotations on Traefik's Service, `azure-pip-name` and `azure-load-balancer-resource-group`, and the Network Contributor role on `rg-minij-dev` for the cluster's identity. One risk remains. A DNS label is unique within its region (section 2.5.3), so if someone else takes `minij-gw-dev` while our stack is deleted, we have to choose a new one.

**One Node Pool instead of two.** AKS recommends a separate System Pool for its own components [3]. For a cluster this small, a second pool doubled the Node cost, and section 3.2 shows that the extra Node would mostly sit idle. Our single pool is below Microsoft's minimums for production, which are at least two Nodes and machines with at least 4 vCPUs [3]. That is acceptable for a test environment, but not for a real one.

**Deploys from a laptop instead of from the pipeline.** Deploying from GitHub Actions would give its identity rights in two systems: an Azure role for the Namespace `app`, and a separate Kubernetes role for HTTPRoutes, which the Azure role doesn't cover. Deploying from a laptop uses the administrator's own login, so the pipeline needs no access to the cluster at all. The cost is that a deploy is a manual step.

## 4. Setup

### 4.1 Build order

One script, `infra/scripts/up.sh`, builds the whole system from a laptop. It runs three steps in order, because each one needs the one before it.

| Step | Tool | Creates |
|---|---|---|
| 1. Azure resources | `terraform apply` | Front Door, cluster, registry, GitHub identity |
| 2. Inside the cluster | `deploy/deploy-local.sh` (kubectl, Helm) | Gateway API object types, Traefik, the application |
| 3. GitHub variables | `infra/scripts/set-github-vars.sh` | The five values the build pipeline reads |

Table 4. Build steps.

Each step converges. It compares what exists with the code and changes only the difference. Running `up.sh` again on a live stack is therefore safe, and after a failure the whole script can run again. Terraform's state is a file on the laptop that runs the script. One person builds the stack from one laptop, so a shared copy in Azure would add a storage account without solving a problem.

Tearing down is one command, `infra/scripts/destroy.sh`, which runs `terraform destroy`. Deleting the cluster deletes its `MC_` group (section 2.5.1), and with it the gateway IP and the Load Balancer, so nothing inside the cluster has to be removed first.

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

We set no `network_data_plane`, so AKS uses its default data plane, kube-proxy with iptables, rather than Cilium.

![The cluster's Networking page, with Azure CNI Overlay and the Pod and Service ranges.](figures/portal-aks-networking.png)

Figure 23. The cluster's Networking page, with Azure CNI Overlay and the Pod and Service ranges.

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

The first gives the IP the hostname that Front Door points at. The script reads the label from Terraform's outputs, so Front Door's origin and the IP's name can't disagree. The second creates the NSG filter from section 3.4.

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

Changes reach Azure along two paths, shown in Figure 24.

![Who changes what. No arrow leads from GitHub to the cluster.](figures/figure-who-changes-what.png)

Figure 24. Who changes what. No arrow leads from GitHub to the cluster.

The workflow `.github/workflows/build.yaml` runs when code under `server/` or `client/` changes on the `main` branch. It logs in to Azure with OIDC (section 2.6), builds the two images, and pushes them to the registry, tagged with the Git commit.

The OIDC login needed one detail. GitHub sends this repository's tokens with numeric IDs in the subject, `repo:quang-pham-codeleap@173035195/minijourney@1454223792:environment:dev`, so the federated credential has to name those IDs too.

A deploy runs from a laptop with `deploy-local.sh`. The script builds its own images inside the registry with `az acr build`, so the laptop needs no Docker. It tags them with the commit and installs them with `helm upgrade --install --atomic`. If the new Pods aren't ready within five minutes, Helm rolls back to the previous revision. The deploy doesn't use the pipeline's images, so the pipeline mainly proves that every commit on `main` builds.

## 5. Results

<!-- All results come from the stack running on 29 Dec 2026. -->

### 5.1 How we tested

On 29 December 2026 we rebuilt the stack from code and tested the running system with `curl`, `kubectl`, and `az`. Each test ran once, and we did no load testing.

### 5.2 Request path (Q1)

| Test | Expected | Result |
|---|---|---|
| Open the web page over HTTPS | 200 | Pass |
| Open it over HTTP | Redirect to HTTPS | Pass |
| Open a deep link in the web page | 200 | Pass |
| Call `/api/hello` | JSON with the version | Pass |

Table 5. Request path tests.

![The web page at https://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net/.](figures/web-page.png)

Figure 25. The web page at https://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net/.

`curl -I` asks only for the response headers, and `-s` hides curl's progress meter.

<!-- Example (terminal output). Run: curl -sI http://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net ; then curl -s https://minij-dev-bhgsaqageed6a2gt.z02.azurefd.net/api/hello -->

Figure 26. The HTTP redirect and the API's answer through Front Door.

The API returned version `a34a5d7c7ee7`, the commit that had been deployed.

We also read the Node's iptables rules, which kube-proxy writes, to confirm step 5 in section 3.1. kube-proxy reported that it ran in iptables mode. These three rules, shortened, show the whole translation for Traefik's Service:

```
-A KUBE-SERVICES -d 135.236.115.152/32 -p tcp --dport 80 -j KUBE-EXT-UIRTXPNS5NKAPNTY
-A KUBE-EXT-UIRTXPNS5NKAPNTY -j KUBE-MARK-MASQ
-A KUBE-SEP-FZPJEYIIC6PFXWZX -p tcp -j DNAT --to-destination 10.244.0.240:8000
```

- The first sends traffic for the Public IP on port 80 to Traefik's chain.
- The second marks it for masquerade, which rewrites the source to the Node's address.
- The third rewrites the destination to the Traefik Pod.

The first two commands find the kube-proxy Pod and the log line that names its mode. `kubectl debug node/...` starts a temporary Pod on the Node. `--profile=sysadmin` lets it read the Node's firewall rules, `--image` picks a small Linux image, and `chroot /host` runs the command in the Node's own file system. `iptables-save -t nat` prints the address translation rules, and `grep traefik/traefik` keeps the ones for Traefik's Service. The last command removes the temporary Pod.

<!-- Example (terminal output). Run: kubectl get pods -n kube-system | grep kube-proxy ; then kubectl logs -n kube-system kube-proxy-<id> | grep Proxier ; then kubectl debug node/aks-system-25167260-vmss000000 --profile=sysadmin --image=mcr.microsoft.com/azurelinux/busybox:1.36 -- chroot /host iptables-save -t nat ; then kubectl logs node-debugger-<id> | grep traefik/traefik ; then kubectl delete pod node-debugger-<id> -->

Figure 27. kube-proxy's mode, and the address translation rules for Traefik's Service.

The Services' EndpointSlices listed only the Pod addresses, `10.244.0.123` for the API and `10.244.0.190` for the web page. These are the addresses Traefik connects to.

### 5.3 Access restriction (Q2)

| Test | Expected | Result | Shows |
|---|---|---|---|
| Call the gateway hostname directly from the internet | No connection | Pass | The NSG works |
| Call Traefik from inside the cluster, without the header | 404 | Pass | The header check works |

Table 6. Access restriction tests.

`-m 5` makes curl stop waiting after 5 seconds. `kubectl run` starts a one-off Pod from the curl image, and `--restart=Never` lets it finish instead of restarting. `traefik.traefik` is the cluster DNS name of the Service `traefik` in the Namespace `traefik`, and `-i` makes curl print the status line. `kubectl logs` shows the Pod's output, and `kubectl delete` removes it.

<!-- Example (terminal output). Run: curl -m 5 http://minij-gw-dev.westeurope.cloudapp.azure.com ; then kubectl run test --image=curlimages/curl --restart=Never -- curl -si http://traefik.traefik/api/hello ; then kubectl logs test ; then kubectl delete pod test -->

Figure 28. A direct request to the gateway hostname times out, and a request from inside the cluster without the header gets a 404.

The second test starts inside the cluster because the NSG would block it from outside. This tests the header check on its own.

### 5.4 Build and deploy (Q3)

Pushing the commit `a34a5d7` to `main` started the build pipeline. The job ran for 52 seconds. It logged in to Azure with OIDC, then built and pushed both images, tagged with the full commit `a34a5d7c7ee79b0e0fd8312f82264743b70661f0`. The registry also held the images that the deploy script had built, tagged with the short commit `a34a5d7c7ee7`. The two sets of tags confirm that the deploy builds its own images (section 4.5).

`az acr repository show-tags` lists the tags of one image. `--repository` names the image.

<!-- Example (terminal output). Run: az acr repository show-tags -n acrminijdev --repository minijourney/server -o table -->

Figure 29. Image tags in the registry, with the full commit from the pipeline and the short commit from the deploy script.

`gh run view` prints one GitHub Actions run, given its ID.

<!-- Example (terminal output). Run: gh run view 52488666338 -->

Figure 30. The build pipeline run for commit a34a5d7.

`helm history` lists the revisions of one release, which `helm rollback` can return to.

<!-- Example (terminal output). Run: helm history app -n app -->

Figure 31. Helm's revision history for the application.

| Test | Expected | Result |
|---|---|---|
| Does the GitHub identity hold exactly the roles `AcrPush` and `Reader`? | Yes | Pass |

Table 7. Pipeline permission test.

### 5.5 Rebuild (Q4)

The whole stack was deleted and rebuilt from code. Terraform created the resource group at 11:20 local time, and Helm finished installing Traefik and the application at 11:28, about eight minutes later. A second deploy at 11:48 upgraded both Helm releases. All the tests in sections 5.2 to 5.4 ran on this rebuilt stack and passed.

### 5.6 Answers and limitations

The four questions have these answers:

- Q1. A request passes two reverse proxies, Front Door and Traefik, and one address translation on the Node. The iptables rules in section 5.2 show the translation.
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

<!-- Accessed dates: add the date you copy this into the final document. -->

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

<!-- Check these against the Azure pricing calculator. -->

| Item | Per month, about | When the cluster is stopped |
|---|---|---|
| Node (Standard_D2as_v6) | €65 | €0 |
| Front Door | €35 | €35 |
| Load Balancer and Public IPs | €20 | €20 |
| Disks | €10 | €10 |
| Container registry | €5 | €5 |
| Total | €135 | €70 |
