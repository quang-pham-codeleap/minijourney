# Proposal: run minijourney on AKS instead of a single VM

Status: accepted, implemented (see [PLAN.md](plans/PLAN.md)) · Date: 2026-11-21 · Author: Quang Pham

Update 2026-11-26: the Key Vault secret path (sections 4.3 and 4.4) was removed to keep the project focused on networking. See [PLAN-cut-secret-path.md](plans/PLAN-cut-secret-path.md).

## Summary

minijourney is one Fastify API and one React SPA. That workload fits on one small VM, and a VM would be cheaper (roughly €50–115 a month against about €190) and faster to set up. We run it on AKS anyway, because the project exists to build and prove a hosting pattern, and the app is the smallest thing that exercises every part of it.

The pattern pays for itself once there is more than one service, more than one environment or more than one person deploying. That is the normal case on client projects. On AKS, safe deploys, a narrowly scoped CI identity, per-service identities, secret mounting and OS patching come built in or as configuration. On a VM we would have to script each of them ourselves, and keep those scripts working.

This document describes both options, what AKS gives us, what it costs us, and when a VM is the better choice.

## 1. Context

- **The app:** a Fastify API (`server/`) and a Vite/React SPA (`client/`). One environment (`dev`), one resource group, in the Code Leap Playground subscription.
- **The purpose:** a working reference of a common Azure hosting pattern: Front Door as the only public entry, AKS with Gateway API, workload identity, the Key Vault CSI driver, and GitHub Actions deploying over OIDC with Helm. It is shrunk to the smallest size that still has every moving part.
- **Constraints that apply to both options:** VMs limited to 2 vCPU or fewer, a regional quota of 10 vCPU shared with colleagues, and Front Door Standard only (no Premium, no Private Link).

So the question here is narrower than "what is the cheapest way to host two containers". It is: given that we want a setup we can grow and reuse, is Kubernetes worth its overhead compared with a VM?

## 2. The two options

### Option A: one VM

A reasonable VM setup, so the comparison is fair:

- One Ubuntu VM (`Standard_D2as_v6`, or `Standard_B2s` to save money), created by Terraform with cloud-init.
- Docker Compose runs `server`, `client` and a reverse proxy. Either Caddy terminates TLS with a Let's Encrypt certificate, or Front Door stays in front and the NSG admits only `AzureFrontDoor.Backend`, as it does today.
- A system-assigned managed identity on the VM reads `demo-secret` from Key Vault at startup.
- GitHub Actions builds the images, pushes them to ACR, then runs `docker compose pull && docker compose up -d` on the VM over SSH or `az vm run-command`.
- `unattended-upgrades` installs OS patches.

### Option B: AKS (what we built)

- Front Door → public IP (NSG admits Front Door only) → Traefik (Gateway API) → HTTPRoute → Services → Pods.
- Two node pools: `system` for critical add-ons only, and `workload` for the app, autoscaling between 1 and 2 nodes.
- The `server` pod has its own Entra identity through workload identity, and the Key Vault secret is mounted as a file by the CSI driver.
- GitHub Actions logs in with OIDC, pushes to ACR, runs `helm upgrade --atomic --wait`, then a smoke test.
- Everything is declared in two Terraform roots and one Helm chart.

[README.md](../README.md) has the runbook and [resources.md](resources.md) explains every resource.

## 3. What the VM does better

These are real advantages, and for some apps they decide the matter:

- **It's cheaper.** About €50–115 a month against about €190. See section 5.
- **It has fewer moving parts.** One Terraform root. No CRDs, no Traefik chart, no `kubelogin`, and no Kubernetes RBAC on top of Azure RBAC. Most entries under README "Troubleshooting" and "Things that change or can go wrong on a recreate" would not exist.
- **It's faster to create and recreate.** A VM with cloud-init is ready in minutes. Recreating the AKS stack takes 30–40 minutes, mostly waiting.
- **It's easier to debug for most people.** `ssh`, `docker logs`, `journalctl`. Nobody has to learn pods, services, routes and events first.
- **The next person needs fewer skills.** Linux and Docker are enough.

If the app will stay one API and one SPA, with one person deploying, these points win.

## 4. Why AKS anyway

Each point names the part of this repo that provides it, and what the VM version would take.

### 4.1 Deploys are gated, and roll back on their own

CI runs `helm upgrade --install ... --atomic --wait --timeout 5m`. A new pod gets traffic only after its readiness probe on `/api/healthz` passes. The old pod keeps serving until then, so a deploy has no downtime even with one replica. If the new pod never becomes ready, Helm rolls back to the previous release by itself. `helm rollback app -n app` goes back to any earlier release in one command.

