# minijourney docs

Open the HTML files in a browser. They are standalone (no server needed).

| Page | What it shows |
|---|---|
| [architecture.html](architecture.html) | The whole setup on one diagram: request path (Browser → Front Door → LB → Traefik → Service → Pod), the Key Vault secret path, and the deploy path from GitHub Actions. Use the view buttons to step through each path. |
| [k8s-concepts.html](k8s-concepts.html) | Core Kubernetes concepts explained with minijourney's own objects: Pod, Deployment, Service, Namespace, Gateway and HTTPRoute, ServiceAccount and workload identity, SecretProviderClass, RBAC, taints and nodeSelector, Helm releases. Ends with `kubectl` checks you can run. |
| [resources.md](resources.md) | Every Azure, Terraform and in-cluster resource the setup creates: what it is and what problem it solves. Plus role assignments and rough costs. |
| [proposal-kubernetes-vs-vm.md](proposal-kubernetes-vs-vm.md) | Why the app runs on AKS instead of a single VM: what each option looks like, what AKS adds, what it costs, and when a VM is the better choice. |

Suggested order: skim the architecture diagram, then read the concepts page, then run its checklist against the cluster.

## Sources

The pages were generated with [Archify](https://github.com/tt-a1i/archify) from `source/`:

| File | Builds |
|---|---|
| `source/architecture.json` | `architecture.html` |
| `source/k8s-concepts.archify.md` | `k8s-concepts.html` |

Regenerate from the repo root:

```bash
node <archify>/bin/archify.mjs finalize architecture docs/source/architecture.json docs/architecture.html --quality showcase --json
node <archify>/bin/archify.mjs finalize explainer docs/source/k8s-concepts.archify.md docs/k8s-concepts.html --json
```

Both describe commit `e941621`. Update them when the Terraform roots, the Helm chart or the workflow change.
