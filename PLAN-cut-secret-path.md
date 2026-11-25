# Handoff: remove the secret path (Key Vault, CSI driver, server workload identity)

For an implementing agent. Written 2026-11-26. Read [PLAN.md](PLAN.md) section 0 (guardrails) before starting.

## Why

The project is being presented in a System and Network Administration course. Networking stays at the core, and Kubernetes is the hands-on learning goal. The secret path (getting `demo-secret` from Key Vault into the server pod) has nothing to do with networking, so it goes. Everything else stays as it is: Front Door, both node pools, Traefik and Gateway API, the HTTPRoute header match, and the GitHub OIDC deploy.

## What the secret path is today

| Layer | Pieces |
|---|---|
| `infra/azure` | `module.key_vault` (vault, random suffix, your Secrets Officer grant, `time_sleep`), `module.server_identity` (identity `id-minij-server-dev`, federated credential, Key Vault Secrets User grant), `random_password.demo_secret`, `azurerm_key_vault_secret.demo`, and on the cluster `key_vault_secrets_provider {}` and `workload_identity_enabled = true` |
| `infra/cluster` | the `azure.workload.identity/client-id` annotation on ServiceAccount `server`, and ClusterRole `secretproviderclass-writer` with its RoleBinding for the GitHub identity |
| Helm chart | `templates/secretproviderclass.yaml`; in `server-deployment.yaml` the workload identity label, the checksum annotation, `SECRETS_DIR`, the CSI volume and its mount; `keyVault` and `server.workloadIdentityClientId` in `values.yaml` |
| App | `/api/secret-check` in `server/src/app.ts`, `secretsDir` in `server/src/server.ts`, two tests, and the "Key Vault secret mount" card in `client/src/App.tsx` |
| CI and scripts | three `--set` lines in `deploy-local.sh` and in the workflow; GitHub variables `KEY_VAULT_NAME` and `SERVER_IDENTITY_CLIENT_ID`; smoke check 3; wording in `destroy.sh` |
| Docs | README, PLAN.md, `docs/resources.md`, the three `docs/source/*` files and their HTML, the proposal |

## Decisions (already made, don't revisit)

1. **Keep ServiceAccount `server`**, as a plain ServiceAccount with no annotation, and keep `automountServiceAccountToken: false` on the pod. One ServiceAccount per workload is still good practice, and the chart references it. Keep `local.server_service_account` and its outputs.
2. **Keep `oidc_issuer_enabled = true`.** AKS can't turn the OIDC issuer off once it's on. Add a comment saying nothing uses it any more.
3. **Set `workload_identity_enabled = false`** and remove `key_vault_secrets_provider {}`. Nothing else uses the webhook or the CSI add-on.
4. **Keep `infra/modules/atoms/workload-identity`.** The GitHub identity uses it. Delete `infra/modules/atoms/key-vault`.
5. **Keep `tenant_id`** as an output and the `AZURE_TENANT_ID` GitHub variable: the CI login uses them.
6. **Until the apply is done, leave these in place:** the `random` and `time` providers in `infra/azure/main.tf`, their mocks in `tests/guards.tftest.hcl`, and the `key_vault` block in `provider_azurerm.tf`. Terraform needs `random` and `time` to destroy resources that are still in state. The `key_vault` features block makes the destroy soft-delete the vault instead of purging it, which is azurerm's default. Phase 4 removes all three.
7. **Keep the acceptance-criteria numbers.** Mark criterion 3 in PLAN.md as removed, and keep the numbers in `smoke.sh` (1, 2, 4, 5, 7) as they are.
8. **Out of scope:** Front Door, node pools, Traefik, the HTTPRoute, the workflow's login and build steps, and any other cleanup you notice. Mention anything you notice in your report instead.

## Phase 0: preconditions

1. **Branch.** `docs/local-terraform-destroy` is 2 commits ahead of `main` and has uncommitted docs work (`docs/README.md`, `docs/network-topology.html`, `docs/source/network-topology.json`). Ask the user to commit it, or ask whether you should. Then create `chore/cut-secret-path` from that branch. Don't branch from `main`: it lacks `destroy.sh` and the network-topology doc.
2. **Azure login.** Export `AZURE_CONFIG_DIR` for the Playground profile. The user's Claude memory has the path (`azure-profile-dir`); ask if you don't see it. `az account show` must say Playground / CODE LEAP AG.
3. **Stack state.** Run `az group exists -n rg-minij-dev`.
   - `false`: the stack is paused. Do Phases 1, 2, 4 and 5, skip Phase 3, and tell the user. The next recreate won't create these resources.
   - `true`: run `az aks show -g rg-minij-dev -n aks-minij-dev --query powerState.code -o tsv`. If it says `Stopped`, ask the user before running `az aks start`.