On the VM, `docker compose up -d` stops the old container and then starts the new one. Every deploy causes a short outage, and a broken image stays live until someone notices. Zero-downtime deploys on a VM mean building blue/green by hand: two upstreams, a health check and a proxy reload.

### 4.2 CI gets a narrow permission instead of a shell

The GitHub identity `id-minij-github-dev` logs in with OIDC, so GitHub stores no Azure secrets. It can push images and write in namespace `app`, and nothing else: AKS RBAC Writer scoped to `namespaces/app`, plus two RoleBindings for HTTPRoutes and SecretProviderClasses (`infra/cluster/integration_github.tf`). `infra/scripts/smoke.sh` checks that it can't create Deployments in `default`.

On a VM, deploying means running commands on the machine. That takes either SSH, with a private key stored as a GitHub secret and a user in the `docker` group (equivalent to root), or `az vm run-command`, which runs as root and needs a role with `runCommand/action` such as Virtual Machine Contributor. Either way, a compromised pipeline owns the whole machine.

### 4.3 Each workload gets its own identity

The `server` service account is federated to `id-minij-server-dev`, which has Key Vault Secrets User on the vault and nothing more. The `client` pod has no identity and doesn't mount a service account token (`automountServiceAccountToken: false`).

On a VM, the managed identity belongs to the machine. Any process on it, nginx included, can request a token from the instance metadata endpoint. With one service that is fine. With several, every service holds the combined permissions of all of them.

### 4.4 Secrets arrive as files and rotate

The Key Vault CSI driver mounts `demo-secret` at `/mnt/secrets-store/demo-secret`, with rotation enabled on the cluster. The app reads a file. It has no Azure SDK and no credentials in code.

On a VM, we would write a startup script that fetches the secret into a file or an env file, plus a timer to refresh it. That is doable, but it is code we own.

### 4.5 The platform patches itself

`automatic_upgrade_channel = "patch"` and `node_os_upgrade_channel = "NodeImage"` in `infra/azure/azure_aks.tf`. AKS applies Kubernetes patch releases and new node images on its own. It adds one surge node (`max_surge = "1"`), moves pods onto it, then replaces the old node. Nobody logs in to patch.

On a VM, `unattended-upgrades` installs packages, but kernel updates need a reboot, and on a single VM a reboot is downtime. Docker engine upgrades restart the containers too. In practice reboots get postponed and the machine drifts.

### 4.6 Failures heal without a person

Liveness probes restart a hung process. A failed node is replaced and its pods are scheduled again. The workload pool adds a second node when pods no longer fit.

On a VM, Docker's restart policy covers crashes but not hangs. Azure restarts a VM after a host failure, but the site is down meanwhile and nothing checks that the app came back healthy.

To be fair: `dev` runs one replica of each service on one workload node, so a node failure is still a short outage today. The difference is the cost of fixing that. On AKS it is `replicas: 2` and a topology spread in the chart. On a VM it is a second VM, a load balancer and a way to keep both in sync.

### 4.7 The next service, environment or team is a copy, not a redesign

- **Another service:** a Deployment, a Service and a rule in the HTTPRoute. Same pipeline, same identity pattern, same secret pattern.
- **Another environment:** a `prod.tfvars` with its own state key and GitHub environment ([PLAN.md](plans/PLAN.md) section 10), or a namespace for PR previews.
- **Another team:** the platform/app split is already in place. Terraform owns namespaces, service accounts and RBAC. The app repo owns workloads and routes through Helm. App teams can't change the platform, and the platform doesn't need to know app internals.

On a VM each of these is manual work: new ports and proxy config, a VM per environment, and once one VM isn't enough, a load balancer, health checks, image distribution and rolling restarts. At that point we would be building a small orchestrator ourselves.

### 4.8 It's the pattern used on real projects

The setup follows the hosting pattern of larger projects: Front Door, AKS with Gateway API, workload identity, and Helm deploys over OIDC. The Helm chart was modelled on an existing service chart (PLAN.md phase 5). A playground is the cheap place to learn this pattern's failure modes: role assignment propagation, public IP adoption, OIDC subject mismatches, Front Door propagation. All of them are now written up in the README and PLAN.md section 8. A VM would teach none of them.

## 5. What AKS costs us

### Money

