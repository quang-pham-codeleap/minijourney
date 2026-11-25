# minijourney docs

Open the HTML files in a browser. They are standalone (no server needed).

| Page | What it shows |
|---|---|
| [architecture.html](architecture.html) | The whole setup on one diagram: request path (Browser → Front Door → LB → node → Traefik → Pod; the Services only give Traefik the Pod IPs), the Key Vault secret path, the deploy path from GitHub Actions, and what Terraform applies from your laptop. Click a box to highlight what it connects to. |
| [network-topology.html](network-topology.html) | The same setup seen by a network admin: zones (Internet, Front Door edge, public Azure endpoints, westeurope, VNet, pod overlay), every address range, the protocol and port of each hop, the four filter points, egress destinations, the management plane, and what is not in place yet. |
| [k8s-concepts.html](k8s-concepts.html) | Core Kubernetes concepts explained with minijourney's own objects: Pod, Deployment, Service, Namespace, Gateway and HTTPRoute, ServiceAccount and workload identity, SecretProviderClass, RBAC, taints and nodeSelector, Helm releases. Ends with `kubectl` checks you can run. |
| [resources.md](resources.md) | Every Azure, Terraform and in-cluster resource the setup creates: what it is and what problem it solves. Plus role assignments and rough costs. |
| [proposal-kubernetes-vs-vm.md](proposal-kubernetes-vs-vm.md) | Why the app runs on AKS instead of a single VM: what each option looks like, what AKS adds, what it costs, and when a VM is the better choice. |

Suggested order: skim the architecture diagram, then read the concepts page, then run its checklist against the cluster.

## Sources

The pages were generated with [Archify](https://github.com/tt-a1i/archify) from `source/`:

| File | Builds |
|---|---|
| `source/architecture.json` | `architecture.html` |
| `source/network-topology.json` | `network-topology.html` |
| `source/k8s-concepts.archify.md` | `k8s-concepts.html` |

Regenerate from the repo root:

```bash
node <archify>/bin/archify.mjs finalize architecture docs/source/architecture.json docs/architecture.html --quality showcase --json
node <archify>/bin/archify.mjs finalize architecture docs/source/network-topology.json docs/network-topology.html --repo-root . --quality showcase --json
node <archify>/bin/archify.mjs finalize explainer docs/source/k8s-concepts.archify.md docs/k8s-concepts.html --json
```

`architecture.html` and `k8s-concepts.html` describe commit `e941621`; `network-topology.html` describes `0cf899e`, and its source links are pinned there. Update them when the Terraform roots, the Helm chart or the workflow change.
