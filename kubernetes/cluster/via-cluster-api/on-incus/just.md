# Cluster API + Incus Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

Unlike [`vcluster+cluster-api`](../vcluster), the cluster this runbook creates with
[`cluster-api-provider-incus`](https://capn.linuxcontainers.org/) (CAPN) becomes the management cluster
itself. CAPI objects are pivoted from the bootstrap cluster into it and it then manages itself.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

# CAPI and CAPN versions are pinned together: CAPN v0.9.x implements the CAPI v1beta2 contract
capi_core_version := env("CAPI_CORE_VERSION", "v1.14.2")
capn_version      := env("CAPN_VERSION", "v0.9.1")

kubernetes_version     := env("KUBERNETES_VERSION", "v1.37.0")
cluster_name       := env("CLUSTER_NAME", "mgmt-cluster")
cluster_namespace  := env("CLUSTER_NAMESPACE", "mgmt-ns")
cluster_kubeconfig := env("CLUSTER_KUBECONFIG", "rendered/" + cluster_name + "/kubeconfig.yaml")

# Context name clusterctl writes into the mgmt-cluster kubeconfig (<cluster>-admin@<cluster>)
cluster_context := env("CLUSTER_CONTEXT", cluster_name + "-admin@" + cluster_name)
# Context of the bootstrap cluster in your kubeconfig (used only by verify-self-managed)
bootstrap_context := env("BOOTSTRAP_CONTEXT", "kind-kini")

# Self-managed minimum: 1 control plane + 1 worker. A worker is required because
# control plane nodes are tainted and cannot host the CAPI controllers.
# Recommended for production: 3 control planes + at least 1 worker (more if the
# cluster also runs workloads).
control_plane_machine_count := env("CONTROL_PLANE_MACHINE_COUNT", "1")
worker_machine_count        := env("WORKER_MACHINE_COUNT", "1")

control_plane_machine_type   := env("CONTROL_PLANE_MACHINE_TYPE", "container")
worker_machine_type          := env("WORKER_MACHINE_TYPE", "container")
control_plane_machine_flavor := env("CONTROL_PLANE_MACHINE_FLAVOR", "c2-m4")
worker_machine_flavor        := env("WORKER_MACHINE_FLAVOR", "c2-m4")

# One of: "lxc: {}", "oci: {}", "kube-vip: {host: ...}", "ovn: {host: ..., networkName: ...}"
load_balancer        := env("LOAD_BALANCER", "lxc: {}")
identity_secret_name := env("IDENTITY_SECRET_NAME", "lxc-secret")
incus_https_remote   := env("INCUS_HTTPS_REMOTE", "capn-https")

# HTTPS URL of the Incus API as seen from the cluster nodes, not from the host itself. CAPN runs
# inside the cluster, so the local remote URL (often https://127.0.0.1:...) is unreachable.
# Defaults to the gateway of the Incus bridge network (where kini and CAPN nodes live) with the
# port from core.https_address; override for other bootstrap clusters or network layouts.
incus_server := env("INCUS_SERVER", "")

# Generated files live under rendered/ (gitignored), with per-cluster directories
clusterctl_config := "rendered/clusterctl.yaml"
cluster_manifest  := env("CLUSTER_MANIFEST", "rendered/" + cluster_name + "/cluster.yaml")

# Temporary workaround until upstream CAPN stops asking for legacy iptables modules in its built-in
# machine profiles (ip_tables, ip6_tables, iptable_raw): nftables-only kernels (e.g. NixOS' default)
# no longer ship those modules and Incus aborts instance start if any listed module is missing.
# Kubernetes networking (kube-proxy, kube-flannel) works through nftables and does not need them,
# so override the module list via the generated ClusterClass (see _render-cluster-manifest).
kernel_modules := env("KERNEL_MODULES", "ip_vs,ip_vs_rr,ip_vs_wrr,ip_vs_sh,netlink_diag,nf_nat,overlay,br_netfilter,xt_socket")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list
```

## 0. Prepare Incus & Credentials

Expose Incus over HTTPS, trust a client certificate for CAPN, and store those credentials in a
Kubernetes secret. The secret is labeled so `move` carries it into the self-managed cluster.

```just
# Render a clusterctl config pinning the incus provider to CAPN_VERSION
_render-clusterctl-config:
  #!/usr/bin/env bash
  set -euo pipefail
  mkdir -p "$(dirname "{{clusterctl_config}}")"
  cat > "{{clusterctl_config}}" <<'EOF'
  providers:
  - name: incus
    type: InfrastructureProvider
    url: https://github.com/lxc/cluster-api-provider-incus/releases/{{capn_version}}/infrastructure-components.yaml
  EOF

# Ensure a client certificate is trusted by Incus and an HTTPS remote exists
prepare-incus:
  #!/usr/bin/env bash
  set -euo pipefail
  client_cert="$HOME/.config/incus/client.crt"
  client_key="$HOME/.config/incus/client.key"
  trust_name="capn-client"
  if ! test -f "$client_cert" || ! test -f "$client_key"; then
    incus remote generate-certificate
  fi
  # Trusting a client certificate needs local admin access (root or the incus-admin group).
  # Check existing entries with `incus config trust list`. A specific name keeps it distinguishable
  # from other certificates trusted under the default `client.crt` name.
  if ! output="$(incus config trust add-certificate "$client_cert" --name "$trust_name" 2>&1)"; then
    case "$output" in
      *[Aa]lready*)
        echo "client certificate already trusted (an existing entry keeps its own name; check 'incus config trust list')"
        ;;
      *)
        echo "$output" >&2
        echo "failed to trust $client_cert; run with an Incus admin user (e.g. sudo incus config trust add-certificate $client_cert --name $trust_name)" >&2
        exit 1
        ;;
    esac
  fi
  address="$(incus config get core.https_address)"
  if test -z "$address"; then
    echo "core.https_address is not set; expose the Incus API first (e.g. sudo incus config set core.https_address=:8443)" >&2
    exit 1
  fi
  case "$address" in
    :*) address="127.0.0.1$address" ;;
  esac
  if incus remote list --format csv | cut -d, -f1 | grep -qx "{{incus_https_remote}}"; then
    incus remote set-url "{{incus_https_remote}}" "https://$address"
  else
    incus remote add "{{incus_https_remote}}" "https://$address" --accept-certificate
  fi

