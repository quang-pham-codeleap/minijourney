# Gateway API CRDs (standard channel). Traefik >= v38 charts expect them to be
# installed separately. The bundle also contains the upstream
# "safe-upgrades" ValidatingAdmissionPolicy and its binding.
data "http" "gateway_api_crds" {
  url = "https://github.com/kubernetes-sigs/gateway-api/releases/download/${var.gateway_api_version}/standard-install.yaml"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Could not download Gateway API ${var.gateway_api_version} CRDs."
    }
  }
}

locals {
  gateway_api_manifests = {
    for m in provider::kubernetes::manifest_decode_multi(data.http.gateway_api_crds.response_body) :
    "${m.kind}/${m.metadata.name}" => m
  }
}

resource "kubernetes_manifest" "gateway_api" {
  for_each = local.gateway_api_manifests
  manifest = each.value

  field_manager {
    force_conflicts = true
  }
}
