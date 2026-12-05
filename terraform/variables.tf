variable "cluster_name" {
  type    = string
  default = "poc-demo-cluster"
}

variable "dev_cpu_limit" {
  type    = string
  default = "2"
}

variable "dev_memory_limit" {
  type    = string
  default = "2Gi"
}

variable "workload_pools" {
  type    = list(string)
  default = ["workloads", "vision-v2"]
}