4. **Cluster access:** `az aks get-credentials -g rg-minij-dev -n aks-minij-dev --overwrite-existing && kubelogin convert-kubeconfig -l azurecli`.
5. **Baseline:** run `infra/scripts/smoke.sh` and keep the output for your report.

## Phase 1: code changes

### App

- `server/src/app.ts`: remove `secretsDir` from `AppConfig`, remove the `/api/secret-check` route and its comment, and remove the `readFile` and `join` imports if nothing else uses them.
- `server/src/server.ts`: remove the `secretsDir` line.
- `server/test/app.test.ts`: remove the two `/api/secret-check` tests and `secretsDir: dir` from every `buildApp` call. Then remove the temp dir (`before`/`after`, `dir`) and any imports that become unused.
- `client/src/App.tsx`: remove `<Card title="Key Vault secret mount" ... />`.

### Helm chart `deploy/helm/app`

- Delete `templates/secretproviderclass.yaml`.
- `templates/server-deployment.yaml`:
  - remove the `azure.workload.identity/use` label and its comment
  - remove the whole `annotations:` block (it only holds the SecretProviderClass checksum)
  - remove the `SECRETS_DIR` env entry, `volumeMounts` and `volumes`
  - keep `serviceAccountName` and `automountServiceAccountToken: false`
- `values.yaml`: remove `server.workloadIdentityClientId` and the whole `keyVault` block. Change the `serviceAccountName` comment to `# created by infra/cluster`.
- `Chart.yaml`: bump `version` to `0.2.0`.

### Deploy scripts and CI

- `deploy/deploy-local.sh`: remove the three `--set` lines for `server.workloadIdentityClientId`, `keyVault.name` and `keyVault.tenantId`.
- `.github/workflows/deploy.yaml`:
  - remove the env entries `KEY_VAULT_NAME`, `SERVER_IDENTITY_CLIENT_ID` and `AZURE_TENANT_ID`. The login step reads `vars.AZURE_TENANT_ID` directly; leave it alone.
  - remove the same three `--set` lines from the Helm step
- `infra/scripts/set-github-vars.sh`: remove `KEY_VAULT_NAME=...` and `SERVER_IDENTITY_CLIENT_ID=...` from `mapping`.
- `infra/scripts/smoke.sh`: remove check 3 (`/api/secret-check`). Don't renumber the others.
- `infra/scripts/destroy.sh`: in the header comment, change "the cluster-admin and Key Vault grants" to "the cluster-admin grant". In the prompt, remove "vault, ".

### Terraform `infra/cluster`

- `integration_server.tf`: remove the `annotations` block and the comment about the pod label. The header comment becomes: the server pod's own ServiceAccount, with no Azure identity.
- `integration_github.tf`: remove `kubernetes_cluster_role_v1.secretproviderclass_writer` and its entry in `local.crd_writer_roles`. Change the header comment so it talks about HTTPRoutes only.

### Terraform `infra/azure`

- Delete `azure_key_vault.tf`.
- Delete `integration_server.tf`. Everything in it is the secret path.
- `azure_aks.tf`:
  - remove the `key_vault_secrets_provider` block
  - set `workload_identity_enabled = false`
  - above `oidc_issuer_enabled`, add: `# AKS can't disable the OIDC issuer once it is on. Nothing uses it since the secret path was removed.`
- `outputs.tf`: remove `server_identity_client_id` and `key_vault_name`.
- `local.tf`: rewrite the comment above `app_namespace`. These names are now used by the deploy identity's namespace-scoped grant and by `infra/cluster`; there is no federated credential any more.
- Delete the directory `infra/modules/atoms/key-vault/`.
- Don't touch `main.tf`, `provider_azurerm.tf` or `tests/guards.tftest.hcl` yet (decision 6).

## Phase 2: offline checks, then commit

1. `infra/scripts/verify.sh` passes.
2. `cd server && npm ci && npm test && npm run build` passes.
3. `cd client && npm ci && npm run build` passes.
4. `helm lint deploy/helm/app` passes. Also render the chart:

   ```bash
   helm template app deploy/helm/app -f deploy/helm/app/values/dev.yaml \
     --set image.registry=x --set server.image.tag=t --set client.image.tag=t --set frontDoorId=x
   ```

   The output must contain no `SecretProviderClass`, no `csi:` and no `azure.workload.identity`.
