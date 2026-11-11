# Kubernetes concepts, explained through minijourney {#k8s-minijourney}

minijourney runs two containers on AKS: a Fastify API and an nginx SPA. **Kubernetes turns the Helm chart's YAML into running Pods, stable Service addresses, Gateway routes and mounted secrets**, and keeps them that way.

- A Deployment keeps one Pod of each app running and replaces it on every new image tag.[](source:server-deploy)
- A Service gives those Pods a fixed in-cluster address, so Traefik never needs Pod IPs.[](source:server-svc)
- An HTTPRoute tells the Traefik Gateway which paths go to which Service.[](source:route)
- A ServiceAccount plus workload identity lets the server Pod read Key Vault without a stored password.[](source:server-sa)

@answer scope="minijourney at commit e941621 · dev environment · one AKS cluster with two node pools"
@meta locale=en
@source aks title="AKS cluster and node pools" path=infra/azure/azure_aks.tf lines=1:97
@source traefik title="Traefik and its Gateway" path=infra/cluster/kubernetes_traefik.tf lines=1:72
@source ns title="Namespace app and LimitRange" path=infra/cluster/kubernetes_app_namespace.tf lines=1:30
@source server-sa title="ServiceAccount server" path=infra/cluster/integration_server.tf lines=1:13
@source fed title="Federated credential for the server identity" path=infra/azure/integration_server.tf lines=1:38
@source ci-rbac title="Kubernetes RBAC for CI" path=infra/cluster/integration_github.tf lines=1:57
@source server-deploy title="Server Deployment" path=deploy/helm/app/templates/server-deployment.yaml lines=1:64
@source server-svc title="Server Service" path=deploy/helm/app/templates/server-service.yaml lines=1:15
@source route title="HTTPRoute" path=deploy/helm/app/templates/httproute.yaml lines=1:30
@source spc title="SecretProviderClass" path=deploy/helm/app/templates/secretproviderclass.yaml lines=1:21
@source values title="Chart defaults" path=deploy/helm/app/values.yaml lines=1:56
@source workflow title="Deploy workflow" path=.github/workflows/deploy.yaml lines=1:109
@source k8s-docs title="Kubernetes concepts documentation" url=https://kubernetes.io/docs/concepts/
@source gw-docs title="Gateway API documentation" url=https://gateway-api.sigs.k8s.io/

## How does a request reach a Pod? {#request}

@sequence id=request-path title="GET /api/hello through Front Door"
| actor browser | Browser | external |
| actor afd | Front Door | cloud |
| actor lb | Azure LB | security |
| actor traefik | Traefik Gateway | backend |
| actor svc | Service app-server | backend |
| actor pod | Pod app-server | backend |
| browser | afd | GET /api/hello over HTTPS | emphasis |
| afd | lb | HTTP :80 plus X-Azure-FDID | emphasis |
| lb | traefik | forward, Front Door IPs only | emphasis |
| traefik | svc | HTTPRoute match on /api | emphasis |
| svc | pod | to a ready Pod on :8080 | emphasis |
| pod | traefik | 200 with version | return |
| traefik | afd | 200 | return |
| afd | browser | 200 over HTTPS | return |

@steps id=request-steps
| s-afd | Front Door | Ends TLS, applies the WAF rate limit of 300 requests per minute per IP, and adds the X-Azure-FDID header. | request-path | afd |
| s-lb | Azure LB | A `LoadBalancer` Service on Traefik makes AKS create this Azure load balancer on a fixed public IP. Its NSG admits only the `AzureFrontDoor.Backend` tag. | request-path | lb |
| s-traefik | Traefik Gateway | Traefik implements the Gateway API. It reads HTTPRoutes from all namespaces and routes by path and header. | request-path | traefik |
| s-svc | Service app-server | A `ClusterIP` Service is a stable virtual IP and DNS name. It picks Pods by label and sends traffic only to Pods whose readiness probe passes. | request-path | svc |
| s-pod | Pod app-server | The Pod is the running container. It listens on :8080; the Service maps port 80 to the named port `http`. | request-path | pod |

## Which objects run the workloads? {#workloads}

