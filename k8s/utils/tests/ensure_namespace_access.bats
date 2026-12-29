#!/usr/bin/env bats
# =============================================================================
# Unit tests for ensure_namespace_access - the RoleBinding the ServiceAccount
# creates for itself in a namespace labeled nullplatform=true
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  log() { echo "$2"; }
  export -f log
  np_scope_failure() { echo "$1" >> "$FAILURE_LOG"; }
  export -f np_scope_failure
  sleep() { SECONDS=$((SECONDS + $1)); }
  export -f sleep

  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log" FAILURE_LOG="$BATS_TEST_TMPDIR/failure.log"
  export MANIFEST="$BATS_TEST_TMPDIR/rolebinding.yaml"
  : > "$KUBECTL_LOG"; : > "$FAILURE_LOG"
  export NP_RBAC_CLUSTER_ROLE=scopes-role NP_RBAC_SUBJECT=agents:worker

  # Answers of successive access checks, "yes" or "no"; the last one repeats
  export MOCK_ACCESS="no yes"
  export MOCK_NAMESPACE="apps/true" # <name>/<label>, empty when it does not exist
  export MOCK_CREATE_ERROR=""

  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$*" in
      "auth can-i list secrets -n apps")
        local n answers
        n=$(grep -c "^auth can-i" "$KUBECTL_LOG")
        read -ra answers <<< "$MOCK_ACCESS"
        [ "$n" -le "${#answers[@]}" ] || n=${#answers[@]}
        [ "${answers[$((n - 1))]}" = yes ] ;;
      "get namespace apps --ignore-not-found "*)
        [ -z "${MOCK_NAMESPACE_WARNING:-}" ] || echo "$MOCK_NAMESPACE_WARNING" >&2
        printf '%s' "$MOCK_NAMESPACE" ;;
      "create -n apps -f -")
        cat > "$MANIFEST"
        [ -z "$MOCK_CREATE_ERROR" ] || { echo "$MOCK_CREATE_ERROR" >&2; return 1; } ;;
      *) echo "unexpected kubectl $*" >&2; return 1 ;;
    esac
  }
  export -f kubectl
  source "$BATS_TEST_DIRNAME/../ensure_namespace_access"
}

checks() { grep -c "^auth can-i" "$KUBECTL_LOG"; }

@test "ensure_namespace_access: does nothing unless the chart sets the role" {
  unset NP_RBAC_CLUSTER_ROLE
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  assert_equal "$(cat "$KUBECTL_LOG")" ""
}

@test "ensure_namespace_access: creates nothing when access is already there" {
  MOCK_ACCESS="yes"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  assert_equal "$(cat "$KUBECTL_LOG")" "auth can-i list secrets -n apps"
}

@test "ensure_namespace_access: binds its own role to itself" {
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  assert_contains "$(cat "$KUBECTL_LOG")" "create -n apps -f -"
  assert_equal "$(grep -c 'name: scopes-role$' "$MANIFEST")" "2"
  assert_contains "$(cat "$MANIFEST")" "kind: ClusterRole"
  assert_contains "$(cat "$MANIFEST")" "    namespace: agents
    name: worker"
  assert_contains "$(cat "$MANIFEST")" 'nullplatform.com/namespace-access: "true"'
  assert_equal "$(grep -c 'kind: ServiceAccount' "$MANIFEST")" "1"
}

@test "ensure_namespace_access: needs several checks in a row" {
  MOCK_ACCESS="no yes yes no yes"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  # 1 before creating, 3 until the last "no", 5 in a row
  assert_equal "$(checks)" "9"
}

@test "ensure_namespace_access: a RoleBinding created by another action counts" {
  MOCK_CREATE_ERROR='Error from server (AlreadyExists): rolebindings "scopes-role" already exists'
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
}

@test "ensure_namespace_access: leaves a missing namespace to the caller" {
  MOCK_NAMESPACE=""
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  refute_create
}

refute_create() { ! grep -q "^create" "$KUBECTL_LOG"; }

@test "ensure_namespace_access: refuses a namespace without the label" {
  MOCK_NAMESPACE="apps/"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "1"
  assert_contains "$output" "kubectl label namespace apps nullplatform=true"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceNotManaged"
  refute_create
}

@test "ensure_namespace_access: reports a RoleBinding the cluster rejects" {
  MOCK_CREATE_ERROR="denied by policy"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "1"
  assert_contains "$output" "Could not grant access to namespace 'apps': denied by policy"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceAccessDenied"
}

@test "ensure_namespace_access: fails when access never arrives" {
  MOCK_ACCESS="no"
  K8S_ACCESS_WAIT_SECONDS=5
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "1"
  assert_contains "$output" "No access to namespace 'apps' after waiting 5s for its RoleBinding"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceAccessTimeout"
}

@test "ensure_namespace_access: waits less for a RoleBinding that already existed" {
  MOCK_ACCESS="no"
  MOCK_CREATE_ERROR='Error from server (AlreadyExists): rolebindings "scopes-role" already exists'
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "1"
  assert_contains "$output" "No access to namespace 'apps' after waiting 10s for its RoleBinding"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceAccessTimeout"
}

@test "ensure_namespace_access: waits the full time for a RoleBinding it created" {
  MOCK_ACCESS="no"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "1"
  assert_contains "$output" "No access to namespace 'apps' after waiting 60s for its RoleBinding"
}

@test "ensure_namespace_access: kubectl warnings do not hide the label" {
  export MOCK_NAMESPACE_WARNING="E1218 memcache.go:265] couldn't get current server API group list"
  run ensure_k8s_namespace_access apps
  assert_equal "$status" "0"
  assert_equal "$(grep -c '^create -n apps' "$KUBECTL_LOG")" "1"
  assert_equal "$(cat "$FAILURE_LOG")" ""
}
