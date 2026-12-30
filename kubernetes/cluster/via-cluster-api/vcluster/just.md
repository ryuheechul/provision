# Cluster API + vCluster Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com) (`just -f just.md <recipe>`) or `make <target>`.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

# Pin to CAPI v1beta1 (v1.10.6) to match cluster-api-provider-vcluster v0.3.0
capi_core_version      := env("CAPI_CORE_VERSION", "v1.11.0")
# Due to default version maybe stale
vcluster_provider_version := env("VCLUSTER_PROVIDER_VERSION", "v0.3.0")
local_port             := env("LOCAL_PORT", "8443")

wl_cluster_name        := env("WL_CLUSTER_NAME", "workload-cluster")
wl_cluster_namespace   := env("WL_CLUSTER_NAMESPACE", "workload-ns")
mgmt_cluster_name      := env("MGMT_CLUSTER_NAME", "mgmt-cluster")
mgmt_cluster_namespace := env("MGMT_CLUSTER_NAMESPACE", "mgmt-ns")
mgmt_kubeconfig        := env("MGMT_KUBECONFIG", "mgmt-kubeconfig.yaml")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list

# Internal helper: port-forwards to mgmt-cluster, writes kubeconfig, runs cmd, and cleans up on exit
_with-mgmt-cluster +cmd:
  #!/usr/bin/env bash
  set -euo pipefail
  kubectl wait --for=condition=Ready pod \
    -l "app=vcluster,release={{mgmt_cluster_name}}" \
    -n "{{mgmt_cluster_namespace}}" --timeout=120s >/dev/null

  kubectl port-forward --address 127.0.0.1,::1 \
    -n "{{mgmt_cluster_namespace}}" "svc/{{mgmt_cluster_name}}" "{{local_port}}:443" >/dev/null 2>&1 &
  PF_PID=$!
  trap 'kill "$PF_PID" 2>/dev/null || true' EXIT

  for i in $(seq 1 50); do
    if (echo >/dev/tcp/127.0.0.1/"{{local_port}}") 2>/dev/null; then
      break
    fi
    if [ "$i" -eq 50 ]; then
      echo "Timed out waiting for port-forward on {{local_port}}" >&2
      exit 1
    fi
    sleep 0.2
  done

  vcluster connect "{{mgmt_cluster_name}}" -n "{{mgmt_cluster_namespace}}" \
    --server="https://127.0.0.1:{{local_port}}" --print > "{{mgmt_kubeconfig}}"

  {{cmd}}
```

## 0. Host Prerequisite: Default StorageClass

vcluster pods request PVCs and stay `Pending` when the host cluster has no default `StorageClass`.
`check-host` fails early (and `create-mgmt`/`create-wl` depend on it) instead of installing host
infrastructure.

```just
# Fail early when the host cluster has no default StorageClass
check-host:
  #!/usr/bin/env bash
  set -euo pipefail
  default_sc="$(kubectl get storageclass -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}{"\n"}{end}' | awk '$2 == "true" { print $1; exit }')"
  if test -z "$default_sc"; then
    echo "host cluster has no default StorageClass; vcluster pods will stay Pending." >&2
    echo "Install one (e.g. Rancher local-path-provisioner) and mark it default, or use a host cluster that has one." >&2
    exit 1
  fi
  echo "host cluster default StorageClass: $default_sc"
```

## 1. Create Management & Workload Clusters

Create the management vCluster on the host cluster (e.g. [`kind`](../../kind) or a standalone [`vcluster`](../../vcluster)), initialize Cluster API (`clusterctl`), and generate the initial workload cluster manifests:

```just
# Create mgmt-cluster in its own namespace
create-mgmt: check-host
  vcluster create "{{mgmt_cluster_name}}" --namespace "{{mgmt_cluster_namespace}}" --connect=false

# Initialize or upgrade Cluster API on the host cluster and wait for webhooks
init-host-clusterctl:
  #!/usr/bin/env bash
  set -euo pipefail
  if kubectl get provider infrastructure-vcluster -n capv-system >/dev/null 2>&1; then
    clusterctl upgrade apply \
      --core "capi-system/cluster-api:{{capi_core_version}}" \
      --bootstrap "capi-kubeadm-bootstrap-system/kubeadm:{{capi_core_version}}" \
      --control-plane "capi-kubeadm-control-plane-system/kubeadm:{{capi_core_version}}" \
      --infrastructure "capv-system/vcluster:{{vcluster_provider_version}}"
  else
    clusterctl init \
      --core "cluster-api:{{capi_core_version}}" \
      --bootstrap "kubeadm:{{capi_core_version}}" \
      --control-plane "kubeadm:{{capi_core_version}}" \
      --infrastructure "vcluster:{{vcluster_provider_version}}"
  fi
  kubectl wait --for=condition=Available deployment --all -n capi-system --timeout=120s
  kubectl wait --for=condition=Available deployment --all -n capv-system --timeout=120s