| Concept | What it does | In minijourney |
| --- | --- | --- |
| Cluster | A control plane (API server, scheduler, controllers) plus worker machines. You only talk to the API server. | `aks-minij-dev`, Entra ID login, local accounts off |
| Node and node pool | A node is a VM that runs Pods. A pool is a group of identical nodes. | `system` pool (1 node) and `workload` pool (1 to 2 nodes) |
| Namespace | A folder for objects. RBAC and quotas apply per namespace. | `traefik` for the gateway, `app` for the workloads |
| Pod | One or more containers that share an IP and volumes. The smallest thing Kubernetes schedules. | `app-server` (Fastify) and `app-client` (nginx) |
| Deployment | Declares "run N copies of this Pod template". A new image tag makes it roll out a new ReplicaSet. | `app-server` and `app-client`, 1 replica each |
| Labels and selectors | Key-value tags. Deployments and Services find their Pods by label, never by name. | `app.kubernetes.io/name: server` or `client` |
| Service | A stable address in front of changing Pods. `ClusterIP` is reachable only inside the cluster. | `app-server` and `app-client`, port 80 to 8080 |
| Probes | Readiness gates traffic; liveness restarts a stuck container. | Server checks `/api/healthz`, client checks `/` |
| Volume | Storage mounted into a container. | `emptyDir` `/tmp` for nginx, CSI volume for the secret |

## Which objects handle routing, identity and access? {#platform-objects}

| Concept | What it does | In minijourney |
| --- | --- | --- |
| CRD | Adds a new object type to the API server. | Gateway API types, `SecretProviderClass` |
| Gateway | A listener that accepts traffic, owned by the platform team. | `traefik-gateway`, listener `web` on :80 |
| HTTPRoute | Routing rules, owned by the app team, attached to a Gateway by `parentRefs`. | `/api` to server, `/` to client, both need X-Azure-FDID |
| ServiceAccount | The identity a Pod runs as inside Kubernetes. | `server` in `app`, annotated with the Azure client id |
| Workload identity | Entra ID trusts the cluster's OIDC issuer for one ServiceAccount, so the Pod gets Azure tokens. | Subject `system:serviceaccount:app:server` |
| SecretProviderClass | Tells the Secrets Store CSI driver which Key Vault secrets to mount. | `app-kv` mounts `demo-secret` |
| Role, ClusterRole, RoleBinding | A role lists allowed verbs on resources. A RoleBinding grants it inside one namespace. | CI may write HTTPRoutes and SecretProviderClasses in `app` only |
| Helm release | A versioned install of a chart. Helm can roll back to the previous revision. | Release `app` in namespace `app` |

@callout level=note title="Why the CRDs need their own RBAC"
Azure RBAC for Kubernetes covers built-in types like Deployments and Services.
It has no data actions for CRDs, so CI gets ClusterRoles for HTTPRoutes and SecretProviderClasses, bound by RoleBindings in `app`.[](source:ci-rbac)

## Who creates each object? {#layers}

@tree id=ownership-tree title="Three layers, applied in order"
| root | minijourney | - |
| azure | infra/azure (Terraform) | root |
| az-aks | AKS cluster, 2 node pools | azure |
| az-net | VNet, public IP, Front Door, WAF | azure |
| az-store | ACR, Key Vault, demo-secret | azure |
| az-id | Managed identities, role grants | azure |
| cluster | infra/cluster (Terraform) | root |
| cl-crd | Gateway API CRDs | cluster |
| cl-traefik | Traefik and its Gateway | cluster |
| cl-ns | Namespace app, LimitRange | cluster |
| cl-sa | ServiceAccount server, CI RBAC | cluster |
| chart | deploy/helm/app (Helm) | root |
| ch-deploy | Deployments, Services | chart |
| ch-route | HTTPRoute | chart |
| ch-spc | SecretProviderClass | chart |

The platform layers own long-lived objects: namespaces, ServiceAccounts, RBAC and the Gateway. The chart owns what changes on each release.
`infra/cluster` is a separate Terraform root because its Kubernetes and Helm providers need a running cluster at plan time.[](source:traefik)

## How does the server Pod read a secret without a password? {#secret}

@sequence id=secret-flow title="Key Vault secret mounted at Pod start"
| actor kubelet | kubelet on the node | backend |
| actor csi | Secrets Store CSI driver | security |
| actor entra | Entra ID | security |
| actor kv | Key Vault | database |
| kubelet | csi | mount volume for SPC app-kv | emphasis |
| csi | entra | ServiceAccount token for app/server | security |
| entra | csi | Entra token for id-minij-server-dev | return |
| csi | kv | GET demo-secret | security |
| kv | csi | secret value | return |
| csi | kubelet | file at /mnt/secrets-store/demo-secret | return |

