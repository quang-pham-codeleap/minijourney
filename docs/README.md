# minijourney docs

Open the HTML files in `diagrams/` in a browser. They are standalone (no server needed). `plans/` holds the design and handoff plans, and the Markdown files next to this one are the written guides.

| Page | What it shows |
|---|---|
| [diagrams/architecture.html](diagrams/architecture.html) | The whole setup on one diagram: request path (Browser → Front Door → LB → node → Traefik → Pod; the Services only give Traefik the Pod IPs), the deploy path from GitHub Actions, and what Terraform applies from your laptop. Click a box to highlight what it connects to. |
| [diagrams/network-topology.html](diagrams/network-topology.html) | The same setup seen by a network admin: zones (Internet, Front Door edge, public Azure endpoints, westeurope, VNet, pod overlay), every address range, the protocol and port of each hop, the four filter points, egress destinations, the management plane, and what is not in place yet. |
| [diagrams/k8s-concepts.html](diagrams/k8s-concepts.html) | Core Kubernetes concepts explained with minijourney's own objects: Pod, Deployment, Service, Namespace, Gateway and HTTPRoute, ServiceAccount, RBAC, taints and nodeSelector, Helm releases. Ends with `kubectl` checks you can run. |
| [resources.md](resources.md) | Every Azure, Terraform and in-cluster resource the setup creates: what it is and what problem it solves. Plus role assignments and rough costs. |
| [plans/PLAN.md](plans/PLAN.md) | The original design and handoff: guardrails, target architecture, repository layout, phases, acceptance criteria and costs. Phase text is history. |
| [plans/PLAN-cut-secret-path.md](plans/PLAN-cut-secret-path.md) | The handoff for removing the Key Vault secret path (done 2026-11-26): what was removed, the order of the live rollout, and how to roll back. |
| [proposal-kubernetes-vs-vm.md](proposal-kubernetes-vs-vm.md) | Why the app runs on AKS instead of a single VM: what each option looks like, what AKS adds, what it costs, and when a VM is the better choice. |

Suggested order: skim the architecture diagram, then read the concepts page, then run its checklist against the cluster.

## Sources

The pages were generated with [Archify](https://github.com/tt-a1i/archify) from `diagrams/source/`:

| File | Builds |
|---|---|
| `diagrams/source/architecture.json` | `diagrams/architecture.html` |
| `diagrams/source/network-topology.json` | `diagrams/network-topology.html` |
| `diagrams/source/k8s-concepts.archify.md` | `diagrams/k8s-concepts.html` |

Regenerate from the repo root:

```bash
node <archify>/bin/archify.mjs finalize architecture docs/diagrams/source/architecture.json docs/diagrams/architecture.html --quality showcase --json
node <archify>/bin/archify.mjs finalize architecture docs/diagrams/source/network-topology.json docs/diagrams/network-topology.html --repo-root . --quality showcase --json
node <archify>/bin/archify.mjs finalize explainer docs/diagrams/source/k8s-concepts.archify.md docs/diagrams/k8s-concepts.html --json
```

All three pages describe commit `4a2dbc1`, and the source links in `diagrams/network-topology.html` are pinned there. Update them when the Terraform roots, the Helm chart or the workflow change.