# Create workload cluster resources on the host cluster and wait until provisioned
create-wl: check-host init-host-clusterctl
  #!/usr/bin/env bash
  set -euo pipefail
  kubectl create namespace "{{wl_cluster_namespace}}" || true
  VCLUSTER_YAML="" clusterctl generate cluster "{{wl_cluster_name}}" \
    --infrastructure vcluster \
    --target-namespace "{{wl_cluster_namespace}}" | kubectl apply -f -

  kubectl wait --for=condition=Available \
    "cluster/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --timeout=120s
```


## 2. Install `cert-manager` & Cluster API Operator

Install `cert-manager` and `cluster-api-operator` inside `mgmt-cluster` over a temporary port-forward:

```just
# Add and update required Helm repositories
init-helm:
  helm repo add capi-operator https://kubernetes-sigs.github.io/cluster-api-operator
  helm repo add jetstack https://charts.jetstack.io --force-update
  helm repo update

# Install cert-manager inside mgmt-cluster
install-cert-manager: init-helm
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'helm --kubeconfig="{{mgmt_kubeconfig}}" upgrade --install cert-manager jetstack/cert-manager \
      --namespace cert-manager --create-namespace --set crds.enabled=true'

# Standalone: installs cert-manager + cluster-api-operator (works on fresh or clusterctl-initialized mgmt-cluster)
install-capi: install-cert-manager
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'helm --kubeconfig="{{mgmt_kubeconfig}}" upgrade --install capi-operator capi-operator/cluster-api-operator \
      --create-namespace -n capi-operator-system \
      --set core.cluster-api.version={{capi_core_version}} \
      --set bootstrap.kubeadm.version={{capi_core_version}} \
      --set controlPlane.kubeadm.version={{capi_core_version}} \
      --set infrastructure.vcluster.version={{vcluster_provider_version}} \
      --set configSecret.name="{{env("CREDENTIALS_SECRET_NAME", "")}}" \
      --set configSecret.namespace="{{env("CREDENTIALS_SECRET_NAMESPACE", "")}}" \
      --wait --timeout 180s && \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=condition=Ready coreprovider --all -A --timeout=180s && \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=condition=Ready bootstrapprovider --all -A --timeout=180s && \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=condition=Ready controlplaneprovider --all -A --timeout=180s && \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=condition=Ready infrastructureprovider --all -A --timeout=180s'
```

## 3. Pivot CAPI Objects to Management Cluster

Move the Cluster API resources from your host cluster into `mgmt-cluster`. Because the vcluster infrastructure provider can only manage vclusters in its own management cluster, `move` also removes the orphaned host-side workload vcluster and waits for CAPV inside `mgmt-cluster` to provision the workload vcluster there:

### Move Limitation

`clusterctl move` transfers management ownership of CAPI objects (the `Cluster`, provider CRs, linked secrets and ownerRefs) from one management cluster to another. It does not relocate or serialize the workload cluster's compute, nodes or data. With a typical CAPI provider (e.g. AWS/Azure), the workload infrastructure stays external and the provider in the target management cluster reconciles and later deletes the same infrastructure, so the workload cluster stays alive across the pivot.

CAPV does not satisfy that assumption: it models the workload vcluster as a Helm release created inside the management cluster where CAPV itself runs. Its Helm client uses its own management cluster config, and its delete path only looks for the Helm release secret there. After moving CAPI objects from the host to `mgmt-cluster`, CAPV inside `mgmt-cluster` cannot see or adopt the host-side workload vcluster release. The provider currently only supports hosting vclusters in its own management cluster ([provider README](https://github.com/loft-sh/cluster-api-provider-vcluster#installation-instructions); see also issues [#6](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/6) and [#88](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/88), which have no remote-host-cluster roadmap).

As a result, this runbook's `move` is not a live migration. It re-homes the workload vcluster with a destroy-and-recreate workaround:

- after `clusterctl move`, it uninstalls the host-side workload vcluster release and deletes the host `workload-ns` namespace/PVC;
- it clears the moved `VCluster`'s stale `spec.controlPlaneEndpoint` (the host Service ClusterIP) so CAPV can discover the new mgmt-side Service;
- CAPV inside `mgmt-cluster` provisions a fresh, empty workload vcluster there, and `move` waits for it and the CAPI `Cluster` to be ready.

Consequences:

- Workloads and data deployed in the workload vcluster before `move` are lost; `deploy-nginx` runs after `move`.
- `teardown-wl` works afterwards because the only workload vcluster is inside `mgmt-cluster`, where CAPV owns its Helm release.
- `vcluster list` on the host only shows `mgmt-cluster` after `move`, not `workload-cluster`, because the workload vcluster is nested inside `mgmt-cluster` (use `list-vclusters` to show both levels).
- Moving between two vclusters does not help: they are separate Kubernetes API servers with separate backing storage, so a target vcluster's CAPV still cannot see the workload vcluster inside the source vcluster.

Keeping the workload vcluster alive across the pivot would require CAPV remote-host-cluster support (a provider configured with a kubeconfig to an external host cluster where the vcluster lives) or provider-level adoption of existing Helm releases - neither is implemented.

```just
# Initialize Cluster API inside mgmt-cluster via clusterctl (required before `move`)
init-mgmt-clusterctl:
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'clusterctl init --kubeconfig="{{mgmt_kubeconfig}}" \
      --core "cluster-api:{{capi_core_version}}" \
      --bootstrap "kubeadm:{{capi_core_version}}" \
      --control-plane "kubeadm:{{capi_core_version}}" \
      --infrastructure "vcluster:{{vcluster_provider_version}}"'

