# Kubernetes Infrastructure, GitOps & Resource Allocation POC

A fully local, production-mirrored Proof of Concept demonstrating clean separation between **infrastructure provisioning (Terraform)**, **platform tooling (Helm)**, **zero-touch workload onboarding (Argo CD ApplicationSets)**, and **resource allocation observability (Prometheus + Grafana)**.

Built on **Kind (Kubernetes in Docker)** so any engineer can spin up the full stack locally in minutes with zero cloud cost, while mapping 1:1 to a multi-environment **GKE** architecture.

---

## Architecture Overview

![Kubernetes Infrastructure, GitOps & Resource Allocation POC Architecture](docs/images/architecture.png)

---

## Why This Architecture Matters (Core Benefits)

In growing Kubernetes and ML inference setups, mixing infrastructure and application deployments inside Terraform—or copy-pasting Helm charts per service—leads to state locks, configuration drift, and runaway cloud costs. This POC solves those problems across four pillars:

* **Zero Terraform State-Lock Collisions:** Terraform manages *only* foundational cluster infrastructure, node pools, namespaces, and hard resource guardrails (`ResourceQuota` / `LimitRange`). Application Helm releases are deliberately kept out of Terraform state.
* **Hard Workload & Platform Isolation:** Monitoring and GitOps controllers run exclusively on a dedicated `pool=platform` node, while workloads are pinned to isolated pools (`pool=workloads`, `pool=vision-v2`). A noisy workload cannot starve observability or cluster control components.
* **Zero-Touch Service Onboarding:** Instead of duplicating Helm charts or Argo CD manifests, all services share **one reusable Helm chart** (`charts/sample-inference`). Adding a new service—even with a custom entrypoint command and dedicated node pool—requires only adding a single `services/<name>/values.yaml` file and pushing to Git.
* **Automated Drift Detection & Self-Healing:** Argo CD continuously reconciles cluster state against Git. Unauthorized manual `kubectl` edits are flagged and automatically reverted.
* **Built-In Resource Guardrails & Visibility:** Terraform enforces namespace-level CPU/Memory caps (`ResourceQuota`) and default container bounds (`LimitRange`), while Prometheus + Grafana expose real-time **Requests vs. Limits vs. Actual Usage** to eliminate over-provisioning.

---

## Architecture & Production GKE Mapping

| Layer | Tool | Local POC Implementation | Production GKE Equivalent |
| :--- | :--- | :--- | :--- |
| **Infrastructure** | Terraform | Provisions Kind cluster (control-plane + labeled worker nodes), namespaces, `ResourceQuota`, and `LimitRange`. | GCP VPC, GKE cluster, separate CPU/GPU `google_container_node_pool` blocks (`for_each`), GCS remote state. |
| **Platform Add-ons** | Helm (OCI) | Installs `kube-prometheus-stack` and `argo-cd` pinned to `pool=platform`. | Same OCI Helm charts, decoupled from Terraform Helm provider. |
| **Workload Delivery** | Reusable Helm Chart + Argo CD `ApplicationSet` | Auto-discovers `services/*/values.yaml` from Git and deploys isolated Deployments & Services. | Reusable OCI Helm charts promoted across `dev`, `stage`, and `prod` via GitOps. |
| **Observability** | Prometheus + Grafana | Tracks cluster capacity, namespace quotas, and pod Requests vs. Actual Usage. | Same stack + **NVIDIA DCGM Exporter** for live GPU utilization and memory metrics. |

---

## Repository Structure

```text
infra-poc-demo/
├── terraform/
│   ├── main.tf                       # Kind cluster, dynamic node pools, namespaces, ResourceQuota & LimitRange
│   └── variables.tf                  # Cluster name, quota ceilings, and workload_pools list
├── platform/
│   ├── prometheus-values.yaml        # Lightweight Prometheus + Grafana config pinned to pool=platform
│   └── argocd-values.yaml            # Argo CD config pinned to pool=platform (insecure mode for local UI)
├── charts/
│   └── sample-inference/             # Single reusable Helm chart shared by all workloads
│       ├── Chart.yaml
│       ├── values.yaml               # Defaults: image, optional command/args, toggleable probe, resources
│       └── templates/
│           ├── deployment.yaml
│           └── service.yaml
├── services/                         # GitOps service registry (1 folder = 1 deployed service)
│   ├── inference-a/
│   │   └── values.yaml               # Standard HTTP service (2 replicas) on pool=workloads
│   └── vision-v2/
│       └── values.yaml               # Custom entrypoint worker (1 replica) on pool=vision-v2
├── argocd/
│   └── applicationset.yaml           # Git Directory Generator auto-syncing all services/*
├── docs/
│   └── images/                       # Dashboard & verification screenshots
└── Taskfile.yml                      # Helper tasks for live demos and teardown
```

---

## Prerequisites

Install the following on Linux, macOS, or **Windows (Docker Desktop + WSL 2)**:

