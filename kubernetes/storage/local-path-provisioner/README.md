# kubernetes/storage/local-path-provisioner

[local-path-provisioner](https://github.com/rancher/local-path-provisioner) provides dynamic local
storage for Kubernetes by creating hostPath-based PersistentVolumes on the node where a pod is
scheduled. It is useful on local development clusters and bare clusters that do not ship a default
`StorageClass`.

## Motivation

Most local and bare clusters have no cloud CSI driver, but many workloads (including vcluster, which
needs a PVC for its control plane) assume a default `StorageClass` exists. Installing this provides
that default so PVCs bind immediately, matching the "it just works" storage experience of
kind/k3s without requiring any external storage infrastructure.

## Prior art

This is the same approach used by other local-cluster tools:

- [kind](https://kind.sigs.k8s.io/docs/user/configuration/#storage) includes a
  `local-path-provisioner` as its default `StorageClass`
- [k3s](https://docs.k3s.io/storage) ships Rancher's `local-path-provisioner` by default
- [kini](../../cluster/kini) also seeds the kind default storage class for its local clusters

Recipes are documented and runnable via [`just.md`](./just.md) (`just -f just.md <recipe>`)
or [`Makefile`](./Makefile) (`make <target>`). Tools are configured via [mise.toml](./mise.toml).

## Prerequisites

A Kubernetes cluster accessible via kubectl.

## Usage

- `make install` - install local-path-provisioner, mark its `local-path` StorageClass as default, and
  wait for rollout
- `make uninstall` - remove the local-path-provisioner manifest

The provisioner uses local paths on a single node; it is intended for local or bare development
clusters, not for production storage.
