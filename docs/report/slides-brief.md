# Slide brief for Claude Design

Paste everything below the line into Claude Design. The numbers and names in it match the running stack on 2026-11-26 and [`follow-the-request.md`](follow-the-request.md). Fill in the three placeholders on slide 1.

---

Make a 12-slide, 16:9 deck for a networking course (SNA) presentation. The audience knows networking basics (IP addresses, subnets, NAT, DNS, firewalls, reverse proxies) but not Azure. The talk lasts 10–12 minutes, followed by a live demo. It follows one web request from a browser to a container and back, and explains what each component does to it.

## Style

- Clean and technical, light background.
- Three zones appear on almost every slide. Give each zone one colour and use it the same way throughout:
  - **Microsoft edge:** DNS, Front Door.
  - **Azure network:** public IP, load balancer, NSG, VNet.
  - **Kubernetes cluster:** Cilium, Traefik, pods.
- Few words on each slide: a headline that states the point, and at most four short bullets. The detail goes in the speaker notes ("Say" below).
- Draw flows left to right. Use simple generic icons (globe, shield, server, container), not vendor logos.
- Put IP addresses, ports and resource names in a monospace font.

## Slides

### 1. Title

- Title: **Following one request through minijourney**
- Subtitle: Azure Front Door → Azure network → Kubernetes (AKS)
- [Your name] · [Course] · [Date]

### 2. What minijourney is

Headline: **A small web app, deployed the way production apps are**

- A React single-page app and a Fastify JSON API, each in its own container
- Runs on Azure Kubernetes Service (AKS), behind Azure Front Door
- Everything is code: Terraform for Azure, Helm for the app, GitHub Actions for deploys

Visual: three boxes in a row, one per zone: Front Door → Azure network → AKS.

Say: This talk follows one request, `GET /api/hello`, and stops at every hop to show what it does and what it changes.

### 3. The path at a glance

Headline: **One request, five hops**

Visual: the main diagram of the deck, a left-to-right flow grouped into the three zones:

Browser → DNS → **1 Front Door** → **2 Public IP + load balancer** → **3 Node: NSG, then Cilium** → **4 Traefik** → **5 App pod**

Under each hop, in small text, the question it answers:

| Hop | Question it answers |
|---|---|
| DNS | Where do I send this? |
| Front Door | Is this a valid HTTPS request, and where does it go? |
| Load balancer | Which machine gets it? |
| NSG | Is the sender allowed in? |
| Cilium | Which pod is behind this address? |
| Traefik | Which app gets it, and did it come through our Front Door? |
| App pod | (answers the request) |

Say: Each part answers one question. The next slides take them zone by zone.

### 4. Front Door: the public entrance

Headline: **Front Door is the only public entrance**

- HTTPS ends here; plain HTTP gets a 307 redirect to HTTPS
- WAF: blocks any client that sends more than 300 requests a minute
- Adds the header `X-Azure-FDID`: proof that a request came through *our* Front Door
- Reverse proxy: opens a new connection to the cluster

Visual: Browser —HTTPS :443→ Front Door —HTTP :80→ `40.113.98.203`

Say:
- It's a reverse proxy, like Nginx's `proxy_pass`, run by Microsoft at many edge locations around the world. The browser reaches the nearest one through an anycast IP.
- The hop from Front Door to the cluster is plain HTTP, a known limit (slide 11).

### 5. Getting into the cluster's network

Headline: **An address, a dispatcher and a firewall**

- **Public IP** `40.113.98.203`: only an address; no machine owns it
- **Load balancer:** picks a healthy node (health check every 5 s) and doesn't change the packet
- **NSG** (firewall on the nodes): allows only Front Door's IP ranges; everything else is dropped

Visual: the public IP feeding a load balancer that fans out to two nodes, with a shield on each node for the NSG.

Say:
- The load balancer works with machines, not pods. Pods live in an overlay network it can't reach, which is why the next step exists.
- Calling the public IP directly just times out, because the NSG drops it.

### 6. The address plan

