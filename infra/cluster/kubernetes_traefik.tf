resource "kubernetes_namespace_v1" "traefik" {
  metadata {
    name = "traefik"
  }
}

locals {
  # One replica, exposed on a public IP that only Front Door may reach.
  traefik_values = {
    deployment = {
      replicas = 1
    }

    providers = {
      kubernetesIngress = { enabled = false }
      kubernetesGateway = { enabled = true }
    }

    # Creates Gateway "traefik-gateway" (namespace traefik) with listener "web".
    gateway = {
      enabled = true
      listeners = {
        web = {
          namespacePolicy = { from = "All" }
        }
      }
    }

    ports = {
      websecure = {
        expose = { default = false } # TLS ends at Front Door
      }
    }

    service = {
      type = "LoadBalancer"
      annotations = {
        # AKS creates the public IP in its MC_ group with this label; Front Door's origin is that FQDN.
        "service.beta.kubernetes.io/azure-dns-label-name" = local.azure.gateway_dns_label
        # Replaces the default allow-Internet NSG rule: only Front Door may connect.
        "service.beta.kubernetes.io/azure-allowed-service-tags" = "AzureFrontDoor.Backend"
      }
    }

    nodeSelector = {
      pool = "workload"
    }

    resources = {
      requests = { cpu = "100m", memory = "128Mi" }
      limits   = { cpu = "500m", memory = "256Mi" }
    }
  }
}

resource "helm_release" "traefik" {
  name       = "traefik"
  namespace  = kubernetes_namespace_v1.traefik.metadata[0].name
  repository = "https://traefik.github.io/charts"
  chart      = "traefik"
  version    = var.traefik_chart_version
  values     = [yamlencode(local.traefik_values)]

  upgrade_install = true
  atomic          = true
  wait            = true # also waits for the LoadBalancer to get the PIP
  timeout         = 600

  depends_on = [kubernetes_manifest.gateway_api]
}
