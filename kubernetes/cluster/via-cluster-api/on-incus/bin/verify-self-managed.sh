#!/usr/bin/env bash
# Verify mgmt-cluster is managing itself: controllers, CAPI objects and leases live in it.
# Called by the verify-self-managed recipe in just.md.
set -uo pipefail

K=(kubectl --kubeconfig="$CLUSTER_KUBECONFIG")
fail=0

echo "== mgmt-cluster nodes"
nodes="$("${K[@]}" get nodes --no-headers 2>&1 || true)"
echo "$nodes"
if test -z "$nodes"; then
  echo "FAIL: could not list mgmt-cluster nodes" >&2
  fail=1
elif ! echo "$nodes" | awk '$2 != "Ready" { exit 1 }'; then
  echo "FAIL: not all mgmt-cluster nodes are Ready" >&2
  fail=1
fi

echo "== controllers running inside mgmt-cluster"
for ns in capi-system capi-kubeadm-bootstrap-system capi-kubeadm-control-plane-system capn-system cert-manager; do
  pods="$("${K[@]}" -n "$ns" get pods --no-headers \
    -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,NODE:.spec.nodeName 2>/dev/null || true)"
  if test -z "$pods"; then
    echo "FAIL: no controller pods in $ns" >&2
    fail=1
  elif ! echo "$pods" | awk '$2 != "Running" { exit 1 }'; then
    echo "FAIL: not all controller pods in $ns are Running" >&2
    fail=1
  else
    echo "$pods" | awk -v ns="$ns" '{ printf "  %-36s %-60s %s\n", ns, $1, $3 }'
  fi
done

echo "== CAPI topology in mgmt-cluster"
if ! clusterctl --config "$CLUSTERCTL_CONFIG" --kubeconfig="$CLUSTER_KUBECONFIG" \
  describe cluster "$CLUSTER" -n "$CLUSTER_NAMESPACE"; then
  echo "FAIL: could not describe cluster from the mgmt-cluster" >&2
  fail=1
fi

echo "== identity secret moved into mgmt-cluster"
if ! "${K[@]}" -n "$CLUSTER_NAMESPACE" get secret "$IDENTITY_SECRET" --show-labels; then
  echo "FAIL: identity secret $IDENTITY_SECRET missing in $CLUSTER_NAMESPACE" >&2
  fail=1
fi

echo "== controller leader leases"
for lease in "capi-system/controller-leader-election-capi" "capn-system/controller-leader-election-capn"; do
  ns="${lease%%/*}"
  name="${lease##*/}"
  if ! "${K[@]}" -n "$ns" get lease "$name" --no-headers 2>/dev/null; then
    echo "FAIL: lease $lease not found in mgmt-cluster" >&2
    fail=1
  fi
done

echo "== bootstrap cluster ($BOOTSTRAP_CONTEXT) has no CAPI controllers"
if kubectl config get-contexts "$BOOTSTRAP_CONTEXT" >/dev/null 2>&1; then
  for ns in capi-system capn-system; do
    if kubectl --context "$BOOTSTRAP_CONTEXT" -n "$ns" get deploy,pods --no-headers 2>/dev/null | grep -q .; then
      echo "FAIL: bootstrap cluster still has workloads in $ns" >&2
      fail=1
    else
      echo "  no workloads in $ns"
    fi
  done
  if kubectl --context "$BOOTSTRAP_CONTEXT" -n "$CLUSTER_NAMESPACE" get cluster --no-headers 2>/dev/null | grep -q .; then
    echo "FAIL: bootstrap cluster still has a Cluster object in $CLUSTER_NAMESPACE" >&2
    fail=1
  else
    echo "  no Cluster objects in $CLUSTER_NAMESPACE"
  fi
else
  echo "  skipped: context $BOOTSTRAP_CONTEXT not in kubeconfig (bootstrap already deleted?)"
fi

echo "== recent capn-controller-manager activity in mgmt-cluster"
"${K[@]}" -n capn-system logs deploy/capn-controller-manager --since=1h --tail=5 2>&1 \
  | grep -v 'Feature gate' | cut -c1-160 || true

if test "$fail" -ne 0; then
  echo "FAILED: mgmt-cluster does not look self-managed (see FAIL lines above)" >&2
  exit 1
fi
echo "OK: mgmt-cluster is managing itself"
