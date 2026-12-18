#!/usr/bin/env bats
# =============================================================================
# Unit tests for list_objects - label lookups across the namespaces where scopes
# run, for ServiceAccounts with and without cluster-wide permissions
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  export STATE="$BATS_TEST_TMPDIR/state" FAILURE_LOG="$BATS_TEST_TMPDIR/failure.log"
  mkdir -p "$STATE/bound"
  : > "$STATE/log"; : > "$FAILURE_LOG"
  export NP_RBAC_CLUSTER_ROLE=scopes-role NP_RBAC_SUBJECT=agents:worker NP_RBAC_REQUIRED_CHECKS=1
  export MOCK_NAMESPACES="alpha beta"   # labeled namespaces
  export MOCK_BIND_ERROR="" MOCK_LIST_ERROR="" MOCK_NAMESPACES_ERROR=""
  touch "$STATE/bound/alpha" "$STATE/bound/beta"

  np_scope_failure() { echo "$1" >> "$FAILURE_LOG"; }
  export -f np_scope_failure

  kubectl() {
    echo "$*" >> "$STATE/log"
    local ns
    case "$*" in
      "get namespaces -l nullplatform=true "*)
        [ -z "$MOCK_NAMESPACES_ERROR" ] || { echo "$MOCK_NAMESPACES_ERROR" >&2; return 1; }
        printf '%s\n' $MOCK_NAMESPACES ;;
      "get pods -A -l app=x -o name") echo cluster-wide ;;
      "get pods -n "*)
        ns="$4"
        [ -z "$MOCK_LIST_ERROR" ] || [ "$ns" != beta ] || { echo "$MOCK_LIST_ERROR" >&2; return 1; }
        [ -e "$STATE/bound/$ns" ] || { echo "pods is forbidden" >&2; return 1; }
        echo "pod-in-$ns" ;;
      "auth can-i list secrets -n "*) [ -e "$STATE/bound/$6" ] ;;
      "get namespace "*) printf '%s/true' "$3" ;;
      "create rolebinding "*)
        [ -z "$MOCK_BIND_ERROR" ] || { echo "$MOCK_BIND_ERROR" >&2; return 1; }
        touch "$STATE/bound/$5" ;;
      *) echo "unexpected kubectl $*" >&2; return 1 ;;
    esac
  }
  export -f kubectl
  source "$BATS_TEST_DIRNAME/../list_objects"
}

@test "list_objects: one call for every namespace with cluster-wide permissions" {
  unset NP_RBAC_CLUSTER_ROLE NP_RBAC_SUBJECT
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "cluster-wide"
  assert_equal "$(cat "$STATE/log")" "get pods -A -l app=x -o name"
}

@test "list_objects: lists each labeled namespace, in order" {
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "pod-in-alpha
pod-in-beta"
  ! grep -q -- ' -A ' "$STATE/log"
}

@test "list_objects: prints nothing when no namespace is labeled" {
  MOCK_NAMESPACES=""
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" ""
}

@test "list_objects: leaves out the ServiceAccount's own namespace" {
  MOCK_NAMESPACES="agents alpha"
  run k8s_list_objects pods app=x -o name
  assert_equal "$output" "pod-in-alpha"
  ! grep -q -- '-n agents' "$STATE/log"
}

@test "list_objects: more namespaces than parallel calls" {
  MOCK_NAMESPACES="$(seq -f 'n%02g' 1 25 | tr '\n' ' ')"
  for n in $MOCK_NAMESPACES; do touch "$STATE/bound/$n"; done
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "$(seq -f 'pod-in-n%02g' 1 25)"
}

@test "list_objects: gets access to a labeled namespace it never used" {
  rm "$STATE/bound/beta"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "pod-in-alpha
pod-in-beta"
}

@test "list_objects: skips a namespace that refuses the RoleBinding" {
  rm "$STATE/bound/beta"
  MOCK_BIND_ERROR="ValidatingAdmissionPolicy 'x' with binding 'x' denied request: reserved"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "pod-in-alpha"
  assert_equal "$(cat "$FAILURE_LOG")" ""
}

@test "list_objects: skips a namespace being deleted" {
  rm "$STATE/bound/beta"
  MOCK_BIND_ERROR="unable to create new content in namespace beta because it is being terminated"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "pod-in-alpha"
}

@test "list_objects: fails when the RoleBinding cannot be created for another reason" {
  rm "$STATE/bound/beta"
  MOCK_BIND_ERROR="connection refused"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "1"
  assert_contains "$output" "connection refused"
}

@test "list_objects: fails, printing no objects, when one namespace cannot be read" {
  MOCK_LIST_ERROR="etcdserver: request timed out"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "1"
  assert_equal "$output" "etcdserver: request timed out"
}

@test "list_objects: fails when the namespaces cannot be listed" {
  MOCK_NAMESPACES_ERROR="namespaces is forbidden"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "1"
  assert_contains "$output" "namespaces is forbidden"
}

@test "list_objects: skips a namespace where a webhook refuses the RoleBinding" {
  rm "$STATE/bound/beta"
  MOCK_BIND_ERROR='admission webhook "policy.example.com" denied the request: not allowed'
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "pod-in-alpha"
}

@test "list_objects: an invalid K8S_LIST_PARALLELISM falls back to the default" {
  K8S_LIST_PARALLELISM=abc source "$BATS_TEST_DIRNAME/../list_objects"
  assert_equal "$K8S_LIST_PARALLELISM" "10"
  run k8s_list_objects pods app=x -o name
  assert_equal "$status" "0"
  assert_equal "$output" "$(printf 'pod-in-alpha\npod-in-beta')"
}
