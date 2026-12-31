# kubernetes/cluster

- [kind](./kind) - run a local k8s cluster with docker or podman (host option)
- [k3d](./k3d) - run k3s clusters in docker or podman (host option)
- [vcluster](./vcluster) - run virtual clusters on top of a cluster (standalone or host option)
- [kini](./kini) - run local k8s clusters as Incus containers (kind-compatible CLI, no Docker) (host option)
- [via-cluster-api](./via-cluster-api) - manage clusters with Cluster API (naming explained in its README)
  - [vcluster](./via-cluster-api/vcluster) - manage k8s vclusters with Cluster API (use case of vcluster, with kind, k3d, or vcluster as host)
  - [on-incus](./via-cluster-api/on-incus) - create and self-manage a k8s cluster on Incus with Cluster API

Native k3s is not covered yet: running it locally for experiments means a root/server setup (or an
experimental rootless systemd setup), so use [k3d](./k3d) for an experiment-friendly local k3s cluster.

## Tooling

Each directory's `Makefile` includes:

- `make install` - install tools declared in that directory's `mise.toml` via `mise install`
- `make doctor` - check your mise setup with `mise doctor`

Run these in the relevant directory before using `make <recipe>`.