# Create the identity secret in the bootstrap cluster (in the namespace to be moved)
create-identity-secret: prepare-incus
  #!/usr/bin/env bash
  set -euo pipefail
  if test -n "{{incus_server}}"; then
    server="{{incus_server}}"
  else
    # Use the Incus bridge gateway rather than the local remote URL, which points at loopback
    port="$(incus config get core.https_address)"
    port="${port##*:}"
    network="$(incus profile device get default eth0 network 2>/dev/null || true)"
    if test -z "$network"; then
      echo "could not determine the Incus bridge network from the default profile; set INCUS_SERVER" >&2
      exit 1
    fi
    gateway="$(incus network get "$network" ipv4.address)"
    server="https://${gateway%%/*}:$port"
  fi
  if ! test -f "$HOME/.config/incus/servercerts/{{incus_https_remote}}.crt"; then
    echo "incus remote certificate not found; run make prepare-incus" >&2
    exit 1
  fi
  kubectl create namespace "{{cluster_namespace}}" --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n "{{cluster_namespace}}" create secret generic "{{identity_secret_name}}" \
    --from-literal=server="$server" \
    --from-literal=server-crt="$(cat "$HOME/.config/incus/servercerts/{{incus_https_remote}}.crt")" \
    --from-literal=client-crt="$(cat "$HOME/.config/incus/client.crt")" \
    --from-literal=client-key="$(cat "$HOME/.config/incus/client.key")" \
    --from-literal=project="default" \
    --dry-run=client -o yaml | kubectl apply -f -
  # Without this label, `clusterctl move` leaves the secret behind
  kubectl -n "{{cluster_namespace}}" label secret "{{identity_secret_name}}" \
    clusterctl.cluster.x-k8s.io/move=true --overwrite
