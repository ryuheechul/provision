# kubernetes/cluster/vcluster

[vcluster](https://www.vcluster.com/docs) let you run virtual cluster on top of a cluster.

_Also read [architecture](https://www.vcluster.com/docs/vcluster/overview/architecture)._

A minimal standalone runbook to create a vcluster and connect to it.

## Use cases

- Standalone virtual cluster: `make create`, `make connect` / `make shell`, `make delete`.
- Host for [`vcluster+cluster-api`](../via-cluster-api/vcluster): run `make shell` here to get a shell
  pointed at this vcluster, then run the Cluster API runbook there - vcluster serves as the "host"
  cluster alongside [`kind`](../kind) and [`k3d`](../k3d).

Now we assume that there is a Kubernetes cluster accessible via kubectl,
if not you may checkout [kind](../kind) or [k3d](../k3d).

The host cluster must have a default `StorageClass` (vcluster pods request PVCs and stay `Pending`
without one). `make create` runs `make check-host` first and fails early with a clear message when it
is missing; install one such as
[local-path-provisioner](../../storage/local-path-provisioner) and mark it default.

Necessary tools should be configured via [mise.toml](./mise.toml) and commands configured via
[Makefile](./Makefile).

## Usage

- `make install` - install tools via `mise install`
- `make doctor` - check mise setup with `mise doctor`
- `make check-host` - fail early if the host cluster has no default StorageClass
- `make create` - create vcluster (name/namespace configurable via `CLUSTER_NAME` / `CLUSTER_NAMESPACE`)
- `make connect` - connect to the vcluster and update kubeconfig
- `make shell` - open an interactive shell (`$SHELL`, default `bash`) inside the vcluster
- `make list` - list vclusters in the current kube context
- `make delete` - delete vcluster
