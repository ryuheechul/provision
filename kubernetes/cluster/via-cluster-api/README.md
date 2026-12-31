# kubernetes/cluster/via-cluster-api

Runbooks for clusters managed with [Cluster API](https://cluster-api.sigs.k8s.io/). Each subdirectory
is self-contained (`Makefile`, `mise.toml`, `just.md`) and follows the same `make install` / `make <recipe>`
workflow.

The directory names describe what the Cluster API provider targets:

- [`vcluster`](./vcluster) - the
  [vCluster provider](https://github.com/loft-sh/cluster-api-provider-vcluster) creates virtual
  clusters on top of an existing Kubernetes host. It has no `on-` prefix because the underlying
  infrastructure is abstracted away by that host cluster.
- [`on-incus`](./on-incus) - infrastructure provider
  ([CAPN](https://capn.linuxcontainers.org/)) creates real cluster nodes as Incus containers. The
  `on-<infra>` prefix means the provider needs external infrastructure (future: `on-proxmox`, ...).

In both cases the management cluster can be self-managed and additional clusters are created from it,
but the infrastructure requirements differ: `on-incus` needs an Incus server, while `vcluster`
needs a host Kubernetes cluster (with a default `StorageClass`).