```

## 1. Install Cluster API in the Bootstrap Cluster

Any Kubernetes cluster accessible via kubectl can be the bootstrap cluster (e.g.
[`kini`](../../kini), [`kind`](../../kind), [`k3d`](../../k3d) or [`vcluster`](../../vcluster)).

```just
# Initialize or upgrade Cluster API (with the incus provider) in a management cluster
_init-clusterctl kubeconfig="":
  #!/usr/bin/env bash
  set -euo pipefail
  # Enables the ClusterTopology feature gate on the core provider (ClusterClass support),
  # which the generated CAPN topology cluster manifest requires
  export CLUSTER_TOPOLOGY=true
  k=(kubectl)
  c=(clusterctl --config "{{clusterctl_config}}")
  if test -n "{{kubeconfig}}"; then
    k+=(--kubeconfig="{{kubeconfig}}")
    c+=(--kubeconfig="{{kubeconfig}}")
  fi
  if "${k[@]}" get namespace capn-system >/dev/null 2>&1; then
    "${c[@]}" upgrade apply \
      --core "capi-system/cluster-api:{{capi_core_version}}" \
      --bootstrap "capi-kubeadm-bootstrap-system/kubeadm:{{capi_core_version}}" \
      --control-plane "capi-kubeadm-control-plane-system/kubeadm:{{capi_core_version}}" \
      --infrastructure "capn-system/incus:{{capn_version}}"
  else
    CLUSTER_TOPOLOGY=true "${c[@]}" init \
      --core "cluster-api:{{capi_core_version}}" \
      --bootstrap "kubeadm:{{capi_core_version}}" \
      --control-plane "kubeadm:{{capi_core_version}}" \
      --infrastructure "incus:{{capn_version}}"
  fi
  "${k[@]}" wait --for=condition=Available deployment --all -n capi-system --timeout=180s
  "${k[@]}" wait --for=condition=Available deployment --all -n capn-system --timeout=180s

# Initialize or upgrade Cluster API in the bootstrap cluster (kubectl default context)
init-host-clusterctl: _render-clusterctl-config
  # markdown justfiles are evaluated from a temp copy; pin the sub-invocation to this directory
  # so relative paths under rendered/ resolve
  just --working-directory "$PWD" -f "{{justfile()}}" _init-clusterctl

# Initialize or upgrade Cluster API in the new self-managed cluster
init-mgmt-clusterctl: _render-clusterctl-config
  just --working-directory "$PWD" -f "{{justfile()}}" _init-clusterctl "{{cluster_kubeconfig}}"
```

## 2. Create the Management Cluster via Cluster API

Generate a ClusterClass-based cluster with the default CAPN template, override the machine kernel
module list (see `kernel_modules` above), apply it, and fetch its kubeconfig.

```just
# Render the mgmt-cluster manifest and override the machine kernel module list
_render-cluster-manifest: _render-clusterctl-config
  #!/usr/bin/env bash
  set -euo pipefail
  mkdir -p "$(dirname "{{cluster_manifest}}")"
  LXC_SECRET_NAME="{{identity_secret_name}}" \
  LOAD_BALANCER="{{load_balancer}}" \
  DEPLOY_KUBE_FLANNEL=true \
  CONTROL_PLANE_MACHINE_COUNT="{{control_plane_machine_count}}" \
  WORKER_MACHINE_COUNT="{{worker_machine_count}}" \
  CONTROL_PLANE_MACHINE_TYPE="{{control_plane_machine_type}}" \
  WORKER_MACHINE_TYPE="{{worker_machine_type}}" \
  CONTROL_PLANE_MACHINE_FLAVOR="{{control_plane_machine_flavor}}" \
  WORKER_MACHINE_FLAVOR="{{worker_machine_flavor}}" \
  clusterctl generate cluster "{{cluster_name}}" \
    --config "{{clusterctl_config}}" \
    --infrastructure "incus:{{capn_version}}" \
    --kubernetes-version "{{kubernetes_version}}" \
    --target-namespace "{{cluster_namespace}}" \
  > "{{cluster_manifest}}"

  # CAPN's default ClusterClass replaces /spec/template/spec on every LXCMachineTemplate with its
  # built-in profile/devices/settings and exposes neither `config` nor `skipDefaultKubeadmProfile` as
  # template variables. CAPI v1beta2 removed Cluster.spec.topology.patches, so append ClusterClass
  # patches that add `/spec/template/spec/config` for control plane and worker templates. An
  # LXCMachineSpec's `.config` is merged after the built-in profile config when launching an
  # instance, so this overrides the profile's `linux.kernel_modules` value (reasoning in
  # `kernel_modules` above).
  yq -i '
    (select(.kind == "ClusterClass") | .spec.patches) += [
      {
        "name": "kernelModulesControlPlane",
        "description": "Override linux.kernel_modules for control plane machines",
        "definitions": [{
          "selector": {
            "apiVersion": "infrastructure.cluster.x-k8s.io/v1alpha2",
            "kind": "LXCMachineTemplate",
            "matchResources": {"controlPlane": true}
          },
          "jsonPatches": [{
            "op": "add",
            "path": "/spec/template/spec/config",
            "value": {"linux.kernel_modules": "{{kernel_modules}}"}
          }]
        }]
      },
      {
        "name": "kernelModulesWorker",
        "description": "Override linux.kernel_modules for worker machines",
        "definitions": [{
          "selector": {
            "apiVersion": "infrastructure.cluster.x-k8s.io/v1alpha2",
            "kind": "LXCMachineTemplate",
            "matchResources": {"machineDeploymentClass": {"names": ["default-worker"]}}
          },
          "jsonPatches": [{
            "op": "add",
            "path": "/spec/template/spec/config",
            "value": {"linux.kernel_modules": "{{kernel_modules}}"}
          }]
        }]
      }
    ]
  ' "{{cluster_manifest}}"