* [Docker](https://docs.docker.com/get-docker/) (Docker Desktop with WSL 2 integration enabled on Windows)
* [Terraform](https://developer.hashicorp.com/terraform/install) (`>= 1.5`)
* [kubectl](https://kubernetes.io/docs/tasks/tools/)
* [Helm](https://helm.sh/docs/intro/install/) (`v3`)
* *(Optional)* [Task](https://taskfile.dev/installation/) for running `Taskfile.yml` shortcuts

---

## Step-by-Step Setup

### 1. Provision Cluster, Node Pools & Resource Guardrails (Terraform)

```bash
cd terraform
terraform init
terraform apply -auto-approve
cd ..
```

Verify all 4 nodes (`control-plane`, `pool=platform`, `pool=workloads`, `pool=vision-v2`) and the namespace quota are active:

```bash
kubectl get nodes --show-labels
kubectl describe quota dev-resource-quota -n workloads-dev
```

> **Note when modifying `workload_pools` locally:** Because Kind recreates the local cluster when node counts change (unlike GKE, which adds node pools in place with zero downtime), apply the cluster resource first so the Kubernetes provider reads the new endpoint before applying namespaces:
> ```bash
> terraform -chdir=terraform apply -target=kind_cluster.default -auto-approve
> terraform -chdir=terraform apply -auto-approve
> ```

---

### 2. Install Platform Layer via Helm (Prometheus, Grafana & Argo CD)

Platform add-ons are installed via OCI registries and pinned to `pool=platform`:

```bash
helm upgrade --install monitoring oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
  --namespace monitoring \
  -f platform/prometheus-values.yaml \
  --timeout 10m --wait

helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd \
  --namespace argocd \
  -f platform/argocd-values.yaml \
  --timeout 10m --wait
```

Verify platform pods are isolated to the `platform` worker node:

```bash
kubectl get pods -n monitoring -o wide
kubectl get pods -n argocd -o wide
```

---

### 3. Enable GitOps Auto-Onboarding (Argo CD ApplicationSet)

Ensure `argocd/applicationset.yaml` points to your Git repository URL in all three `repoURL` fields, then apply it:

```bash
kubectl apply -f argocd/applicationset.yaml
```

Within ~30 seconds, Argo CD discovers `services/inference-a` and `services/vision-v2` and deploys both using the shared `charts/sample-inference` chart:

```bash
kubectl get applications -n argocd
kubectl get pods,svc -n workloads-dev -o wide
```

Check the custom entrypoint logs for `vision-v2`:

```bash
kubectl logs -l app=vision-v2 -n workloads-dev
```

---

## Accessing the Dashboards

Open two terminal windows to port-forward Grafana and Argo CD to `localhost`:

### Grafana (Resource Allocation & Cluster Monitoring)
```bash
kubectl port-forward svc/monitoring-grafana -n monitoring 3000:80
```
* **URL:** `http://localhost:3000`
* **Username:** `admin`
* **Password:** `admin`
* **Recommended Dashboards:**
  * **Kubernetes / Compute Resources / Namespace (Pods)** → Select `workloads-dev` to inspect CPU/Memory Requests vs. Limits vs. Actual Usage per pod.
  * **Kubernetes / Compute Resources / Node (Pods)** → Verify platform and workload isolation across node pools.

![Grafana Namespace Resource Allocation](docs/images/grafana-resources.png)

### Argo CD (GitOps Sync, Topology & Drift Detection)
```bash
kubectl port-forward svc/argocd-server -n argocd 8080:80
```
* **URL:** `http://localhost:8080`
* **Username:** `admin`
* **Password:** Retrieve the initial secret with:
  ```bash
  kubectl -n argocd get secret argocd-initial-admin-secret \
    -o jsonpath="{.data.password}" | base64 -d && echo
  ```

![Argo CD Auto-Discovered Applications](docs/images/argocd-apps.png)
![Argo CD Resource Tree](docs/images/argocd-tree.png)
![Argo CD Drift from Repo](docs/images/drift-or-quota.png)

---

## Live Demo Playbook

Use these three scenarios when presenting the POC to your team:

### Demo 1: Zero-Touch Onboarding of a New Service
1. Create a new folder `services/my-new-service/values.yaml` overriding `image`, `command`/`args`, `resources`, and `nodeSelector.pool`.
2. Commit and push to `main`.
3. Show Argo CD automatically generating a new Application, Deployment, and Service without modifying any Helm template or Argo CD YAML.

### Demo 2: Automated Drift Detection & Self-Healing
Simulate an unauthorized manual production hotfix while showing the Argo CD UI:
```bash
kubectl scale deployment inference-a -n workloads-dev --replicas=4
kubectl get deployment inference-a -n workloads-dev -w
```
Argo CD flags the change as `OutOfSync` and automatically scales `inference-a` back to `2` replicas to match `services/inference-a/values.yaml` in Git.

### Demo 3: Terraform ResourceQuota Enforcement
Attempt to exceed the `1` CPU request ceiling enforced by Terraform on `workloads-dev` (note: temporarily pause Argo CD `selfHeal` if testing manual `kubectl scale`, or bump `replicaCount: 6` in Git):
```bash
kubectl describe quota dev-resource-quota -n workloads-dev
```
Once requests hit `1000m / 1`, Kubernetes rejects additional pods with `exceeded quota: dev-resource-quota`, preventing any single workload from starving the cluster.

---

## Teardown

Remove the entire local Kind cluster and all resources cleanly:

```bash
terraform -chdir=terraform destroy -auto-approve
```