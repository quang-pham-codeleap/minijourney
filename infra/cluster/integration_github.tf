# The part of CI's access that Azure RBAC cannot express. Azure RBAC for Kubernetes has no data
# actions for these CRDs, so the GitHub deploy identity gets them via plain Kubernetes RBAC, scoped
# to the app namespace only. Its Azure grants are in infra/azure/integration_github.tf.
# (Pattern from JTL core-infra: kubernetes_gateway.tf / modules/service.)

resource "kubernetes_cluster_role_v1" "httproute_writer" {
  metadata {
    name = "httproute-writer"
  }

  rule {
    api_groups = ["gateway.networking.k8s.io"]
    resources  = ["httproutes"]
    verbs      = ["*"]
  }
}

resource "kubernetes_cluster_role_v1" "secretproviderclass_writer" {
  metadata {
    name = "secretproviderclass-writer"
  }

  rule {
    api_groups = ["secrets-store.csi.x-k8s.io"]
    resources  = ["secretproviderclasses"]
    verbs      = ["*"]
  }
}

locals {
  crd_writer_roles = {
    httproute-writer           = kubernetes_cluster_role_v1.httproute_writer.metadata[0].name
    secretproviderclass-writer = kubernetes_cluster_role_v1.secretproviderclass_writer.metadata[0].name
  }
}

resource "kubernetes_role_binding_v1" "github_crd_writers" {
  for_each = local.crd_writer_roles

  metadata {
    name      = "github-deploy-${each.key}"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = each.value
  }

  # Entra ID managed identities appear in Kubernetes under their object id.
  subject {
    api_group = "rbac.authorization.k8s.io"
    kind      = "User"
    name      = local.azure.github_identity_principal_id
  }
}