# Create a cluster from the current kubectl context and fetch its kubeconfig
_create-cluster: create-identity-secret _render-cluster-manifest
  #!/usr/bin/env bash
  set -euo pipefail
  kubectl create namespace "{{cluster_namespace}}" --dry-run=client -o yaml | kubectl apply -f -
  kubectl apply -f "{{cluster_manifest}}"

  kubectl wait --for=condition=Available \
    "cluster/{{cluster_name}}" -n "{{cluster_namespace}}" --timeout=600s
  clusterctl --config "{{clusterctl_config}}" get kubeconfig \
    "{{cluster_name}}" -n "{{cluster_namespace}}" > "{{cluster_kubeconfig}}"

# Create the mgmt-cluster via CAPN from the bootstrap cluster
create-mgmt: init-host-clusterctl _create-cluster

# Create another cluster (e.g. a workload cluster) from the current (self-managed) context
create-cluster name namespace kubeconfig:
  #!/usr/bin/env bash
  set -euo pipefail
  CLUSTER_NAME="{{name}}" \
  CLUSTER_NAMESPACE="{{namespace}}" \
  CLUSTER_KUBECONFIG="{{kubeconfig}}" \
    just --working-directory "$PWD" -f "{{justfile()}}" _create-cluster
```

## 3. Pivot to the New Cluster (Self-Managed)

Because CAPN talks to Incus over HTTPS rather than deploying into its own management cluster,
`clusterctl move` is a true pivot: the new cluster keeps managing the same Incus instances.

```just
# Move CAPI objects from the bootstrap cluster to the new mgmt-cluster
move: init-mgmt-clusterctl
  #!/usr/bin/env bash
  set -euo pipefail
  kubectl --kubeconfig="{{cluster_kubeconfig}}" create namespace "{{cluster_namespace}}" \
    --dry-run=client -o yaml | kubectl --kubeconfig="{{cluster_kubeconfig}}" apply -f -
  clusterctl move --config "{{clusterctl_config}}" \
    --namespace "{{cluster_namespace}}" \
    --to-kubeconfig="{{cluster_kubeconfig}}"
  kubectl --kubeconfig="{{cluster_kubeconfig}}" wait --for=condition=Available \
    "cluster/{{cluster_name}}" -n "{{cluster_namespace}}" --timeout=600s

