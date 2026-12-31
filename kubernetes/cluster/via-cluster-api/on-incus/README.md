# kubernetes/cluster/via-cluster-api/on-incus

[incus](https://linuxcontainers.org/incus/) is a manager for system containers and virtual machines.
[cluster-api-provider-incus](https://capn.linuxcontainers.org/) (CAPN) is the Cluster API infrastructure
provider that creates clusters on it.

This runbook creates a Cluster API management cluster on Incus, then pivots CAPI management into that
same cluster so it manages itself. Once self-managed, additional clusters (such as a workload cluster)
can be created with the same recipes, and provider management can optionally be moved to the Cluster
API Operator.

```mermaid
flowchart LR
    subgraph bootstrap["Bootstrap phase (make create-mgmt)"]
        B["bootstrap cluster<br/>(kini / kind / k3d / vcluster)<br/>CAPI + CAPN controllers"]
        I["Incus server"]
        subgraph M["mgmt-cluster"]
            CP["control-plane"]
            W["worker"]
            LB["loadbalancer"]
        end
        B -->|"HTTPS via lxc-secret"| I
        I --> M
    end
    subgraph selfmanaged["Self-managed phase (make move + make cleanup-bootstrap)"]
        B2["bootstrap cluster<br/>CAPI controllers removed"]
        I2["Incus server"]
        subgraph M2["mgmt-cluster"]
            CP2["control-plane"]
            W2["worker<br/>CAPI + CAPN controllers"]
            LB2["loadbalancer"]
        end
        I2 --> M2
    end
    M -->|"make move +<br/>make cleanup-bootstrap"| M2
```

## Prerequisites

- An Incus server reachable through the `incus` CLI on the host, with its HTTPS API reachable
  from the cluster nodes (the bootstrap cluster and the CAPN-managed machines connect over HTTPS,
  not the local unix socket). The host firewall must allow the `core.https_address` port from the
  networks the nodes run on (e.g. on NixOS with the default bridge:
  `networking.firewall.interfaces.incusbr0.allowedTCPPorts = [ 34543 ];`).
  `create-identity-secret` uses the Incus bridge gateway address by default; set `INCUS_SERVER`
  (e.g. `https://10.0.0.1:8443`) to use another address reachable from the nodes.
- A Kubernetes cluster accessible via kubectl as the bootstrap cluster: [`kini`](../../kini) is recommended
  (its nodes share the Incus network), or use [`kind`](../../kind), [`k3d`](../../k3d), [`vcluster`](../../vcluster)
  or any other cluster. If you created one just for this, delete it after `make cleanup-bootstrap`.

Necessary tools should be configured via [mise.toml](./mise.toml) and commands configured via
[Makefile](./Makefile) (`make install` runs `mise install`; `make doctor` checks your mise setup).

## Incus API access: host vs cluster

The host and the Kubernetes pods reach the Incus API differently:

- **Host (this runbook's recipes)**: the default `local` Incus remote talks to the daemon over its
  unix socket (`unix://`), which uses Unix file permissions (`incus-admin` group or root). That is
  how `prepare-incus` configures the server and how `teardown` lists/deletes instances. No TLS
  client certificate is involved for this path.
- **Cluster (CAPN controller)**: pods cannot reach the host's unix socket, so CAPN connects to the
  Incus HTTPS API (`core.https_address`) and authenticates with mutual TLS. `prepare-incus` creates
  a client keypair locally, trusts it in Incus (`incus config trust add-certificate`, named
  `capn-client`), and adds a host-side `capn-https` remote for convenience. `create-identity-secret`
  then packages the values CAPN needs into the `lxc-secret` Kubernetes secret (`server`,
  `server-crt`, `client-crt`, `client-key`, `project`); the in-cluster CAPN controller reads that
  secret, not `~/.config/incus/`.

See the Incus documentation on [remote API authentication](https://linuxcontainers.org/incus/docs/main/authentication/)
(TLS client certificates and the trust store) and [adding remote servers](https://linuxcontainers.org/incus/docs/main/remotes/)
(`incus remote add`, remote client certificates).

## Steps

1. `make prepare-incus` - ensure a client certificate (trusted as `capn-client`; check with
   `incus config trust list`) is trusted by Incus and an HTTPS remote exists (needs an Incus admin
   user: the `incus-admin` group or `sudo`)
2. `make init-host-clusterctl` - install Cluster API and the incus provider in the bootstrap cluster
3. `make create-identity-secret` - create the `lxc-secret` credentials secret (labeled for `move`)
4. `make create-mgmt` - render the cluster manifest (see
   [Kernel modules workaround](#kernel-modules-workaround)), create the management cluster with CAPN
   and fetch its kubeconfig
5. `make init-mgmt-clusterctl` - install Cluster API and the incus provider inside the new cluster
6. `make move` - pivot the CAPI objects to the new cluster, which then manages itself
7. `make cleanup-bootstrap` - remove CAPI controllers and CRDs from the bootstrap cluster
8. `make deploy-nginx` - smoke test the self-managed cluster
9. `make use-mgmt` - merge the mgmt-cluster kubeconfig into your kubeconfig and switch to it
   (run after `cleanup-bootstrap`; see [Access](#access))
10. `make verify-self-managed` - check that the mgmt-cluster is managing itself (see
    [Verifying self-management](#verifying-self-management))
11. `make install-capi` (optional) - move provider management to the Cluster API Operator (see
    [Optional: CAPI Operator](#optional-capi-operator))
12. `just -f just.md create-cluster workload-cluster workload-ns rendered/workload-cluster/kubeconfig.yaml`
    (optional) - create an additional workload cluster from the self-managed cluster (see
    [Creating a workload cluster](#creating-a-workload-cluster))

`make provision` runs this chain end-to-end, ending on the mgmt-cluster context. `make list-instances`
shows the Incus instances backing the cluster and their roles.

## Instances

With the default `LOAD_BALANCER=lxc: {}`, a 1 control plane + 1 worker topology shows three Incus
instances:

- `control-plane`: the machine created by the `KubeadmControlPlane` (the `-<random>-<random>`
  suffix is part of the CAPI-generated name)
- `worker`: the machine created by MachineDeployment `...-md-0` through its MachineSet
- `loadbalancer`: the HAProxy container for the control plane endpoint created by the `lxc: {}` load
  balancer (`...-<random>-lb`)

The random suffixes are standard Cluster API naming; use the `user.cluster-role` label CAPN sets on
each instance (`control-plane`, `worker`, `loadbalancer`) to identify them, which
`make list-instances` displays. Other `LOAD_BALANCER` values may not create an Incus load balancer
instance.

## Access

The mgmt-cluster kubeconfig is written to `rendered/mgmt-cluster/kubeconfig.yaml` with context
`mgmt-cluster-admin@mgmt-cluster`. It is not merged into your default kubeconfig automatically, so
the default context stays on the bootstrap cluster during provisioning. `make use-mgmt` merges it
into `~/.kube/config` (preserving existing contexts) and switches to the mgmt-cluster context. The
merged entries live in your kubeconfig, so deleting the bootstrap cluster or the files under
`rendered/` afterwards does not remove access.

If `rendered/mgmt-cluster/kubeconfig.yaml` is lost, `make recover-mgmt-kubeconfig` rebuilds it from
`/etc/kubernetes/admin.conf` inside the control-plane container (which points at the same load
balancer endpoint), and `make use-mgmt` merges it. `make cleanup-bootstrap` refuses to run when the
current kubectl context is the self-managed cluster, so it cannot delete the controller managing
itself.

## Verifying self-management

`make verify-self-managed` prints and checks the evidence that the mgmt-cluster is managing itself:

- all mgmt-cluster nodes are `Ready`
- CAPI, CAPN and cert-manager controller pods are `Running` inside the mgmt-cluster and shows their
  node
- `clusterctl describe cluster` succeeds against the mgmt-cluster
- the moved `lxc-secret` identity secret is present in the cluster namespace
- the CAPI/CAPN leader election leases are held inside the mgmt-cluster
- the bootstrap cluster (context `BOOTSTRAP_CONTEXT`, default `kind-kini`) has no CAPI/CAPN controller
  workloads or Cluster objects left (skipped if the context no longer exists, e.g. after deleting
  the bootstrap cluster)
- recent `capn-controller-manager` log lines from the mgmt-cluster

It exits non-zero if any check fails.

## Pivot

`clusterctl move` transfers CAPI objects (the `Cluster`, provider CRs, secrets with the `move` label,
ownerRefs) from the bootstrap cluster to the new cluster. With CAPN this is a true move: the provider
talks to Incus over HTTPS, so the identical Incus instances keep running and the new cluster's CAPN
controller reconciles them. This is unlike
[`vcluster+cluster-api`](../vcluster), where CAPV's helm-in-cluster design forces a
destroy-and-recreate pivot.

## Teardown

`make teardown` deletes the Incus instances labeled `user.cluster-name=<mgmt-cluster>` directly.
Deleting the CAPI `Cluster` from inside the cluster would tear down its own controllers before the
nodes are gone. It also removes the downloaded kubeconfig and generated clusterctl config; entries
already merged into your kubeconfig by `make use-mgmt` are left alone (remove the context, cluster
and user with `kubectl config delete-*` if desired). Delete the bootstrap cluster separately if you
created one (e.g. `make delete` in [`kini`](../../kini)).

Generated files are written under `rendered/` in per-cluster directories (`<cluster>/cluster.yaml`
and `<cluster>/kubeconfig.yaml`), plus the shared `rendered/clusterctl.yaml`. The directory is
gitignored apart from the `.gitkeep`.

### Host-side leftovers

`make teardown` intentionally leaves host-side state that is shared with the Incus CLI or reusable.
Discover and remove stale entries with:

- Certificates trusted by Incus: `incus config trust list`. `make prepare-incus` adds the client
  certificate as `capn-client`, but if that certificate was already trusted under another name (e.g.
  the default `client.crt`) it is reused and keeps the existing name. Remove with
  `incus config trust remove <fingerprint>` using the fingerprint shown by the list (only if you do
  not need it for other clients).
- HTTPS remote: `incus remote list` shows `capn-https`. Remove with
  `incus remote remove capn-https` (also removes its cached server cert under
  `~/.config/incus/servercerts/`).
- Merged kubeconfig entries: `kubectl config get-contexts`; remove with
  `kubectl config delete-context mgmt-cluster-admin@mgmt-cluster`,
  `kubectl config delete-cluster mgmt-cluster`, and `kubectl config delete-user mgmt-cluster-admin`.
- The client keypair `~/.config/incus/client.crt` / `client.key` is the Incus CLI's own client
  certificate; keep it unless you want to regenerate it for all Incus CLI use.

## Optional: CAPI Operator

`make install-capi` installs the [Cluster API Operator](https://cluster-api-operator.sigs.k8s.io/)
into the self-managed cluster and registers the `incus` infrastructure provider as an
`InfrastructureProvider` resource, so providers are managed through the operator instead of
`clusterctl` directly. The provider versions still come from `CAPI_CORE_VERSION` and `CAPN_VERSION`.
This is optional; the rest of the runbook works without it.

## Creating a workload cluster

After `make use-mgmt`, the current kubectl context is the self-managed cluster. Creating a workload
cluster is the same CAPN cluster creation used for `mgmt-cluster`, just with a different name,
namespace and kubeconfig:

```sh
just -f just.md create-cluster workload-cluster workload-ns rendered/workload-cluster/kubeconfig.yaml
```

(The Makefile wrapper does not forward positional arguments, so use `just` for this recipe.)

The wrapper runs `_create-cluster` against the current context with `CLUSTER_NAME`,
`CLUSTER_NAMESPACE`, `CLUSTER_KUBECONFIG` and `CLUSTER_MANIFEST` overridden, and skips
`clusterctl init/upgrade`. It uses the same `lxc-secret` creation, manifest rendering (including the
kernel-modules ClusterClass patch) and kubeconfig fetch. The workload secret is created in
`workload-ns` on the self-managed cluster.

Use the resulting kubeconfig directly, or inspect/delete the cluster with the same overrides, e.g.
`CLUSTER_NAME=workload-cluster CLUSTER_NAMESPACE=workload-ns CLUSTER_KUBECONFIG=rendered/workload-cluster/kubeconfig.yaml make teardown`,
which deletes its Incus instances by cluster label.

## Kernel modules workaround

CAPN's built-in profiles set `linux.kernel_modules` on every container, including legacy iptables
modules (`ip_tables`, `ip6_tables`, `iptable_raw`). Modern nftables-only kernels (e.g. NixOS'
default) no longer ship those modules and Incus aborts instance start when `modprobe` fails for any
listed module. Kubernetes networking does not need them: kube-proxy and kube-flannel program
nftables through iptables-nft wrappers.

`_render-cluster-manifest` therefore appends ClusterClass patches to the generated manifest that set
`LXCMachineTemplate.spec.template.spec.config.linux.kernel_modules` for control plane and worker
machines, dropping the legacy modules. Override the list with the `KERNEL_MODULES` environment
variable if needed.

This is a temporary workaround: keep it until upstream CAPN stops setting the legacy modules in its
built-in profiles (if it ever does). Once a `CAPN_VERSION` includes the fix, remove the ClusterClass
patch from `_render-cluster-manifest` and the `kernel_modules` variable.

## Troubleshooting

- **`make create-mgmt` times out waiting for the cluster**: CAPN v0.9.1 picks the load balancer's
  address from the sorted instance addresses when it first reconciles the `LXCCluster`, then pins it
  in `spec.controlPlaneEndpoint.host`, and it does not prefer IPv4 over IPv6. If the load balancer
  container reports its IPv6 address before its IPv4 address at that moment, the endpoint is set to
  the IPv6 address and the control plane cannot be reached, so the cluster never initializes
  (`timed out waiting for the condition on clusters/mgmt-cluster`). Check with
  `kubectl -n mgmt-ns get cluster mgmt-cluster -o jsonpath='{.spec.controlPlaneEndpoint.host}'` - an
  `fd42:...` address indicates this race. Recovery: `make teardown`, then create the cluster again
  (this is an upstream CAPN issue; see [IPv6 support #174](https://github.com/lxc/cluster-api-provider-incus/issues/174)).
