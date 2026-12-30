# k3d Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

[`k3d`](https://k3d.io/) runs k3s clusters in Docker or Podman containers.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

cluster_name := env("K3D_CLUSTER_NAME", "k3d")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list
```

## Create, List & Delete

```just
# Create k3d cluster (k3s in Docker/Podman)
create:
  k3d cluster create "{{cluster_name}}"

# List k3d clusters
list:
  k3d cluster list

# Delete k3d cluster
delete:
  k3d cluster delete "{{cluster_name}}"
```