# Remove CAPI controllers & CRDs from the bootstrap cluster (now that mgmt-cluster manages itself)
cleanup-bootstrap:
  #!/usr/bin/env bash
  set -euo pipefail
  # Guard against running on the self-managed cluster after `make use-mgmt`: deleting CAPI there
  # would remove the controllers managing mgmt-cluster itself
  current_context="$(kubectl config current-context 2>/dev/null || true)"
  current_server="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null || true)"
  mgmt_server="$(kubectl --kubeconfig="{{cluster_kubeconfig}}" config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null || true)"
  if test "$current_context" = "{{cluster_context}}" || { test -n "$mgmt_server" && test "$current_server" = "$mgmt_server"; }; then
    echo "current kubectl context ($current_context) is the self-managed cluster; switch back to the bootstrap cluster context before running cleanup-bootstrap" >&2
    exit 1
  fi
  clusterctl delete --config "{{clusterctl_config}}" \
    --core cluster-api --bootstrap kubeadm --control-plane kubeadm || true
  clusterctl delete --config "{{clusterctl_config}}" --infrastructure incus || true
```

## 4. Access the Self-Managed Cluster

`clusterctl get kubeconfig` writes a standalone kubeconfig to `rendered/<cluster>/kubeconfig.yaml`; the
stable way to use it is to merge it into your regular kubeconfig and switch to it. The merged entries
do not depend on `rendered/` or the bootstrap cluster, so you keep access after deleting the bootstrap
cluster. If the rendered file is lost, recover the admin kubeconfig from the control-plane container.

```just
# Merge the mgmt-cluster kubeconfig into the default kubeconfig and switch to its context
use-mgmt:
  #!/usr/bin/env bash
  set -euo pipefail
  if ! test -f "{{cluster_kubeconfig}}"; then
    echo "{{cluster_kubeconfig}} not found; run make create-mgmt or make recover-mgmt-kubeconfig" >&2
    exit 1
  fi
  kubeconfig="${KUBECONFIG:-$HOME/.kube/config}"
  case "$kubeconfig" in
    *:*)
      echo "KUBECONFIG lists multiple files; merge {{cluster_kubeconfig}} into one of them manually" >&2
      exit 1
      ;;
  esac
  mkdir -p "$(dirname "$kubeconfig")"
  # Merge next to the target so the move is atomic; existing contexts are preserved
  tmp="$(mktemp "$(dirname "$kubeconfig")/.kubeconfig.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  KUBECONFIG="$kubeconfig:{{cluster_kubeconfig}}" kubectl config view --flatten > "$tmp"
  mv "$tmp" "$kubeconfig"
  trap - EXIT
  kubectl --kubeconfig="$kubeconfig" config use-context "{{cluster_context}}"

# Rebuild the mgmt-cluster kubeconfig from the control-plane container (if rendered/ was deleted)
recover-mgmt-kubeconfig:
  #!/usr/bin/env bash
  set -euo pipefail
  instance="$(incus list "user.cluster-name={{cluster_name}}" "user.cluster-role=control-plane" --format csv -c n | head -n1)"
  if test -z "$instance"; then
    echo "no control-plane instance found for cluster {{cluster_name}}" >&2
    exit 1
  fi
  mkdir -p "$(dirname "{{cluster_kubeconfig}}")"
  # admin.conf points at the same control plane endpoint (the LB) as the clusterctl kubeconfig
  incus exec "$instance" -- cat /etc/kubernetes/admin.conf > "{{cluster_kubeconfig}}"
  chmod 600 "{{cluster_kubeconfig}}"
  # Normalize the context name (admin.conf uses kubernetes-admin@<cluster>)
  current="$(kubectl --kubeconfig="{{cluster_kubeconfig}}" config current-context)"
  if test "$current" != "{{cluster_context}}"; then
    kubectl --kubeconfig="{{cluster_kubeconfig}}" config rename-context "$current" "{{cluster_context}}"
  fi
```

## 5. Verify Self-Management

```just
# Verify mgmt-cluster is managing itself: controllers, CAPI objects and leases live in it
verify-self-managed:
  CLUSTER_KUBECONFIG="{{cluster_kubeconfig}}" \
  CLUSTER="{{cluster_name}}" \
  CLUSTER_NAMESPACE="{{cluster_namespace}}" \
  IDENTITY_SECRET="{{identity_secret_name}}" \
  BOOTSTRAP_CONTEXT="{{bootstrap_context}}" \
  CLUSTERCTL_CONFIG="{{clusterctl_config}}" \
    "bin/verify-self-managed.sh"