Same price list as [resources.md](resources.md#what-it-costs): westeurope list prices, running 24/7. Estimates, not quotes.

| Item | AKS (current) | VM behind Front Door | Minimal VM |
|---|---|---|---|
| Compute | system node ~€55 + workload node ~€65 (second workload node at peak: +€65) | 1× D2as_v6 ~€65 | 1× B2s ~€35 |
| Front Door Standard | ~€35 | ~€35 | none (Caddy + Let's Encrypt) |
| Load balancer and public IPs | ~€20 | ~€4 (one IP) | ~€4 |
| OS disks | ~€10 | ~€5 | ~€5 |
| ACR Basic | ~€5 | ~€5 | ~€5 |
| **Per month** | **~€190 (~€255 at peak)** | **~€115** | **~€50** |

About €55 of the AKS bill is the system node, which runs only Kubernetes add-ons. It is a fixed cost of the platform and doesn't grow as services are added.

When idle: a stopped AKS cluster still costs about €70 a month (Front Door, IPs, disks, ACR). A deallocated VM costs its disk and IP, plus Front Door if kept. Deleting the AKS stack leaves only the state storage (cents), which is the current state.

### Complexity

- Two Terraform roots, because the `helm` and `kubernetes` providers need a live cluster at plan time.
- Gateway API CRDs and the Traefik chart to keep up to date.
- Two RBAC systems (Azure RBAC for Kubernetes, and Kubernetes RBAC for the CRDs), with 1–5 minutes of propagation delay after changes.
- More tooling: `kubectl`, `helm`, `kubelogin`.
- 30–40 minutes to recreate the stack.
- A learning curve for anyone new to Kubernetes.

### How we keep that in check

- **Documentation:** the README runbook, [resources.md](resources.md) (every resource and why it exists), [k8s-concepts.html](diagrams/k8s-concepts.html) and [architecture.html](diagrams/architecture.html).
- **Checks:** `infra/scripts/verify.sh` runs offline (`fmt`, `validate`, mocked tests). `infra/scripts/smoke.sh` runs the live acceptance checks, and CI runs a smoke test after every deploy.
- **Cost:** `az aks stop` outside working hours, and delete/recreate when the stack isn't needed for a while (README "Pause").
- **Scope:** no service mesh, no Prometheus or Grafana, no ExternalDNS, no cert-manager (plans/PLAN.md section 9).

## 6. Side by side

| Concern | Single VM | AKS (minijourney) |
|---|---|---|
| Deploy | `compose pull` + `up` over SSH or Run Command, short outage | `helm --atomic --wait`, rolling, gated by readiness |
| Failed deploy | stays live until someone acts | rolled back automatically |
| Rollback | redeploy the previous tag by hand | `helm rollback app -n app` |
| What CI can do | run anything as root on the VM | push images, write in namespace `app` |
| Stored CI secrets | SSH key (none with Run Command over OIDC) | none (OIDC) |
| Workload identity | one per VM, shared by every process | one per service account |
| Secrets | boot script, rotation by hand | CSI mount, rotation on |
| OS patching | `unattended-upgrades`, reboot means downtime | node image and patch channels, surge node |
| Hung process | not detected | restarted by liveness probe |
| Scaling | resize the VM (restart) | node autoscaler 1–2, replicas in values |
| New service | compose entry, proxy config, ports | Deployment, Service, route rule |
| New environment | another VM and its config | tfvars, state key, GitHub environment |
| Cost per month | ~€50–115 | ~€190 |
| Create or recreate | minutes | 30–40 minutes |
| Skills needed | Linux, Docker | plus Kubernetes, Helm, Gateway API, AKS RBAC |

## 7. Managed options in between

Reviewers usually ask about two managed services that sit between a VM and AKS:

- **Azure Container Apps.** Managed containers with revisions, traffic splitting, scale to zero, managed identity and Key Vault references. For a small real product it is probably the best fit, since it gives most of section 4 without running a cluster. It doesn't suit this project because it hides the layer we want to practise (nodes, Gateway API, RBAC, Helm), and the projects this setup mirrors run on AKS.
- **App Service (Web App for Containers).** Deployment slots, managed TLS and managed identity. The same reasoning applies.

## 8. When a VM is the right call

Choose a VM, or Container Apps, when most of these hold:

- one or two services, and it will stay that way
- one environment
- one person deploys, and a few seconds of downtime per deploy is acceptable
- the monthly bill matters more than anything in section 4
- a short-lived demo or proof of concept
- nobody on the team will look after Kubernetes

Choose AKS when any of these is likely during the project's life:

- several services, or several teams sharing one platform
- several environments, or PR preview environments
- zero-downtime deploys and automatic rollback are required
- per-service identities and least-privilege CI are required, for example by a security review or the client
- production will run on AKS

## 9. Decision

Keep minijourney on AKS. The extra €75–140 a month and the added complexity buy a setup whose deploys, identities, secrets and patching already work the way a multi-service production setup has to, and which is documented and tested end to end.

For a new app that is small and will stay small, start on Container Apps or a VM and use section 8 to decide.
