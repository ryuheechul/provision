# kini Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

[`kini`](https://capn.linuxcontainers.org/kini/introduction.html) runs local Kubernetes clusters using Incus (or Canonical LXD) containers as nodes - a kind-compatible CLI that needs no Docker.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

# kind has no incus provider; its "docker" provider just shells out to a CLI named `docker`,
# which kini shadows with its own shim (so every call goes to Incus). Force it because the
# shim prints "docker version kini" instead of "Docker version", so kind's docker
# auto-detection fails and would fall back to podman/nerdctl when either is installed
export KIND_EXPERIMENTAL_PROVIDER := "docker"

cluster_name := env("KINI_CLUSTER_NAME", "kini")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list
```

## Create, List & Delete

```just
# kind's docker provider asks docker for network subnets whenever proxy variables are set, and the
# kini shim does not implement `docker network inspect`. Unset the no-proxy variables so kind never
# takes that code path (they are harmless to unset for kini, which talks to Incus over its socket).

# Create kini cluster (nodes are Incus containers)
create:
  env -u NO_PROXY -u no_proxy kini kind create cluster --name "{{cluster_name}}"

# List kini clusters
list:
  env -u NO_PROXY -u no_proxy kini kind get clusters

# List nodes of the kini cluster
nodes:
  env -u NO_PROXY -u no_proxy kini kind get nodes --name "{{cluster_name}}"

# Delete kini cluster
delete:
  env -u NO_PROXY -u no_proxy kini kind delete cluster --name "{{cluster_name}}"
```
