resource "azurerm_kubernetes_cluster" "main" {
  name                = "aks-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = "aks-${local.name}"
  kubernetes_version  = var.kubernetes_version
  sku_tier            = "Free"

  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  local_account_disabled = true

  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = data.azurerm_client_config.current.tenant_id
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.51.0.0/16"
    dns_service_ip      = "10.51.0.10"
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }

  # One pool runs both AKS's add-ons and the app.
  default_node_pool {
    name                        = "system"
    vm_size                     = var.node_vm_size
    auto_scaling_enabled        = true
    min_count                   = var.node_min_count
    max_count                   = var.node_max_count
    temporary_name_for_rotation = "systemtmp"
    tags                        = local.tags

    upgrade_settings {
      max_surge = "1"
    }
  }

  # azurerm 5.x requires this block. "Manual" = classic node pools (no
  # node auto-provisioning / Karpenter); the pool is defined in Terraform.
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
      # The autoscaler owns the node count.
      default_node_pool[0].node_count,
    ]
  }
}

# --- What the cluster itself needs -------------------------------------------

resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                            = azurerm_container_registry.main.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
  skip_service_principal_aad_check = true
}

# --- Your access --------------------------------------------------------------
# Local accounts are disabled and subscription Owner grants no Kubernetes rights.
resource "azurerm_role_assignment" "user_aks_cluster_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}
