# kubernetes

Runbooks for local Kubernetes clusters and supporting components. Each subdirectory has its own
`README.md`, `Makefile`, `mise.toml`, and `just.md`.

- [cluster](./cluster) - create local clusters (kind, k3d, kini, vcluster, ...) and manage clusters
  with Cluster API (`via-cluster-api`)
- [storage](./storage) - storage components for clusters (e.g. `local-path-provisioner`)

## Previous Work With Similar Goals

Not necessarily complete or useful, but related:

- https://github.com/ryuheechul/kubeink
- https://github.com/ryuheechul/atlaminitlab
- https://github.com/ryuheechul/k8s-pack
