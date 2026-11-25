resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = "aks-${local.name}"
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Free"

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  # AKS can't disable the OIDC issuer once it is on. Nothing uses it since the secret path was removed.
  oidc_issuer_enabled       = true
  workload_identity_enabled = false
  local_account_disabled    = true

  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = data.azurerm_client_config.current.tenant_id
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.51.0.0/16"
    dns_service_ip      = "10.51.0.10"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }

  # Small system pool, tainted CriticalAddonsOnly so app pods and Traefik
  # land on the workload pool instead.
  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_vm_size
    node_count                   = 1
    only_critical_addons_enabled = true
    vnet_subnet_id               = azurerm_subnet.aks.id
    temporary_name_for_rotation  = "systemtmp"
    tags                         = local.tags

    upgrade_settings {
      max_surge = "1"
    }
  }

  # azurerm 5.x requires this block. "Manual" = classic node pools (no
  # node auto-provisioning / Karpenter); the pools are defined in Terraform.
  node_provisioning_profile {
    mode = "Manual"
  }

  identity {
    type = "SystemAssigned"
  }

  # No Container Insights in v1 (cost).

  tags = local.tags

  lifecycle {
    ignore_changes = [
      # Patch auto-upgrade moves the version; don't fight it on every plan.
      kubernetes_version,
      default_node_pool[0].orchestrator_version,
    ]
  }
}

resource "azurerm_kubernetes_cluster_node_pool" "workload" {
  name                  = "workload"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vm_size               = var.workload_vm_size
  mode                  = "User"
  vnet_subnet_id        = azurerm_subnet.aks.id

  auto_scaling_enabled = true
  min_count            = var.workload_min_count
  max_count            = var.workload_max_count

  node_labels = {
    pool = "workload"
  }

  upgrade_settings {
    max_surge = "1"
  }

  tags = local.tags

  lifecycle {
    ignore_changes = [orchestrator_version, node_count]
  }
}

# --- What the cluster itself needs -------------------------------------------

resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                            = azurerm_container_registry.main.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
  skip_service_principal_aad_check = true
}

# Needed to adopt the gateway PIP (azure_network.tf) and to use snet-aks.
resource "azurerm_role_assignment" "aks_network_contributor" {
  scope                            = azurerm_resource_group.main.id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_kubernetes_cluster.main.identity[0].principal_id
  skip_service_principal_aad_check = true
}

# --- Your access --------------------------------------------------------------
# Local accounts are disabled and subscription Owner grants no Kubernetes rights.
resource "azurerm_role_assignment" "user_aks_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}