5. This must print nothing outside `PLAN.md`, this file, `docs/` and `infra/azure/provider_azurerm.tf` (docs come in Phase 5):

   ```bash
   git grep -n -iE "key.?vault|secretprovider|secret-check|demo.secret|SECRETS_DIR|secrets-store|id-minij-server|server_identity|azure\.workload\.identity"
   ```

6. Commit: `refactor: remove the Key Vault secret path`. Commit before Phase 3, because `deploy-local.sh` tags images with the commit SHA.

## Phase 3: live rollout (skip if the stack is paused)

**The order matters: Helm first, then `infra/cluster`, then `infra/azure`.**
- If the CSI add-on goes first, a server pod that restarts can't mount its volume.
- If the ClusterRole goes first, the next Helm deploy can't delete the SecretProviderClass, and `--atomic` rolls it back.

**Show the user each plan summary and get a yes before every apply.** These applies destroy resources.

Until the PR is merged, a deploy from `main` uses the old chart and will fail once the add-on is gone. Tell the user not to push to `main` or run the workflow until then.

### 3.1 Deploy the app from the branch

```bash
deploy/deploy-local.sh
```

Check:
- `kubectl -n app get secretproviderclass` → `No resources found`.
- `kubectl -n app get deploy app-server -o jsonpath='{.spec.template.spec.volumes}'` → empty.
- Pods are `Running` and ready.
- `https://<frontdoor host>/api/hello` returns 200 with the new SHA, and `/api/secret-check` returns 404.

### 3.2 `infra/cluster`

```bash
terraform -chdir=infra/cluster plan -out=cluster.tfplan
```

Expected: 0 to add, 1 to change (ServiceAccount `server` loses its annotation), 2 to destroy (ClusterRole `secretproviderclass-writer` and RoleBinding `github-deploy-secretproviderclass-writer`). Anything else: stop and report.

After the user agrees: `terraform -chdir=infra/cluster apply cluster.tfplan`.

### 3.3 `infra/azure`

```bash
terraform -chdir=infra/azure plan -var-file=vars/dev.tfvars -out=azure.tfplan
```

Expected:
- 0 to add.
- 1 to change: `azurerm_kubernetes_cluster.main`, in place.
- 9 to destroy:
  - `module.key_vault`: `random_string.suffix`, `azurerm_key_vault.default`, `azurerm_role_assignment.admin`, `time_sleep.rbac_propagation`
  - `module.server_identity`: the identity, the federated credential, `azurerm_role_assignment.default["kv_secrets_user"]`
  - `random_password.demo_secret` and `azurerm_key_vault_secret.demo`
- 2 outputs removed.

If the plan wants to **replace** the cluster, or touches anything else, stop and report.

After the user agrees: `terraform -chdir=infra/azure apply azure.tfplan`. The cluster update takes several minutes. The vault is soft-deleted for 7 days, not purged.

### 3.4 Verify

1. Both should print `false` or nothing:

   ```bash
   az aks show -g rg-minij-dev -n aks-minij-dev \
     --query "{kv: addonProfiles.azureKeyvaultSecretsProvider.enabled, wi: securityProfile.workloadIdentity.enabled}"
   ```

2. `az keyvault list -g rg-minij-dev -o tsv` → empty.
3. `az identity list -g rg-minij-dev --query "[].name" -o tsv` → only `id-minij-github-dev`.
4. After a few minutes, `kubectl -n kube-system get pods | grep -iE "secrets-store|wi-webhook"` → nothing.
5. `kubectl -n app rollout restart deploy/app-server && kubectl -n app rollout status deploy/app-server` succeeds. This proves the pod starts without the add-on.
6. `infra/scripts/smoke.sh`: every remaining check passes. Compare with the baseline from Phase 0.

### 3.5 GitHub variables

Ask the user first, then remove the two stale variables:

```bash
gh variable delete KEY_VAULT_NAME --env dev -R quang-pham-codeleap/minijourney
gh variable delete SERVER_IDENTITY_CLIENT_ID --env dev -R quang-pham-codeleap/minijourney
```

## Phase 4: drop leftovers (after Phase 3, or straight away if the stack is paused)

- `infra/azure/main.tf`: remove `random` and `time` from `required_providers`.
- `infra/azure/provider_azurerm.tf`: remove the `key_vault` features block. Change the data-source comment to "Whoever runs Terraform: the tenant, and the principal that gets admin grants."
- `infra/azure/tests/guards.tftest.hcl`: remove `mock_provider "random" {}` and `mock_provider "time" {}`.
- Run `terraform -chdir=infra/azure init -backend-config=../backends/dev.json`. Check that `.terraform.lock.hcl` no longer lists `hashicorp/random` or `hashicorp/time`. If it still does, delete those two blocks and run `init` again.
- If the stack is running: `terraform -chdir=infra/azure plan -var-file=vars/dev.tfvars` must say **No changes**.
- `infra/scripts/verify.sh` passes.
- Commit: `chore(infra): drop providers left over from the vault`.

