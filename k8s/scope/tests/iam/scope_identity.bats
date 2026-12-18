#!/usr/bin/env bats
# =============================================================================
# Unit tests for iam/scope_identity - publishes the service account the scope
# runs as (IAM.MODE gke or azure, any IAM.IDENTITY) in the attributes of the
# scope's service
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  np_scope_output() { echo "output $1 $2"; }
  export -f log np_scope_output

  export SCRIPT="$BATS_TEST_DIRNAME/../../iam/scope_identity"
  export IAM='{"ENABLED":true,"MODE":"gke","IDENTITY":"scope"}'
  export CONTEXT='{"k8s_namespace": "apps", "application": {"id": 42}, "scope": {"id": 123, "dimensions": {"environment": "Production"}}}'
  export NP_LOG="$(mktemp)"
  np() {
    echo "$*" >> "$NP_LOG"
    case "$1 $2" in
      "scope read") echo '{"id":123,"instance_id":"svc-123"}' ;;
      *) echo '{}' ;;
    esac
  }
  export -f np
}

teardown() {
  rm -f "$NP_LOG"
}

@test "scope_identity: IAM.IDENTITY application publishes the service account shared by the environment" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" 'service patch --id svc-123 --body {"attributes":{"scope_identity":{"namespace":"apps","name":"np-42-production"}}}'
}

@test "scope_identity: skips IAM modes without a Kubernetes service account identity" {
  export IAM='{"ENABLED":true,"MODE":"irsa","IDENTITY":"scope"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_empty "$(cat "$NP_LOG")"
}

@test "scope_identity: a service account that cannot be named only warns" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  export CONTEXT='{"k8s_namespace": "apps", "application": {"id": 42}, "scope": {"id": 123, "dimensions": {}}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "Could not resolve the service account of scope 123"
  assert_equal "$(grep -c -- "service patch" "$NP_LOG")" "0"
}

@test "scope_identity: azure publishes the managed identity's principal with the service account" {
  source "$BATS_TEST_DIRNAME/azure_arm_mock.bash"
  azure_mock_setup
  export IAM='{"ENABLED":true,"MODE":"azure","IDENTITY":"scope","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'
  azure_mock_route GET '/userAssignedIdentities/np-scope-123\?' 200 \
    '{"id":"/subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-scope-123","tags":{"application_id":"42","scope_id":"123"},"properties":{"clientId":"client-9","principalId":"principal-9"}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  body=$(grep '^service patch --id svc-123' "$NP_LOG" | sed 's/^service patch --id svc-123 --body //; s/ --format json$//')
  assert_equal "$(echo "$body" | jq -c .attributes.scope_identity)" \
    '{"namespace":"apps","name":"np-scope-123","principal_id":"principal-9","client_id":"client-9","resource_id":"/subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-scope-123"}'
}

@test "scope_identity: azure with IAM.IDENTITY application publishes the shared managed identity" {
  source "$BATS_TEST_DIRNAME/azure_arm_mock.bash"
  azure_mock_setup
  export IAM='{"ENABLED":true,"MODE":"azure","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'
  azure_mock_route GET '/userAssignedIdentities/np-42-production\?' 200 \
    '{"id":"/subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production","tags":{"application_id":"42","environment":"production"},"properties":{"clientId":"client-7","principalId":"principal-7"}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  body=$(grep '^service patch --id svc-123' "$NP_LOG" | sed 's/^service patch --id svc-123 --body //; s/ --format json$//')
  assert_equal "$(echo "$body" | jq -c '.attributes.scope_identity | {name, principal_id, client_id}')" \
    '{"name":"np-42-production","principal_id":"principal-7","client_id":"client-7"}'
}

@test "scope_identity: azure publishes nothing when the managed identity cannot be read" {
  source "$BATS_TEST_DIRNAME/azure_arm_mock.bash"
  azure_mock_setup
  export IAM='{"ENABLED":true,"MODE":"azure","IDENTITY":"scope","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "Could not read managed identity 'np-scope-123'"
  assert_equal "$(grep -c -- "service patch" "$NP_LOG")" "0"
}

@test "scope_identity: skips when IAM is not enabled" {
  export IAM='{"ENABLED":false,"MODE":"gke","IDENTITY":"scope"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_empty "$(cat "$NP_LOG")"
}

@test "scope_identity: publishes scope_identity on the scope's service and nothing else" {
  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" 'service patch --id svc-123 --body {"attributes":{"scope_identity":{"namespace":"apps","name":"np-scope-123"}}}'
  assert_equal "$(grep -c -- "link" "$NP_LOG")" "0"
  assert_contains "$output" 'output scope_identity {"namespace":"apps","name":"np-scope-123"}'
}

@test "scope_identity: a scope without a service only warns" {
  np() { echo "$*" >> "$NP_LOG"; echo '{"id":123}'; }
  export -f np

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "Could not find the service of scope 123"
  assert_equal "$(grep -c -- "service patch" "$NP_LOG")" "0"
}

@test "scope_identity: a failure to publish the identity only warns" {
  np() {
    echo "$*" >> "$NP_LOG"
    case "$1 $2" in
      "scope read") echo '{"id":123,"instance_id":"svc-123"}' ;;
      "service patch") echo "invalid attributes"; return 1 ;;
    esac
  }
  export -f np

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "Could not publish the identity of scope 123: invalid attributes"
}
