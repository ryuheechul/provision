# local-path-provisioner Provisioning Runbook

This file doubles as documentation and an executable task runner via [`just`](https://github.com/casey/just) (`just -f just.md <recipe>`) or `make <target>`.

[local-path-provisioner](https://github.com/rancher/local-path-provisioner) provides a default dynamic `StorageClass` backed by local host paths.

## Install & Uninstall

```just
# Install local-path-provisioner and mark its StorageClass as default
install:
  kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/master/deploy/local-path-storage.yaml
  kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
  kubectl rollout status deployment/local-path-provisioner -n local-path-storage --timeout=120s

# Remove local-path-provisioner and its resources
uninstall:
  kubectl delete -f https://raw.githubusercontent.com/rancher/local-path-provisioner/master/deploy/local-path-storage.yaml --ignore-not-found
```