# Move CAPI objects from host cluster -> mgmt-cluster and re-home the workload vcluster
move: init-mgmt-clusterctl
  #!/usr/bin/env bash
  set -euo pipefail

  # CAPV inside mgmt-cluster can only manage Helm releases in mgmt-cluster, so the host-side
  # workload vcluster is removed and CAPV in mgmt-cluster provisions a new one inside mgmt-cluster.
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'set -euo pipefail; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" create namespace "{{wl_cluster_namespace}}" || true; \
     clusterctl move --namespace "{{wl_cluster_namespace}}" --to-kubeconfig="{{mgmt_kubeconfig}}"; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=jsonpath="{.metadata.ownerReferences[0].name}"="{{wl_cluster_name}}" \
       "vclusters.infrastructure.cluster.x-k8s.io/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --timeout=60s; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" patch "vclusters.infrastructure.cluster.x-k8s.io/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --type=json \
       -p="[{\"op\":\"add\",\"path\":\"/metadata/ownerReferences/0/controller\",\"value\":true}]"; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" patch "vclusters.infrastructure.cluster.x-k8s.io/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --type=merge \
       -p="{\"spec\":{\"controlPlaneEndpoint\":null}}"; \
     helm uninstall "{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" || true; \
     kubectl delete namespace "{{wl_cluster_namespace}}" --ignore-not-found --wait=true --timeout=120s; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=jsonpath="{.status.ready}"=true \
       "vclusters.infrastructure.cluster.x-k8s.io/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --timeout=300s; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" wait --for=condition=Available \
       "cluster/{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --timeout=300s'

# Remove CAPI controllers & CRDs from host cluster so only mgmt-cluster manages CAPI
cleanup-after-move:
  #!/usr/bin/env bash
  # Unfortunately `clusterctl delete --all --include-crd` wouldn't do due to race condition
  clusterctl delete --core cluster-api --bootstrap kubeadm --control-plane kubeadm || true
  clusterctl delete --infrastructure vcluster || true

# List vclusters on the host and inside mgmt-cluster (after move, workload-cluster is nested inside mgmt-cluster)
list-vclusters:
  @echo '--- host cluster (kubectl default context) ---'
  vcluster list
  @echo '--- inside mgmt-cluster ---'
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'KUBECONFIG="{{mgmt_kubeconfig}}" vcluster list'
```


## 4. Run Nginx on Workload Cluster (After Move)

```just
# Deploy an nginx deployment inside the workload cluster hosted by mgmt-cluster and wait until ready
deploy-nginx:
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'KUBECONFIG="{{mgmt_kubeconfig}}" vcluster connect "{{wl_cluster_name}}" --namespace "{{wl_cluster_namespace}}" --background-proxy=false -- sh -c "kubectl create deployment nginx --image=nginx:alpine --dry-run=client -o yaml | kubectl apply -f - && kubectl rollout status deployment/nginx --timeout=120s && kubectl get pods -l app=nginx"'
```

## 5. Full Provisioning & Teardown

```just
# Run the full provisioning sequence end-to-end
provision: create-mgmt create-wl install-cert-manager move cleanup-after-move install-capi deploy-nginx
  @echo 'Provisioning is done. You may run `make teardown` or `just teardown` to clean up'

# Delete the workload cluster via CAPI inside mgmt-cluster and wait for cleanup
teardown-wl:
  just -f "{{justfile()}}" _with-mgmt-cluster \
    'kubectl --kubeconfig="{{mgmt_kubeconfig}}" delete cluster "{{wl_cluster_name}}" -n "{{wl_cluster_namespace}}" --wait=true --timeout=300s; \
     kubectl --kubeconfig="{{mgmt_kubeconfig}}" delete namespace "{{wl_cluster_namespace}}" --ignore-not-found --wait=true --timeout=120s'

# Delete mgmt-cluster from host cluster via vcluster
teardown-mgmt:
  vcluster delete "{{mgmt_cluster_name}}" --namespace "{{mgmt_cluster_namespace}}"

# Delete CAPI components on host
teardown-host-clusterctl:
  clusterctl delete --all --include-crd

# Clean up everything
teardown: teardown-wl teardown-mgmt teardown-host-clusterctl
  rm -f "{{mgmt_kubeconfig}}"
```
