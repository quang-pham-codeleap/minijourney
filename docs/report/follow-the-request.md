# Following one request through minijourney

This report follows one request, `GET https://<frontdoor host>/api/hello`, from the browser to the server pod and back. Each hop answers one question. For each hop the report gives its job, what it changes, where to show it in the Azure Portal, the terminal commands, and where it is defined in the code.

Individual IPs change every time the stack is recreated. The values below were read from the running stack on 2026-11-26.

## Presenting this report

1. [The path at a glance](#the-path-at-a-glance): one slide's worth.
2. [Before hop 1](#before-hop-1-dns), then hops 1 to 5. For each, show the portal first (the configuration), then the terminal (the behaviour). Run [the terminal setup](#terminal-setup) once beforehand.
3. [Proving the filters work](#proving-the-filters-work).
4. [Evidence: building the stack on 2026-11-26](#evidence-building-the-stack-on-2026-11-26).
5. [Not on this path yet](#not-on-this-path-yet).

Keep [If someone asks](#if-someone-asks) for questions.

## The path at a glance

```
Browser
  │  DNS → Front Door's anycast IP, HTTPS :443
  ▼
Hop 1  Front Door             public entrance: HTTPS, WAF, routing; opens a new connection
  │  HTTP :80 to the gateway public IP
  ▼
Hop 2  Public IP + LB         picks a healthy node; the packet is not changed
  ▼
Hop 3  Node: NSG, Cilium      NSG lets only Front Door in; Cilium rewrites the address to Traefik
  ▼
Hop 4  Traefik                checks the request came through our Front Door, routes by path
  ▼
Hop 5  App pod                answers on :8080
```

| Part | Question it answers | What it changes |
|---|---|---|
| DNS | Where do I send this? | Nothing. Gives the browser Front Door's anycast IP |
| Front Door | Is this a valid HTTPS request, and where does it go? | Everything: ends the browser's connection, opens a new one to the gateway IP on port 80 |
| Public IP + load balancer | Which machine gets it? | Nothing: picks a node, addresses unchanged |
| NSG | Is the sender allowed in? | Nothing: drops anything not from Front Door |
| Cilium | Which pod is behind this address? | Destination → Traefik pod, port 8000 (DNAT) |
| Traefik | Which app, and did it come through our Front Door? | Ends the connection, opens a new one to the app pod on port 8080 |
| App pod | (none) | Sends the response |

There are two kinds of translation on this path:

- **Proxies** (Front Door, Traefik) end the connection and open a new one. Addresses, ports, protocol and headers can all change.
- **NAT** (Cilium) rewrites the addresses in the packets of the same connection.

The load balancer does neither.

| Leg | Source | Destination |
|---|---|---|
| Browser → Front Door | Browser IP | Front Door anycast IP, port 443 |
| Front Door → load balancer → node | Front Door IP (`69.15.x.x`, `147.243.x.x`) | `40.113.98.203:80` |
| After Cilium | Unchanged* | `10.244.1.110:8000` (Traefik) |
| Traefik → app | `10.244.1.110` | `10.244.1.174:8080` (app-server) |

\* Except when the load balancer picks the node that doesn't run Traefik. Cilium then also rewrites the source to that node's IP. See [If someone asks](#if-someone-asks).

## Values in this deployment (2026-11-26)

| What | Value |
|---|---|
| Front Door endpoint | `minij-dev-bhgsaqageed6a2gt.z02.azurefd.net` → CNAME `mr-z02.tm-azurefd.net` → `150.171.110.x` (anycast: lookups returned `.101`, `.105` and `.106`) |
| Front Door ID (`X-Azure-FDID`) | Not written here: it is the check that keeps other Front Door customers out. Show it from `afd-minij-dev` → *Overview* |
| Gateway public IP | `40.113.98.203`, DNS name `minij-gw-dev.westeurope.cloudapp.azure.com` |
| Nodes | `aks-system-…` `10.50.0.4`, `aks-workload-…` `10.50.0.5` |
| Traefik pod | `10.244.1.110:8000`, on the workload node |
| `app-server` pod | `10.244.1.174:8080` |

## Terminal setup

Run once before the demo. `kubectl` signs in through `az`, so it needs the same profile. The values are this deployment's (see the table above).

```bash
export AZURE_CONFIG_DIR=~/.azure-codeleap   # az profile for the Playground subscription
kubectl config use-context aks-minij-dev

rg=rg-minij-dev                                  # resource group (Terraform)
mc=MC_rg-minij-dev_aks-minij-dev_westeurope      # managed cluster resource group (AKS)
fd=minij-dev-bhgsaqageed6a2gt.z02.azurefd.net    # Front Door hostname
gw=minij-gw-dev.westeurope.cloudapp.azure.com    # gateway public IP's DNS name
nsg=aks-agentpool-13829910-nsg                   # network security group on the nodes
```

## Before hop 1: DNS

**Job.** Where do I send this? The browser resolves the Front Door hostname. Microsoft owns the `azurefd.net` zone; the name resolves through a CNAME to an **anycast** IP, announced from many Microsoft locations, so the browser reaches the nearest one.

**Show in the Azure Portal.** `afd-minij-dev` → *Front Door manager* → endpoint `minij-dev`: the hostname. There are no DNS records to show: the zone is Microsoft's.

**From a terminal.**

```bash
dig $fd +short
# mr-z02.tm-azurefd.net.    <- the CNAME
# 150.171.110.105           <- the anycast IP
```

**In code.** [`infra/azure/azure_front_door.tf:8-12`](../../infra/azure/azure_front_door.tf#L8-L12): Azure builds the hostname from the endpoint name.

**Course link.** Lab 7: zones, authoritative servers, A and CNAME records.

## Hop 1: Front Door

**Job.** Is this a valid HTTPS request, and where does it go? Front Door (`afd-minij-dev`, Standard) is the only public entrance.

- **HTTPS:** holds the certificate and ends TLS. `http://` gets a 307 redirect to `https://`.
- **WAF:** one rule, which blocks a client IP after 300 requests in a minute. Managed rule sets need the Premium tier.
- **Routing:** every path (`/*`) goes to the origin, the gateway public IP's DNS name.
- **Stamp:** adds `X-Azure-FDID` (this profile's ID; hop 4 checks it) and `X-Forwarded-For` (the browser's IP).
- **Proxy:** opens a new plain-HTTP connection to the origin on port 80.

**What changes.** Everything. The source is now Front Door's IP, the destination is `40.113.98.203:80`, and HTTPS has become HTTP.

**Show in the Azure Portal** (resource group `rg-minij-dev`).

1. `afd-minij-dev` → *Overview*: the *Front Door ID*, the stamp hop 4 checks.
2. *Front Door manager* → endpoint `minij-dev` → route `default`: pattern `/*`, *Redirect all traffic to use HTTPS* on, forwarding protocol *HTTP only*, origin group `og-gateway`.
3. *Origin groups* → `og-gateway`: one origin, `minij-gw-dev.westeurope.cloudapp.azure.com`, port 80.
4. WAF policy `wafminijdev` → *Custom rules*: `RateLimitPerIp`, 300 per minute, *Block*.

**From a terminal.**

```bash
curl -I http://$fd
# HTTP/1.1 307 Temporary Redirect, Location: https://…   <- HTTP is redirected

curl https://$fd/api/hello
# {"message":"Hello from minijourney","version":"e7e8272a9420"}

az afd route list -g $rg --profile-name afd-minij-dev --endpoint-name minij-dev -o table
# ForwardingProtocol HttpOnly, HttpsRedirect Enabled
```

**In code.** [`infra/azure/azure_front_door.tf:24-50`](../../infra/azure/azure_front_door.tf#L24-L50):

```hcl
resource "azurerm_cdn_frontdoor_origin" "gateway" {
  host_name = azurerm_public_ip.gateway.fqdn
  http_port = 80
  ...
}

resource "azurerm_cdn_frontdoor_route" "default" {
  patterns_to_match      = ["/*"]
  https_redirect_enabled = true
  forwarding_protocol    = "HttpOnly" # TLS ends at Front Door
}
```

The WAF rule is in [`infra/azure/azure_front_door_waf.tf:13-31`](../../infra/azure/azure_front_door_waf.tf#L13-L31).

**Course link.** Lab 6: a reverse proxy, like Nginx's `proxy_pass`, run by Microsoft at the edge.

## Hop 2: Public IP and load balancer

**Job.** Which machine gets it?

- **The public IP** `pip-minij-gateway-dev` (`40.113.98.203`) is only an address: no machine owns it. Terraform creates it; Traefik's Service attaches it to the load balancer.
- **The load balancer** `kubernetes` is created by AKS. It picks one of the two nodes for each connection and sends it only to nodes that pass its health probe (TCP to port 30659 every 5 s). It works at layer 4 and never reads HTTP.
- It picks **machines, not pods**. Pod IPs live in the cluster's overlay, not in the VNet, so the load balancer can't reach them. Hop 3 does that.

**What changes.** Nothing. *Floating IP* is on, so the packet reaches the node still addressed to `40.113.98.203:80`.

**Show in the Azure Portal.**

1. `rg-minij-dev` → `pip-minij-gateway-dev` → *Overview*: IP `40.113.98.203`, its DNS name, *Associated to* load balancer `kubernetes`.
2. `MC_rg-minij-dev_aks-minij-dev_westeurope` → load balancer `kubernetes`:
   - *Load balancing rules* → the rule ending in `-TCP-80`: port 80 → 80, *Floating IP: Enabled* (why the packet arrives unchanged);
   - *Backend pools*: the two node NICs (what it picks from);
   - *Health probes*: TCP 30659, every 5 s.

**From a terminal.**

```bash
kubectl get svc -n traefik
# traefik   LoadBalancer   EXTERNAL-IP 40.113.98.203   80:30659/TCP

kubectl get nodes -o wide
# the two machines it picks from: 10.50.0.4 and 10.50.0.5

az network lb rule list -g $mc --lb-name kubernetes -o table
# FrontendPort 80, BackendPort 80, EnableFloatingIP True

az network lb probe list -g $mc --lb-name kubernetes -o table
# Protocol Tcp, Port 30659, IntervalInSeconds 5
```

**In code.** The IP is in [`infra/azure/azure_network.tf:20-28`](../../infra/azure/azure_network.tf#L20-L28). Traefik's Service adopts it in [`infra/cluster/kubernetes_traefik.tf:35-44`](../../infra/cluster/kubernetes_traefik.tf#L35-L44):

```hcl
service = {
  type = "LoadBalancer"   # AKS creates the Azure load balancer for this
  annotations = {
    "service.beta.kubernetes.io/azure-pip-name" = local.azure.gateway_pip_name
    ...
  }
}
```

**Course link.** Lab 7: the DNS name is an A record in Microsoft's zone. The load balancer is the course's load balancing and health checks topic.

## Hop 3: The node: NSG, then Cilium

### The NSG

**Job.** Is the sender allowed in? A stateful firewall on the node NICs (AKS creates and manages it).

- One custom rule: allow service tag `AzureFrontDoor.Backend` to `40.113.98.203`. A service tag is a list of IP ranges Microsoft maintains; this one is Front Door's.
- Everything else from the internet hits the default `DenyAllInBound`. So nobody can skip Front Door's HTTPS and WAF by calling the IP directly.
- The tag covers every Front Door customer, not just this one. Hop 4 closes that gap.

**What changes.** Nothing. It only allows or drops.

**Show in the Azure Portal.** `MC_rg-minij-dev_aks-minij-dev_westeurope` → `aks-agentpool-13829910-nsg`:

1. *Inbound security rules*: priority 500, source `AzureFrontDoor.Backend`, destination `40.113.98.203`, *Allow*. Below it, 65500 `DenyAllInBound`. No rule allows `Internet`.
2. *Network interfaces*: the two node NICs. The NSG sits on the NICs, not on the subnet.

**From a terminal.**

```bash
az network nsg rule list -g $mc --nsg-name $nsg -o table
# Priority 500, Source AzureFrontDoor.Backend, Destination 40.113.98.203, Port 80, Allow

curl -m 5 http://$gw
# curl: (28) Connection timed out   <- we're not Front Door, so the NSG drops us
```

**In code.** One annotation on the Traefik Service, [`infra/cluster/kubernetes_traefik.tf:41-42`](../../infra/cluster/kubernetes_traefik.tf#L41-L42):

```hcl
# Replaces the default allow-Internet NSG rule: only Front Door may connect.
"service.beta.kubernetes.io/azure-allowed-service-tags" = "AzureFrontDoor.Backend"
```

### Cilium

**Job.** Which pod is behind this address? Cilium is the cluster's network data plane, on every node (eBPF, replacing kube-proxy). It knows that `40.113.98.203:80` is Traefik's Service.

**What changes.** The destination: `40.113.98.203:80` → Traefik pod `10.244.1.110:8000` (DNAT). It's the same connection, with only the address rewritten. This is the one address translation on the way in. Cilium reverses it for the reply.

**Show in the Azure Portal.** `aks-minij-dev` → *Settings* → *Networking*: Azure CNI Overlay, Cilium data plane, pod range `10.244.0.0/16`. Cilium's tables aren't in the portal; use the terminal.

**From a terminal.**

```bash
kubectl exec -n kube-system ds/cilium -- cilium-dbg service list | grep 40.113.98.203
# 40.113.98.203:80/TCP   LoadBalancer   1 => 10.244.1.110:8000/TCP (active)

kubectl get pods -n traefik -o wide
# the Traefik pod: 10.244.1.110, on the workload node
```

**In code.** [`infra/azure/azure_aks.tf:22-32`](../../infra/azure/azure_aks.tf#L22-L32):

```hcl
network_profile {
  network_plugin      = "azure"
  network_plugin_mode = "overlay"   # pod IPs in 10.244.0.0/16, outside the VNet
  network_data_plane  = "cilium"
  ...
}
```

**Course link.** Lab 6: the NSG is the same idea as `ufw`, a stateful filter in front of the service. Lab 5: NAT, here applied to the destination (DNAT).

## Hop 4: Traefik

**Job.** Which app, and did it come through our Front Door? Traefik is the cluster's HTTP router, a second reverse proxy, configured with the Kubernetes Gateway API: Gateway `traefik-gateway` (the entry point) and HTTPRoute `app` (the rules).

| Rule | Matches | Sent to |
|---|---|---|
| 1 | Path `/api` **and** `X-Azure-FDID` = this profile's ID | `app-server` |
| 2 | Any other path **and** the same header | `app-client` (the SPA) |

- No matching header → **404**. This closes the NSG's gap: another customer's Front Door can reach Traefik, but can't send this ID.
- Traefik picks a ready pod and opens a new connection straight to its IP.

**What changes.** A new connection: from Traefik's pod IP to `app-server` pod `10.244.1.174:8080`.

**Show in the Azure Portal.** `aks-minij-dev` → *Kubernetes resources*:

1. *Services and ingresses*: Service `traefik`, type *LoadBalancer*, external IP `40.113.98.203`.
2. *Custom resources* → `httproutes.gateway.networking.k8s.io` → `app` → YAML: the two rules and the `X-Azure-FDID` match.

**From a terminal.**

```bash
kubectl get gateway -A
# traefik-gateway   ADDRESS 40.113.98.203   PROGRAMMED True

kubectl get httproute app -n app -o yaml
# under spec.rules: /api -> app-server, / -> app-client, both require X-Azure-FDID

kubectl run curl -n app --rm -it --restart=Never --image=curlimages/curl -- curl -i http://traefik.traefik.svc/api/hello
# HTTP/1.1 404 Not Found   <- same path, but no X-Azure-FDID header
```

The HTTPRoute's YAML shows the Front Door ID, as the portal's *Overview* does.

**In code.** [`deploy/helm/app/templates/httproute.yaml:16-30`](../../deploy/helm/app/templates/httproute.yaml#L16-L30):

```yaml
rules:
  - matches:
      - path: { type: PathPrefix, value: /api }
        headers:
          - { type: Exact, name: X-Azure-FDID, value: "<front door id>" }
    backendRefs:
      - name: app-server
        port: 80
  ...
```

Traefik itself is installed by [`infra/cluster/kubernetes_traefik.tf`](../../infra/cluster/kubernetes_traefik.tf).

**Course link.** Lab 6: Nginx `location` blocks and `proxy_pass`. An HTTPRoute rule is the same decision, written as a Kubernetes object.

## Hop 5: The app pod

**Job.** Answer the request. The `app-server` pod runs the Fastify API on port 8080 and returns JSON with the deployed version.

The Service `app-server` isn't a hop on this path. It works as a directory: its EndpointSlice lists the ready pods (those passing the readiness probe), and Traefik picks from that list.

**What changes.** Nothing. The packet arrives already addressed to the pod.

**Show in the Azure Portal.** `aks-minij-dev` → *Kubernetes resources* → *Workloads* → *Pods*, namespace `app`: `app-server-…`, IP `10.244.1.174`, *Running*.

**From a terminal.**

```bash
kubectl get pods -n app -o wide
# app-server-…   Running   10.244.1.174

kubectl get endpointslices -n app
# app-server-…   8080   10.244.1.174   <- the list Traefik picks from
```

The `curl` from hop 1 is this pod's answer.

**In code.** The Service, [`deploy/helm/app/templates/server-service.yaml:9-15`](../../deploy/helm/app/templates/server-service.yaml#L9-L15), and the listening port, [`server/src/server.ts:3-4`](../../server/src/server.ts#L3-L4):

```ts
const port = Number(process.env.PORT ?? 8080);
const host = process.env.HOST ?? "0.0.0.0";
```

**Course link.** Lab 6: sockets and listening addresses. Each pod has its own IP, so the server and the client can both listen on 8080.

## The way back

The response retraces the path. Cilium reverses its address rewrite. The NSG lets the reply out because it is stateful. Traefik and Front Door answer on the connections they hold, and Front Door re-encrypts for the browser. The browser's IP only reaches the app in the `X-Forwarded-For` header.

## Proving the filters work

Three filters, each closing the previous one's gap:

1. **WAF (Front Door):** limits how fast one client can send.
2. **NSG:** only Front Door can reach the IP, so nobody can bypass HTTPS and the WAF.
3. **Traefik's header check:** only *this* Front Door gets through, which closes the shared service-tag gap.

| Check | Command | Expected | Shows |
|---|---|---|---|
| Normal request | `curl https://$fd/api/hello` | JSON with the version | The whole path works |
| Plain HTTP | `curl -I http://$fd` | `307` to `https://` | Hop 1 |
| Straight to the public IP | `curl -m 5 http://$gw` | Timeout | Hop 3: the NSG |
| In the cluster, no header | the `kubectl run curl …` in hop 4 | `404` | Hop 4: the header check |

[`infra/scripts/smoke.sh`](../../infra/scripts/smoke.sh) runs these and a few more. Its run on 2026-11-26 passed 8 of 8: [`evidence/2026-11-26-recreate/05-attempt-3-success.txt`](evidence/2026-11-26-recreate/05-attempt-3-success.txt), lines 816–835.

## Evidence: building the stack on 2026-11-26

The stack was deleted on 2026-11-24 and rebuilt from this repository on 2026-11-26. The files are in [`evidence/2026-11-26-recreate/`](evidence/2026-11-26-recreate/), and its [`00-README.md`](evidence/2026-11-26-recreate/00-README.md) has the details. Times are local (+07).

Show them in this order:

| # | File | Time | What it shows | Point at |
|---|---|---|---|---|
| 1 | [`01-step-0-state-storage.azure-activity.txt`](evidence/2026-11-26-recreate/01-step-0-state-storage.azure-activity.txt) | 11:17–11:18 | `infra/bootstrap.sh` created the Terraform state storage | All rows |
| 2 | [`02-step-1-azure-resources.azure-activity.txt`](evidence/2026-11-26-recreate/02-step-1-azure-resources.azure-activity.txt) | 11:22–11:34 | `terraform apply` of `infra/azure`, as Azure recorded it | The first 26 rows |
| 3 | [`03-attempt-1-traefik-timeout.txt`](evidence/2026-11-26-recreate/03-attempt-1-traefik-timeout.txt) | 12:05–12:11 | First recorded run. Stopped when Traefik's install timed out | Lines 52, 94–95, 596, 666–668 |
| 4 | [`04-attempt-2-state-lock-reset.txt`](evidence/2026-11-26-recreate/04-attempt-2-state-lock-reset.txt) | 12:15–12:18 | Second run. Stopped when the state storage connection was reset | Line 126 |
| 5 | [`05-attempt-3-success.txt`](evidence/2026-11-26-recreate/05-attempt-3-success.txt) | 12:19–13:17 | Third run: every step passed | See below |
| 6 | [`06-aks-network.azure-activity.txt`](evidence/2026-11-26-recreate/06-aks-network.azure-activity.txt) | 11:23–12:23 | Azure's record of the network AKS manages | The last two rows |

More on each file:

- **File 2:** the resources the apply created are the VNet and subnet, the gateway public IP, the container registry, Front Door with its WAF, AKS, and the role assignments.
- **File 3:** before the timeout, Azure matched the code, both nodes were ready, and 18 of the 19 in-cluster resources were created.
- **File 6:** the last two rows, at 12:23, are the load balancer rule and NSG rule added when Traefik's Service took the gateway IP (hops 2 and 3).

The lines to point at in file 5:

| Lines | What they show |
|---|---|
| 52 | Azure matches the code |
| 94–95 | Both nodes `Ready` |
| 247 | Traefik installed |
| 259 | Traefik's external IP |
| 263 | Gateway programmed |
| 563, 764 | Both images built |
| 771 | Helm deployed |
| 820–833 | Smoke test, 8 of 8 PASS |

If time is short, show file 5's smoke test, then the last two rows of file 6.

Both failed runs stopped on network errors between the laptop and Azure, not on the configuration. Between runs 2 and 3, the stale lock on `cluster.tfstate` was released by hand; `00-README.md` has the details. The unedited recordings and the full Activity Log JSON are in `raw/`.

## Not on this path yet

- **No encryption between Front Door and the cluster.** The fix is an HTTPS listener on the Gateway with a certificate. Private Link would need Front Door Premium, which the subscription's policy blocks.
- **No filtering between pods.** Cilium can enforce NetworkPolicy, but none exists for the app or for Traefik, so any pod can reach any pod. The only policy in the cluster is AKS's own, for `konnectivity-agent` in `kube-system`.
- **IPv4 only.** AKS supports dual stack, but it isn't enabled.

## If someone asks

- **What's the address plan?**

  | Range | Used for |
  |---|---|
  | `10.50.0.0/16` | VNet `vnet-minij-dev` |
  | `10.50.0.0/22` | Subnet `snet-aks`: node IPs (Azure keeps 5 of each subnet's addresses) |
  | `10.244.0.0/16` | Pod IPs (overlay), a /24 per node, up to 250 pods per node |
  | `10.51.0.0/16` | Service IPs (ClusterIPs), virtual: no interface owns them |

  The ranges must not overlap. With Azure CNI Overlay, Azure routes each node's /24 directly, with no tunnel.
- **What if the load balancer picks the node without Traefik?** Both nodes pass the health probe, so it can. Cilium on that node rewrites the destination as usual, also rewrites the source to its own IP (`10.50.0.4`, SNAT), and forwards the packet to the workload node. The reply returns the same way, and both rewrites are undone. Traefik then sees `10.50.0.4` as the source instead of Front Door.
- **Why doesn't Traefik use the Service's ClusterIP?** Traefik reads the Service's EndpointSlice and connects to a pod IP directly. Cilium's connection table on 2026-11-26 showed Traefik → `10.244.1.174:8080`, and nothing to the ClusterIP. The ClusterIP is used when a pod calls a Service by name.
- **Why does the load balancer show two frontend IPs?** The second is for the nodes' outgoing traffic (the outbound rule). That is the load balancer's only address translation, and it isn't on this path.
- **Why doesn't Front Door health-probe the origin?** There is only one origin, so there's nothing to fail over to, and a probe has no `X-Azure-FDID`, so Traefik would answer it with 404.
- **Why port 8080?** It's the usual port for a non-root container, which can't bind ports below 1024 on many hosts. (On these nodes containerd allows it anyway; the Service maps 80 to 8080.)

## How this report was checked

On 2026-11-26, with the stack running, each hop was compared with Azure and the cluster. The commands in the hops were run that day, and their outputs are copied from that run.

| Claim | Checked with | Result |
|---|---|---|
| Front Door route, origin, WAF | `az afd route show`, `az afd origin show`, `az network front-door waf-policy show` | Match. WAF in Prevention mode |
| DNS, certificate, redirect | `dig`, `openssl s_client`, `curl http://…` | One CNAME, then an A record. `CN=*.azurefd.net`. `307` to `https://` |
| Load balancer keeps the destination | `az network lb rule list`, `probe list` | Rule 80 → 80, floating IP on. Probe TCP 30659 every 5 s |
| NSG on the node NICs | `az network nsg rule list`, `az vmss list` | One custom rule: `AzureFrontDoor.Backend` → `40.113.98.203`, Allow. The subnet has no NSG |
| Front Door source addresses | `az network list-service-tags` | `69.15.0.0/16` and `147.243.0.0/16` are in `AzureFrontDoor.Backend` |
| DNAT at the node | `cilium-dbg service list` | `40.113.98.203:80` → `10.244.1.110:8000` |
| SNAT on the other node | `cilium-dbg bpf nat list`, `cilium-config` | Sources rewritten to `10.50.0.4`. `bpf-lb-mode: snat` |
| Traefik dials the pod IP | `cilium-dbg bpf ct list global` | Traefik → `10.244.1.174:8080`, none to `10.51.39.216` |
| Gateway, HTTPRoute, pods, EndpointSlice | `kubectl get gateway`, `httproute`, `pods,endpointslices` | Match |

See also: [`docs/diagrams/network-topology.html`](../diagrams/network-topology.html) for the same hops drawn as network zones, and [`docs/resources.md`](../resources.md) for every resource in the setup.
