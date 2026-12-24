# Recreate of the dev stack, 2026-11-26

The dev stack, including the Terraform state storage, was deleted on 2026-11-24. On 2026-11-26 it was rebuilt from the repository, following the README's "First-time setup" steps:

| Step | What it does |
|---|---|
| 0 | `bootstrap.sh`: state storage |
| 1 | `infra/azure`: Azure resources |
| 2 | Cluster credentials |
| 3 | `infra/cluster`: in-cluster platform |
| 4 | App deploy |
| 5 | GitHub variables |
| 6 | Smoke test |

Steps 0 and 1 were run by hand and not recorded. Azure's Activity Log is the evidence for them. Steps 1 (re-checked) to 6 were recorded with `script(1)`. They took three attempts: the first two stopped on network errors between the laptop and Azure.

All times are local (+07). The raw Activity Log JSON is in UTC (+07 = UTC + 7 h).

## Show them in this order

| # | File | Time (+07) | What it shows | Lines to point at |
|---|---|---|---|---|
| 1 | `01-step-0-state-storage.azure-activity.txt` | 11:17–11:18 | `bootstrap.sh` created the state storage `stminijtfstate`, turned on blob versioning, and gave the signed-in user blob access. | All rows |
| 2 | `02-step-1-azure-resources.azure-activity.txt` | 11:22–11:34 | `terraform apply` of `infra/azure`. See the list below the table. | Rows up to 11:34. The later rows show up again in file 5. |
| 3 | `03-attempt-1-traefik-timeout.txt` | 12:05–12:11 | Attempt 1. Azure matches the code and both nodes are `Ready`. 18 of the 19 in-cluster resources were created. The Traefik Helm install then failed after 2.5 min: Helm could not download the cluster's API schema ("Please retry"). | 52, 94–95, 596, 666–668 |
| 4 | `04-attempt-2-state-lock-reset.txt` | 12:15–12:18 | Attempt 2. The connection to the state storage was reset while Terraform was taking the state lock. | 126 |
| 5 | `05-attempt-3-success.txt` | 12:19–13:17 | Attempt 3, the complete successful run. See the list below the table. | See below |
| 6 | `06-aks-network.azure-activity.txt` | 11:23–12:23 | Azure's own record of the network that AKS manages: the load balancer `kubernetes`, the NSG, and the node scale sets. The last two rows (12:23) are the load balancer rule and NSG rule added when Traefik's Service took the gateway IP. They match file 5, line 259. | Last 2 rows |

The `terraform apply` in file 2 created:

- the VNet and subnet;
- the gateway public IP;
- the container registry (ACR);
- Front Door with its origin, route and WAF;
- the GitHub OIDC identity;
- AKS and its workload pool;
- the role assignments.

It was not recorded in a terminal, so this table is Azure's own record of it.

What to point at in file 5:

| Lines | What they show |
|---|---|
| 52 | Azure resources match the code |
| 94–95 | Both nodes `Ready` |
| 227–247 | Traefik planned and installed |
| 259 | Traefik's Service has external IP `40.113.98.203` |
| 263 | The Gateway is `PROGRAMMED True` |
| 563, 764 | Both image builds succeeded |
| 771 | Helm reports `deployed` |
| 792 | GitHub variables set |
| 820–833 | Smoke test: 8 of 8 checks pass |

If time is short, show only these three:

1. File 5, the smoke test at the end.
2. File 6, its last two rows.
3. File 2, its first 26 rows.

## What happened outside the logs

- **11:56, a run that did nothing.** The first unattended run stopped at `git log`, waiting for its pager. No step ran, and its log was deleted. The runner now sets `PAGER=cat`.
- **About 12:19, a stuck state lock was cleared.** Attempt 2 had taken the Azure Storage lease (the lock) on `cluster.tfstate`. Its connection reset before it could save the lock details, so `terraform force-unlock` had no lock ID to work with. Instead the lease was broken directly:

  ```bash
  az storage blob lease break --account-name stminijtfstate -c tfstate -b cluster.tfstate --auth-mode login --lease-break-period 0
  ```

  The state file was 9,868,634 bytes both before and after. Nothing else was using it.
- **12:26–13:14, a stalled build-log stream (file 5, step 4).** ACR finished the client build `cb2` at 12:26:46, in 33 s. The `az acr build` command lost its log stream at line 569 ("Waiting for an agent...") and only resumed around 13:14. The run carried on by itself after that.

## Files

| Path | What it is |
|---|---|
| `raw/deploy-*.log` | The unmodified `script(1)` recordings. View them with `less -R`. They are gitignored, because the repo ignores `*.log`. |
| `raw/azure-activity-*.json` | The full Activity Log export for the three resource groups, in UTC. It contains the caller's public IP address and name, so check it before sharing. |
| `0[3-5]-*.txt` | Cleaned copies of the recordings, made by `scripts/clean-log.pl`. Only terminal control codes and the `gh` spinner were removed. In file 03, the bodies of 10 Gateway API CRD schemas (about 47,000 lines of Terraform plan text) were also shortened to one line each. A check confirmed that every other line of each raw recording appears unchanged in its cleaned copy. |
| `0[126]-*.azure-activity.txt` | Tables built from the JSON: succeeded events only, in time order, with Azure Policy audit events left out. |
| `scripts/run-steps-2-6.sh` | The script recorded in files 3–5. Each run was started with `script -q <log> bash run-steps-2-6.sh`. |

The logs contain the subscription ID and the operator's email address.
