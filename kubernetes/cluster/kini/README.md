# kubernetes/cluster/kini

[`kini`](https://capn.linuxcontainers.org/kini/introduction.html) runs local Kubernetes clusters using
Incus (or Canonical LXD) containers as nodes. It is a `kind`-compatible CLI that swaps Docker out for
Incus, so it needs no Docker daemon and its nodes share the Incus network.

Recipes are documented and runnable via [`just.md`](./just.md) (`just -f just.md <recipe>`)
or [`Makefile`](./Makefile) (`make <target>`). Tools are configured via [mise.toml](./mise.toml).

Can be used as the bootstrap (or host) cluster for [`incus+cluster-api`](../via-cluster-api/on-incus), and
sits alongside [`kind`](../kind) and [`k3d`](../k3d) as a local Kubernetes cluster option. This
runbook installs kini from a small fork (see [Patched kini build](#patched-kini-build)) so it also
runs on kernels that do not ship legacy iptables modules.

## Prerequisites

An Incus server usable through the `incus` CLI by your user (i.e. the local remote is trusted, and
the current project has a usable profile/network/storage). `kini` reads the same Incus client
configuration as the `incus` CLI (`KINI_REMOTE` picks the remote; default is the current one).

## Usage

- `make install` - install tools via `mise install`
- `make doctor` - check mise setup with `mise doctor`
- `make create` - create a kini cluster (`KINI_CLUSTER_NAME`, default `kini`)
- `make list` - list kini clusters
- `make nodes` - list nodes of the kini cluster
- `make delete` - delete the kini cluster

## Patched kini build

CAPN's embedded profiles set `linux.kernel_modules` on every node, including legacy iptables modules
(`ip_tables`, `ip6_tables`, `iptable_raw`). Recent nftables-only kernels, such as NixOS' default
kernel, no longer ship those modules (`CONFIG_NETFILTER_XTABLES_LEGACY` is unset), and Incus aborts
instance start when a listed module cannot be loaded. Kubernetes networking works over nftables via
`iptables-nft` wrappers without them.

To avoid asking hosts to provide those modules, [mise.toml](./mise.toml) installs `kini` with mise's
`go` backend from [ryuheechul/cluster-api-provider-incus](https://github.com/ryuheechul/cluster-api-provider-incus)
(branch `deep-patch`). That branch drops the legacy modules from all five embedded profiles
(`kind`, `unprivileged-kind`, `kubeadm`, `unprivileged`, `unprivileged-lxd`) and renames the Go
module path to the fork so `go install` accepts it. `patch-1` in the fork holds only the profiles
change, for a future upstream PR. The patch lives in that fork; this repo has no local patch file.
Stop using the fork once upstream CAPN removes the modules.

`mise.toml` pins a pseudo-version of the `deep-patch` branch. After pushing new commits to that
branch, resolve the new version with:

```sh
mise exec -- go list -m -json github.com/ryuheechul/cluster-api-provider-incus@deep-patch
```

and update the version in `mise.toml`, then `make install`. Note the Go build does not set the
version ldflag, so `kini version` prints `dev`.

## Configuration

`kini` is configured with environment variables (`kind` takes the rest through `kini kind ...`):

- `KINI_MODE` - `oci` (default on Incus) or `lxc`. We stick with the default `oci`: it runs the same
  `kindest/node` images and `kindnetd` CNI as kind, so it is the closest to pure kind. `lxc` mode uses
  CAPN's pre-built kubeadm images instead and supports only single-node clusters (see the
  [compatibility notes](https://capn.linuxcontainers.org/kini/explanation/compatibility.html#lxc-and-oci-instances)).
- `KINI_UNPRIVILEGED` - `true` launches unprivileged containers instead of privileged ones.
- `KINI_REMOTE` - Incus remote to use (defaults to the current one).

See the [configuration reference](https://capn.linuxcontainers.org/kini/reference/configuration.html)
for the rest.

## Troubleshooting

- **Instance start fails loading legacy kernel modules**: stock kini/CAPN profiles list
  `ip_tables`, `ip6_tables` and `iptable_raw`, which nftables-only kernels (e.g. NixOS' default) no
  longer ship, so Incus reports e.g. `Failed to load kernel module 'ip_tables': ... Module ip_tables
  not found in directory ...` and aborts start. This runbook avoids it by installing `kini` from
  the patched fork (see [Patched kini build](#patched-kini-build)); no host `modprobe` override or
  kernel rebuild is needed. CAPN-managed clusters created by
  [`incus+cluster-api`](../via-cluster-api/on-incus) use a ClusterClass override for their own machines.
- **`proxy setup error: failed to get subnets`**: when proxy variables (`HTTP_PROXY`, `HTTPS_PROXY`,
  `NO_PROXY`, ...) are set, kind asks docker for the network subnets via `docker network inspect`,
  which the kini shim does not implement. Unset proxy variables for the kini invocation (the
  [`just.md`](./just.md) recipes already do).
- **kind picks podman/nerdctl instead of kini**: the shim reports `docker version kini`, which does not
  satisfy kind's `Docker version` auto-detection check, so kind falls back to whatever else it finds. The
  recipes force the provider with `KIND_EXPERIMENTAL_PROVIDER=docker`; do the same when running
  `kini kind ...` by hand. Note the value `docker` is kind's provider name for the CLI it invokes -
  kini shadows that `docker` command with its Incus-backed shim, so no real Docker is used or needed
  (there is no incus provider in kind itself).