## Phase 5: docs

Load the `archify` skill before editing anything under `docs/source/`. The CLI is at `~/.claude/skills/archify/bin/archify.mjs`, and the three regenerate commands are in `docs/README.md`.

- **`README.md`:**
  - line 3: drop "workload identity" from the pattern list
  - the diagram: `server (Fastify)`
  - the path table: remove Key Vault from `infra/azure`, list only `workload-identity` under `infra/modules/atoms/`, remove "the SecretProviderClass" from the chart row
  - "Infra layout": `infra/azure` now has only `integration_github.tf`, and `infra/cluster/integration_server.tf` holds the plain ServiceAccount
  - "you have `kubectl` and can write secrets" becomes "you have `kubectl`"
  - remove the Key Vault soft-delete paragraph under "Delete"
  - in the stale-variables bullet, drop the vault name, and say "the GitHub identity's client id" instead of "the identity client ids"
  - "Security notes": remove the `demo-secret` bullet, and say "Kubernetes RBAC for HTTPRoutes" only
- **`PLAN.md`:**
  - add a dated line under "Status at handoff": the secret path was removed on 2026-11-26 (link this file)
  - in section 2's diagram, remove the `SA "server" (workload identity) ──CSI──> Key Vault` line
  - strike through acceptance criterion 3 and mark it "(removed 2026-11-26)"
  - leave the phase descriptions alone; they are history
- **`docs/resources.md`:**
  - remove: "Pod start: how the server gets its secret"; the Key Vault add-on identity (Part 3); the "workload identity" and "Key Vault secrets provider" features (Part 4); the server identity and its federated credential (Part 5); Key Vault Secrets User and Key Vault Secrets Officer (Part 6); all of Part 7
  - keep the OIDC issuer feature, and note that it stays on only because AKS can't disable it
  - fix the contents list and any cost lines
- **`docs/source/k8s-concepts.archify.md`:** keep ServiceAccount (plain, token not mounted); remove workload identity, the SecretProviderClass section and the secret checks in the `kubectl` checklist.
- **`docs/source/architecture.json`:** remove the Key Vault secret-path view and its nodes and edges.
- **`docs/source/network-topology.json`:** remove Key Vault egress and every other secret-path mention.
- **`docs/proposal-kubernetes-vs-vm.md`:** it's a dated decision record, so don't rewrite sections 4.3 or 4.4. Under the Status line, add: `Update 2026-11-26: the Key Vault secret path (sections 4.3 and 4.4) was removed to keep the project focused on networking. See ../PLAN-cut-secret-path.md.`
- **`docs/README.md`:** remove "the Key Vault secret path" from the architecture row. Regenerate all three HTML pages, then update the "describe commit" line to the current HEAD.
- Rerun the `git grep` from Phase 2. Hits may remain only in PLAN.md's phase text, the proposal's sections 4.3/4.4 and this file.
- Commit: `docs: remove the secret path`.

## Done when

- Acceptance criteria 1, 2 and 4–9 from PLAN.md section 6 hold, and `smoke.sh` passes. Criterion 6 is checked by CI after the merge.
- `rg-minij-dev` has no vault and no server identity, and the add-on and workload identity are off.
- `/api/secret-check` returns 404.
- The three commits are on `chore/cut-secret-path`. Push and open a PR only if the user asks. Never merge.

Report to the user: the two plan summaries, the smoke output before and after, and anything you skipped or found unexpected.

## If something goes wrong

- **`Forbidden` right after an apply:** role assignments are still propagating. Wait 1–5 minutes and retry.
- **`terraform apply` fails while the cluster is being updated:** wait until `az aks show -g rg-minij-dev -n aks-minij-dev --query provisioningState -o tsv` says `Succeeded`, then plan and apply again.
- **To roll back:** `git revert` the commits. Then apply `infra/azure` (this creates a new vault with a new suffix, the identity, the secret and the add-on), apply `infra/cluster`, and run `deploy/deploy-local.sh` and `infra/scripts/set-github-vars.sh`. That is the same path as a recreate in README "Pause".
- **Never** run `terraform destroy` or `infra/scripts/destroy.sh` for this task.