@steps id=secret-steps
| k-kubelet | kubelet on the node | Starting the Pod, the kubelet sees a CSI volume that names SecretProviderClass `app-kv`. | secret-flow | kubelet |
| k-csi | Secrets Store CSI driver | The AKS add-on driver requests a token for the Pod's ServiceAccount `server`. | secret-flow | csi |
| k-entra | Entra ID | Entra checks the token against the cluster's OIDC issuer and the federated subject `system:serviceaccount:app:server`. | secret-flow | entra |
| k-kv | Key Vault | The identity holds Key Vault Secrets User, so the read succeeds. | secret-flow | kv |

The server reads the file from `SECRETS_DIR`. The endpoint `/api/secret-check` returns only whether the file exists and its length, never the value.[](source:spc)
The Pod template carries the label `azure.workload.identity/use: "true"` and a checksum of the SecretProviderClass, so a changed secret list restarts the Pod.[](source:server-deploy)

## What happens when you push to main? {#deploy}

@workflow id=deploy-flow title="Push to main, then Kubernetes rolls out"
| lane ci | GitHub Actions |
| lane k8s | Kubernetes |
| push | Push to main | external | ci |
| login | OIDC login | security | ci |
| build | Push images :SHA | backend | ci |
| helm | helm upgrade --atomic | backend | ci |
| apply | API server stores objects | cloud | k8s |
| rollout | New ReplicaSet starts Pods | backend | k8s |
| ready | Ready within 5 min? | backend | k8s |
| smoke | Smoke test via Front Door | external | k8s |
| rollback | Helm rolls back | backend | k8s |
| push > login | |
| login > build | |
| build > helm | |
| helm > apply | manifests |
| apply > rollout | |
| rollout > ready | |
| ready > smoke | yes | emphasis |
| ready > rollback | no |

@steps id=deploy-steps
| d-login | OIDC login | GitHub's token is exchanged for `id-minij-github-dev`. No Azure secret is stored in the repo. | deploy-flow | login |
| d-helm | helm upgrade --atomic | Helm renders the chart with the commit SHA as image tag and sends the objects to the API server. | deploy-flow | helm |
| d-rollout | New ReplicaSet starts Pods | The Deployment controller creates a new ReplicaSet. The scheduler puts its Pod on a workload node, and the kubelet pulls the image from ACR. | deploy-flow | rollout |
| d-ready | Ready within 5 min? | The Service sends traffic to the new Pod once its readiness probe passes. Then the old Pod stops. | deploy-flow | ready |
| d-rollback | Helm rolls back | With `--atomic`, a release that is not ready in 5 minutes returns to the previous revision. | deploy-flow | rollback |

## Where do the Pods run? {#scheduling}

| Mechanism | What it does | In minijourney |
| --- | --- | --- |
| Taint | Repels Pods that lack a matching toleration. | System pool tainted `CriticalAddonsOnly`, so only cluster add-ons land there |
| nodeSelector | Pins a Pod to nodes with a label. | Traefik and both apps use `pool: workload` |
| Requests and limits | Requests reserve CPU and memory for scheduling; limits cap use. | Server requests 50m CPU and 96Mi, capped at 500m and 256Mi |
| LimitRange | Fills in default requests for containers that set none. | 50m CPU and 64Mi in `app` |
| Cluster autoscaler | Adds a node when Pods cannot be scheduled. | Workload pool grows from 1 to 2 nodes |
| securityContext | Runs containers as non-root, read-only, with no Linux capabilities. | Set for both Pods through `values.yaml` |

## Check it yourself {#check}

```bash title="Look at each object in the running cluster"
export AZURE_CONFIG_DIR=~/.azure-codeleap
kubectl get nodes -L pool                         # system + workload nodes
kubectl get gateway -n traefik                    # traefik-gateway, PROGRAMMED=True
kubectl -n app get deploy,rs,pods,svc,httproute,secretproviderclass
kubectl -n app get endpointslices                 # Pod IPs behind each Service
kubectl -n app describe pod -l app.kubernetes.io/name=server
kubectl -n app exec deploy/app-server -- ls /mnt/secrets-store
helm -n app history app                           # one revision per deploy
```

- [ ] `kubectl get nodes -L pool` shows one system node and at least one node with `pool=workload`.
- [ ] Both Pods in `app` are `Running` with `READY 1/1`.
- [ ] The endpoint slice for `app-server` lists the server Pod's IP on port 8080.
- [ ] `curl` from your laptop to the gateway public IP times out, because the NSG admits only Front Door.
- [ ] `/api/secret-check` through Front Door returns `secretMounted: true`.