```

## 6. Optional: Upgrade to CAPI Operator

`make install-capi` moves provider management in the self-managed cluster to the
[Cluster API Operator](https://cluster-api-operator.sigs.k8s.io/).

```just
# Install the Cluster API Operator in mgmt-cluster and register CAPN as an InfrastructureProvider
install-capi:
  #!/usr/bin/env bash
  set -euo pipefail
  helm repo add capi-operator https://kubernetes-sigs.github.io/cluster-api-operator --force-update
  helm repo update capi-operator
  helm --kubeconfig="{{cluster_kubeconfig}}" upgrade --install capi-operator \
    capi-operator/cluster-api-operator \
    --create-namespace -n capi-operator-system \
    --set core.cluster-api.version="{{capi_core_version}}" \
    --set bootstrap.kubeadm.version="{{capi_core_version}}" \
    --set bootstrap.kubeadm.namespace=capi-kubeadm-bootstrap-system \
    --set bootstrap.kubeadm.manager.featureGates.ClusterTopology=true \
    --set controlPlane.kubeadm.version="{{capi_core_version}}" \
    --set controlPlane.kubeadm.namespace=capi-kubeadm-control-plane-system \
    --set controlPlane.kubeadm.manager.featureGates.ClusterTopology=true \
    --set core.cluster-api.manager.featureGates.ClusterTopology=true \
    --wait --timeout 180s

  # CAPN is not one of the chart's built-in infrastructure providers
  kubectl --kubeconfig="{{cluster_kubeconfig}}" apply -f - <<EOF
  apiVersion: operator.cluster.x-k8s.io/v1alpha2
  kind: InfrastructureProvider
  metadata:
    name: incus
    namespace: capn-system
  spec:
    version: {{capn_version}}
    fetchConfig:
      url: https://github.com/lxc/cluster-api-provider-incus/releases/{{capn_version}}/infrastructure-components.yaml
  EOF

  kubectl --kubeconfig="{{cluster_kubeconfig}}" wait --for=condition=Ready coreprovider --all -A --timeout=180s
  kubectl --kubeconfig="{{cluster_kubeconfig}}" wait --for=condition=Ready bootstrapprovider --all -A --timeout=180s
  kubectl --kubeconfig="{{cluster_kubeconfig}}" wait --for=condition=Ready controlplaneprovider --all -A --timeout=180s
  kubectl --kubeconfig="{{cluster_kubeconfig}}" wait --for=condition=Ready infrastructureprovider --all -A --timeout=180s
```

## 7. Smoke Test

```just
# Deploy an nginx deployment inside mgmt-cluster and wait until ready
deploy-nginx:
  kubectl --kubeconfig="{{cluster_kubeconfig}}" create deployment nginx \
    --image=nginx:alpine --dry-run=client -o yaml | kubectl --kubeconfig="{{cluster_kubeconfig}}" apply -f -
  kubectl --kubeconfig="{{cluster_kubeconfig}}" rollout status deployment/nginx --timeout=120s
```

## 8. Full Provisioning & Teardown

Delete the cluster directly in Incus. Deleting the CAPI `Cluster` from inside the cluster would tear
down its own controllers before the nodes are gone.

```just
# Run the full provisioning sequence end-to-end
provision: prepare-incus create-mgmt move cleanup-bootstrap deploy-nginx use-mgmt
  @echo 'Provisioning is done. You may run `make teardown` to clean up'

# List Incus instances that make up the mgmt-cluster
list-instances:
  incus list "user.cluster-name={{cluster_name}}" -c n,s,config:user.cluster-role,4,t

# Delete the mgmt-cluster directly in Incus and remove local files
teardown:
  #!/usr/bin/env bash
  set -euo pipefail
  instances="$(incus list "user.cluster-name={{cluster_name}}" --format csv -c n)"
  if test -n "$instances"; then
    echo "$instances" | xargs -r incus delete --force
  fi
  rm -f "{{cluster_kubeconfig}}" "{{clusterctl_config}}" "{{cluster_manifest}}"
```
