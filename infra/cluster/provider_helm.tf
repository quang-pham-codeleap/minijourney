# Same cluster and credentials as provider_kubernetes.tf.
provider "helm" {
  kubernetes = {
    host                   = local.kube_host
    cluster_ca_certificate = local.kube_ca

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "kubelogin"
      args        = local.kubelogin_args
      env         = local.kubelogin_env
    }
  }
}
