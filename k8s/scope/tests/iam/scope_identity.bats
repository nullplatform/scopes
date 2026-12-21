#!/usr/bin/env bats
# =============================================================================
# Unit tests for iam/scope_identity - the scope publishes the service account
# and the IAM role it runs as in its service's attributes
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$BATS_TEST_DIRNAME/../../iam/scope_identity"
  export CONTEXT='{"k8s_namespace":"payments","scope":{"id":"123456","instance_id":"11111111-2222-3333-4444-555555555555"}}'
  export IAM='{"ENABLED":true,"PREFIX":"nullplatform-scopes"}'

  export NP_LOG="$BATS_TEST_TMPDIR/np.log"
  : > "$NP_LOG"
  np() { echo "$*" >> "$NP_LOG"; echo '{}'; }
  export -f np
  np_scope_output() { echo "output:$1=$2"; }
  export -f np_scope_output
  aws() {
    case "$*" in
      *"iam get-role --role-name nullplatform-scopes-123456"*)
        echo "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123456" ;;
      *) return 1 ;;
    esac
  }
  export -f aws
}

@test "scope_identity: IAM disabled publishes nothing" {
  export IAM='{"ENABLED":false}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_empty "$(cat "$NP_LOG")"
}

@test "scope_identity: gke mode is left to its own step" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_empty "$(cat "$NP_LOG")"
}

@test "scope_identity: irsa publishes the service account and the role in the scope's service" {
  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" 'service patch --id 11111111-2222-3333-4444-555555555555 --body {"attributes":{"scope_identity":{"namespace":"payments","name":"nullplatform-scopes-123456","role_arn":"arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123456"}}}'
  assert_contains "$output" "✅ Published scope identity payments/nullplatform-scopes-123456"
  assert_contains "$output" 'output:scope_identity={"namespace":"payments","name":"nullplatform-scopes-123456"'
}

@test "scope_identity: pod_identity publishes the same fields" {
  export IAM='{"ENABLED":true,"MODE":"pod_identity","PREFIX":"nullplatform-scopes"}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" '"role_arn":"arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123456"'
}

@test "scope_identity: on a deployment the namespace comes from K8S_NAMESPACE" {
  export CONTEXT='{"scope":{"id":"123456","instance_id":"11111111-2222-3333-4444-555555555555"}}'
  export K8S_NAMESPACE="apps"
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" '"namespace":"apps"'
}

@test "scope_identity: the service is looked up when the context has no instance id" {
  export CONTEXT='{"k8s_namespace":"payments","scope":{"id":"123456"}}'
  np() {
    echo "$*" >> "$NP_LOG"
    case "$*" in
      "scope read --id 123456"*) echo '{"instance_id":"99999999-2222-3333-4444-555555555555"}' ;;
      *) echo '{}' ;;
    esac
  }
  export -f np
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_LOG")" "service patch --id 99999999-2222-3333-4444-555555555555"
}

@test "scope_identity: a scope without a service only warns" {
  export CONTEXT='{"k8s_namespace":"payments","scope":{"id":"123456"}}'
  np() { echo "$*" >> "$NP_LOG"; return 1; }
  export -f np
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not find the service of scope 123456"
  [[ "$(cat "$NP_LOG")" != *"service patch"* ]]
}

@test "scope_identity: a role that cannot be read only warns and publishes nothing" {
  aws() { return 254; }
  export -f aws
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not read IAM role 'nullplatform-scopes-123456'"
  [[ "$(cat "$NP_LOG")" != *"service patch"* ]]
}

@test "scope_identity: a failed publish only warns" {
  np() { echo "$*" >> "$NP_LOG"; echo "forbidden"; return 1; }
  export -f np
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not publish the identity of scope 123456: forbidden"
}

@test "scope_identity: leaves the shell options of the next steps as they were" {
  run bash -c 'before="$-:$SHELLOPTS"; source "$SCRIPT"; [ "$-:$SHELLOPTS" = "$before" ] && echo options:same; false; echo next-step-ran'
  assert_equal "$status" "0"
  assert_contains "$output" "options:same"
  assert_contains "$output" "next-step-ran"
}
