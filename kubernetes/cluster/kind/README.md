# kubernetes/cluster/kind

[`kind`](https://kind.sigs.k8s.io/) creates a local Kubernetes cluster with Docker or Podman.

Recipes are documented and runnable via [`just.md`](./just.md) (`just -f just.md <recipe>`)
or [`Makefile`](./Makefile) (`make <target>`). Tools are configured via [mise.toml](./mise.toml).

Can be used as the host cluster for [`vcluster`](../vcluster) or
[`vcluster+cluster-api`](../via-cluster-api/vcluster).

## Usage

- `make install` - install tools via `mise install`
- `make doctor` - check mise setup with `mise doctor`
- `make create` - create a kind cluster with Docker (`KIND_CLUSTER_NAME`, default `kind`)
- `make create-podman` - create a kind cluster with Podman
- `make list` - list kind clusters
- `make delete` - delete the kind cluster
