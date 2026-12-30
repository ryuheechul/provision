# kubernetes/cluster/k3d

[`k3d`](https://k3d.io/) runs k3s clusters in Docker or Podman containers - a local, experiment-friendly
alternative to running native k3s.

Recipes are documented and runnable via [`just.md`](./just.md) (`just -f just.md <recipe>`)
or [`Makefile`](./Makefile) (`make <target>`). Tools are configured via [mise.toml](./mise.toml).

Can be used as the host cluster for [`vcluster`](../vcluster) or
[`vcluster+cluster-api`](../via-cluster-api/vcluster), alongside [`kind`](../kind).

## Usage

- `make install` - install tools via `mise install`
- `make doctor` - check mise setup with `mise doctor`
- `make create` - create a k3d cluster (`K3D_CLUSTER_NAME`, default `k3d`)
- `make list` - list k3d clusters
- `make delete` - delete the k3d cluster
