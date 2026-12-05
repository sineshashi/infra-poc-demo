terraform {
  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "~> 0.4.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.27.0"
    }
  }
}

provider "kind" {}

resource "kind_cluster" "default" {
  name           = var.cluster_name
  wait_for_ready = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
    }

    # Dedicated system/platform node pool (Prometheus, Grafana, Argo CD)
    node {
      role = "worker"
      kubeadm_config_patches = [
        <<-EOT
        kind: JoinConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "pool=platform"
        EOT
      ]
    }

    # Dynamically creates one worker node per entry in var.workload_pools
    dynamic "node" {
      for_each = toset(var.workload_pools)
      content {
        role = "worker"
        kubeadm_config_patches = [
          <<-EOT
          kind: JoinConfiguration
          nodeRegistration:
            kubeletExtraArgs:
              node-labels: "pool=${node.value}"
          EOT
        ]
      }
    }
  }
}

provider "kubernetes" {
  host                   = kind_cluster.default.endpoint
  client_certificate     = kind_cluster.default.client_certificate
  client_key             = kind_cluster.default.client_key
  cluster_ca_certificate = kind_cluster.default.cluster_ca_certificate
}

# Create isolated namespaces
resource "kubernetes_namespace" "workloads_dev" {
  metadata {
    name = "workloads-dev"
    labels = {
      env = "dev"
    }
  }
}

resource "kubernetes_namespace" "monitoring" {
  metadata {
    name = "monitoring"
  }
}

resource "kubernetes_namespace" "argocd" {
  metadata {
    name = "argocd"
  }
}

# Enforce Resource Allocation ceiling for the dev namespace
resource "kubernetes_resource_quota" "dev_quota" {
  metadata {
    name      = "dev-resource-quota"
    namespace = kubernetes_namespace.workloads_dev.metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"    = "1"
      "requests.memory" = "1Gi"
      "limits.cpu"      = var.dev_cpu_limit
      "limits.memory"   = var.dev_memory_limit
      "pods"            = "10"
    }
  }
}

# Enforce default requests/limits if a pod omits them
resource "kubernetes_limit_range" "dev_limits" {
  metadata {
    name      = "dev-default-limits"
    namespace = kubernetes_namespace.workloads_dev.metadata[0].name
  }
  spec {
    limit {
      type = "Container"
      default = {
        cpu    = "200m"
        memory = "256Mi"
      }
      default_request = {
        cpu    = "100m"
        memory = "128Mi"
      }
    }
  }
}