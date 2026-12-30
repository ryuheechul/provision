# vCluster Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

## Configuration & Helpers

```just
set shell := ["bash", "-euo", "pipefail", "-c"]
set export

cluster_name      := env("CLUSTER_NAME", "vcluster")
cluster_namespace := env("CLUSTER_NAMESPACE", "vcluster-ns")

# Default: list available recipes
default:
  @just -f "{{justfile()}}" --list
```

## Create, Connect & Delete

```just
# Fail early when the host cluster has no default StorageClass
check-host:
  #!/usr/bin/env bash
  set -euo pipefail
  default_sc="$(kubectl get storageclass -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}{"\n"}{end}' | awk '$2 == "true" { print $1; exit }')"
  if test -z "$default_sc"; then
    echo "host cluster has no default StorageClass; vcluster pods will stay Pending." >&2
    echo "Install one (e.g. Rancher local-path-provisioner) and mark it default, or use a host cluster that has one." >&2
    exit 1
  fi
  echo "host cluster default StorageClass: $default_sc"

# Create vcluster in its own namespace
create: check-host
  vcluster create "{{cluster_name}}" --namespace "{{cluster_namespace}}" --connect=false

# Connect to vcluster and update kubeconfig
connect:
  # switch back to the host context first in case the previous connection is stale
  vcluster disconnect >/dev/null 2>&1 || true
  vcluster connect "{{cluster_name}}" --namespace "{{cluster_namespace}}"

# Open an interactive shell inside vcluster with its kubeconfig
shell:
  # switch back to the host context first in case the previous connection is stale
  vcluster disconnect >/dev/null 2>&1 || true
  vcluster connect "{{cluster_name}}" --namespace "{{cluster_namespace}}" -- "${SHELL:-bash}"

# List vclusters in the current kube context
list:
  vcluster list

# Delete vcluster
delete:
  vcluster delete "{{cluster_name}}" --namespace "{{cluster_namespace}}"
```
