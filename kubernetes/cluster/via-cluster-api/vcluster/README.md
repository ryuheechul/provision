# kubernetes/cluster/via-cluster-api/vcluster

[vcluster](https://www.vcluster.com/docs) let you run virtual cluster on top of a cluster.

```mermaid
flowchart LR
    subgraph before["Before pivot (make create-workload)"]
        HC["host cluster<br/>(kind / k3d / standalone vcluster)"]
        M["mgmt-cluster (vcluster)"]
        W["workload-cluster (vcluster)<br/>managed by CAPV in the host cluster"]
        HC --> M
        HC --> W
    end
    subgraph after["After pivot (make move)"]
        HC2["host cluster"]
        M2["mgmt-cluster (vcluster)<br/>CAPI + CAPV controllers"]
        W2["workload-cluster (vcluster)<br/>recreated inside mgmt-cluster"]
        HC2 --> M2
        M2 --> W2
    end
    M -->|"make move"| M2
```

Now we assume that there is a Kubernetes cluster accessible via kubectl. The host cluster can be:

- [`kind`](../../kind) - create one with its runbook
- [`k3d`](../../k3d) - create one with its runbook
- a standalone [`vcluster`](../../vcluster) - run `make shell` there to get a shell pointed at it
- any other Kubernetes cluster accessible via kubectl

The host cluster must have a default `StorageClass`: vcluster pods request a PVC and stay `Pending`
without one. `make check-host` verifies this and `create-mgmt`/`create-wl` fail early if it is
missing. On a bare cluster (for example, the CAPN workload cluster from
[`on-incus`](../on-incus)), install one such as
[local-path-provisioner](../../../storage/local-path-provisioner) and mark it as default yourself.
When targeting another cluster, point `KUBECONFIG` at its kubeconfig.

Necessary tools should be configured via [mise.toml](./mise.toml) and commands configured via
[Makefile](./Makefile) (`make install` runs `mise install`; `make doctor` checks your mise setup).



## Create a "Management" Cluster

`make create-mgmt` uses `vcluster` CLI to create a cluster

## Create a "Workload" Cluster via cluster-api

[cluster-api](https://cluster-api.sigs.k8s.io/) (or CAPI) another way to create and manage clusters
inclusing vcluster.

Here are the steps:
1. Init `clusterctl` with vcluster "infrastructure" provider
  - [`clusterctl` quick start](https://cluster-api.sigs.k8s.io/user/quick-start)
2. Create a workload vcluster cluster with `clusterctl` and apply with `kubectl`
3. Initialize target with an [operator](https://cluster-api.sigs.k8s.io/user/quick-start-operator.html)
  - cli would work too but using operator to demonstrate another (production or day 2 ops friendly) way
4. Pivot: Move managing with `clusterctl move --to-kubeconfig=<mgmt-kubeconfig>` from host cluster
   to mgmt (v)cluster
   - **Limitation**: this is not a live migration. The vcluster infrastructure provider (CAPV) can only host
     vclusters in the management cluster where it runs ([provider README](https://github.com/loft-sh/cluster-api-provider-vcluster#installation-instructions);
     see also issues [#6](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/6) and
     [#88](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/88)). Since `clusterctl move` only moves
     CAPI objects, the pivot removes the host-side workload vcluster and lets CAPV in mgmt (v)cluster provision a
     fresh workload vcluster inside it. Workloads or data deployed before the move are lost.
5. Teardown:
	- Delete workload-cluster via CAPI (kubectl delete cluster workload-cluster inside mgmt-cluster).
	- Manually delete mgmt-cluster (vcluster delete mgmt-cluster on host cluster).
	- You may delete the host cluster (e.g. `kind delete cluster`) if no longer needed.

### Workflow
- assume `make create-mgmt` ran from previous step
- `make create-workload` will init cluster-api and create a workload cluster
- `make install-capi` will prepare mgmt cluster to function as CAPI using operator
- `make move` will move the management of workload cluster from host cluster to mgmt (v)cluster.
  Because CAPV can only manage vclusters in its own management cluster, this removes the host-side
  workload vcluster and recreates it inside mgmt (v)cluster. There is no live migration - workloads
  deployed before the move are lost.
- `make teardown` will clean things up (except for the deletion of host cluster itself)
- use `make provision` to do everything except `teardown`

## Move / Pivot Limitation

`clusterctl move` only changes which management cluster owns the CAPI objects (`Cluster`, provider CRs, linked secrets and ownerRefs). It does not move or relocate the workload cluster or its data. With a typical CAPI provider (e.g. AWS/Azure), the workload cluster keeps running and the target management cluster's provider reconciles or deletes the same external infrastructure.

This does not work with CAPV because it deploys the workload vcluster as a Helm release inside the management cluster where CAPV runs, and its Helm client only talks to that cluster. CAPV inside `mgmt-cluster` cannot see or adopt the host-side workload vcluster release. Remote host cluster support is not implemented ([provider README](https://github.com/loft-sh/cluster-api-provider-vcluster#installation-instructions), issues [#6](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/6) and [#88](https://github.com/loft-sh/cluster-api-provider-vcluster/issues/88)).

Therefore `make move` is not a live migration: it destroys the host-side workload vcluster and lets CAPV inside `mgmt-cluster` create a fresh one. Workloads/data deployed before the move are lost, and `make deploy-nginx` must run after `make move`. Two-vcluster setups do not avoid this because each vcluster is a separate API server with separate backing storage. Keeping the workload vcluster alive would require CAPV remote-host support or provider-level adoption of existing Helm releases, neither of which exists today.

Once the workload vcluster is re-homed inside `mgmt-cluster`, `make teardown-wl` (CAPI `Cluster` deletion) tears it down correctly. Also note that on the host, `vcluster list` only shows `mgmt-cluster` after the move; `workload-cluster` is nested inside `mgmt-cluster` and can be seen with `just -f just.md list-vclusters`.