Headline: **Four address ranges that must not overlap**

| Range | Used for |
|---|---|
| `10.50.0.0/16` | VNet |
| `10.50.0.0/22` | Nodes (`10.50.0.4`, `10.50.0.5`) |
| `10.244.0.0/16` | Pods (overlay), a /24 per node |
| `10.51.0.0/16` | Kubernetes Services (virtual IPs) |

Visual: nested blocks. The node subnet sits inside the VNet; the pod and Service ranges sit beside it, drawn as separate (overlay and virtual) spaces.

Say: With Azure CNI Overlay, pod IPs never appear in the VNet. Each node owns a /24 of the pod range, and Azure routes between them with no tunnel.

### 7. Inside Kubernetes

Headline: **Cilium translates, Traefik routes**

- **Cilium** (on every node): rewrites `40.113.98.203:80` → Traefik pod `10.244.1.110:8000` (DNAT)
- **Traefik** (Gateway API): no valid `X-Azure-FDID` → 404; `/api` → API, everything else → web app
- **App pod:** Fastify on port 8080 answers with JSON

Visual: a node box. Inside it, a Cilium arrow points to Traefik, and Traefik splits to two pods (`app-server`, `app-client`).

Say: Traefik is the second reverse proxy. It reads the list of ready pods and connects to one directly.

### 8. What changes at each hop

Headline: **Two proxies and one NAT**

| Leg | Source | Destination |
|---|---|---|
| Browser → Front Door | Browser IP | Front Door anycast IP `:443` |
| Front Door → node | Front Door IP | `40.113.98.203:80` |
| After Cilium (NAT) | Unchanged | `10.244.1.110:8000` (Traefik) |
| Traefik → app | `10.244.1.110` | `10.244.1.174:8080` |

- **Proxy** (Front Door, Traefik): ends the connection and opens a new one
- **NAT** (Cilium): rewrites the addresses, same connection
- The load balancer does neither

Say: The app never sees the browser's IP as the source. It arrives in the `X-Forwarded-For` header that Front Door adds.

### 9. Security in three layers

Headline: **Each filter closes the previous one's gap**

1. **WAF** (Front Door): limits how fast one client can send
2. **NSG**: only Front Door can reach the public IP → a direct request times out
3. **Header check** (Traefik): only *our* Front Door gets through → a request without the header gets 404

Visual: three gates in a row along the request path, each labelled with what it stops.

Say: The NSG allows every Front Door customer, because the IP ranges are shared. The header check closes that gap.

### 10. Built from code, and proven

Headline: **Rebuilt from scratch on 26 November 2026**

- Terraform: first the Azure resources, then the in-cluster platform (Traefik, Gateway API)
- Images built in Azure Container Registry, then deployed with Helm
- GitHub Actions deploys with OIDC, with no stored passwords
- Smoke test after the rebuild: **8 of 8 checks passed**

Visual: a pipeline: Terraform → Container Registry → Helm → smoke test ✓.

Say: Two earlier attempts stopped on network errors between the laptop and Azure. The recorded logs are the evidence.

### 11. Course topics, and what's next

Headline: **The course, in one request**

Left column, course topics:
- DNS: A and CNAME records (Front Door hostname)
- Reverse proxy (Front Door, Traefik)
- Stateful firewall (NSG)
- NAT (Cilium)
- Subnetting (address plan)
- Load balancing and health checks

Right column, not done yet:
- No encryption from Front Door to the cluster
- No network policy between pods
- IPv4 only

### 12. Live demo

Headline: **Live: proving each filter**

| Command | Expected |
|---|---|
| `curl https://<front door>/api/hello` | 200, JSON |
| `curl -I http://<front door>` | 307 → HTTPS |
| `curl -m 5 http://<gateway IP>` | Timeout (NSG) |
| In-cluster request without the header | 404 (Traefik) |

## Rules

- Use only the numbers and names in this brief. Don't invent any.
- Don't show the Front Door ID, a subscription ID or any email address.
- Keep it high level: no Kubernetes YAML or Terraform code on the slides.
