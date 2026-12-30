# kind Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

[`kind`](https://kind.sigs.k8s.io/) creates a local Kubernetes cluster with Docker or Podman.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

cluster_name := env("KIND_CLUSTER_NAME", "kind")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list
```

## Create, List & Delete

```just
# Create kind cluster with Docker
create:
  kind create cluster --name "{{cluster_name}}"

# Create kind cluster with Podman
create-podman:
  KIND_EXPERIMENTAL_PROVIDER=podman kind create cluster --name "{{cluster_name}}"

# List kind clusters
list:
  kind get clusters

# Delete kind cluster
delete:
  kind delete cluster --name "{{cluster_name}}"
```
