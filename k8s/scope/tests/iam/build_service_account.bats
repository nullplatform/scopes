#!/usr/bin/env bats
# =============================================================================
# Unit tests for iam/build_service_account - Service account setup from IAM role
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"

  # Source assertions
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  # Script under test
  export SCRIPT="$BATS_TEST_DIRNAME/../../iam/build_service_account"

  # Default environment variables
  export SCOPE_ID="test-scope-123"
  export OUTPUT_DIR="$(mktemp -d)"
  export SERVICE_ACCOUNT_TEMPLATE="/templates/service_account.yaml"
  export CONTEXT='{"namespace":"test-ns","scope":{"id":"123"}}'

  # Mock aws - default success
  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws

  # Mock gomplate - default success
  gomplate() {
    return 0
  }
  export -f gomplate

  # Mock rm
  rm() {
    return 0
  }
  export -f rm
}

teardown() {
  rm -rf "$OUTPUT_DIR" 2>/dev/null || true
  unset -f aws gomplate rm kubectl np 2>/dev/null || true
}

# =============================================================================
# Test: IAM disabled (ENABLED=false) skips service account setup
# =============================================================================
@test "build_service_account: IAM disabled (ENABLED=false) skips with message" {
  export IAM='{"ENABLED":"false"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping service account setup"
}

# =============================================================================
# Test: IAM disabled (ENABLED=null) skips service account setup
# =============================================================================
@test "build_service_account: IAM disabled (ENABLED=null) skips with message" {
  export IAM='{"ENABLED":null}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping service account setup"
}

# =============================================================================
# Test: IAM not set defaults to empty JSON and skips
# =============================================================================
@test "build_service_account: IAM not set defaults to empty JSON and skips" {
  unset IAM

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping service account setup"
}

# =============================================================================
# Test: Success flow - finds role, builds template
# =============================================================================
@test "build_service_account: success flow verifies all log messages in order" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "📝 Building service account template: /templates/service_account.yaml"
  assert_contains "$output" "✅ Service account template built successfully"
}

# =============================================================================
# Test: Error - aws iam get-role fails (non-delete action)
# =============================================================================
@test "build_service_account: aws iam get-role failure shows error with hints" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (AccessDenied) when calling the GetRole operation" >&2
        return 1
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "❌ Failed to find IAM role 'test-prefix-test-scope-123'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The IAM role may not exist or the agent lacks IAM permissions"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Verify the role exists: aws iam get-role --role-name test-prefix-test-scope-123"
  assert_contains "$output" "• Check IAM permissions for the agent role"
}

# =============================================================================
# Test: Delete action with NoSuchEntity skips service account deletion
# =============================================================================
@test "build_service_account: delete action with NoSuchEntity skips deletion" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION="delete"

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: Role with name test-prefix-test-scope-123 cannot be found." >&2
        return 1
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM role 'test-prefix-test-scope-123' does not exist, skipping service account deletion"
}

# =============================================================================
# Test: Non-delete action with NoSuchEntity fails
# =============================================================================
@test "build_service_account: non-delete action with NoSuchEntity fails with error" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  unset ACTION

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: Role with name test-prefix-test-scope-123 cannot be found." >&2
        return 1
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to find IAM role 'test-prefix-test-scope-123'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The IAM role may not exist or the agent lacks IAM permissions"
  assert_contains "$output" "🔧 How to fix:"
}

# =============================================================================
# Test: Error - gomplate template generation fails
# =============================================================================
@test "build_service_account: gomplate failure shows template error with hints" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  gomplate() {
    echo "Error: template rendering failed" >&2
    return 1
  }
  export -f gomplate

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "📝 Building service account template: /templates/service_account.yaml"
  assert_contains "$output" "❌ Failed to build service account template"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The template file may be missing or contain invalid gomplate syntax"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Verify template exists: ls -la /templates/service_account.yaml"
  assert_contains "$output" "• Check the template is a valid Kubernetes ServiceAccount YAML with correct gomplate expressions"
}

render_real_template() {
  unset -f gomplate
  export SERVICE_ACCOUNT_TEMPLATE="$PROJECT_ROOT/k8s/scope/templates/service-account.yaml.tpl"
  export CONTEXT='{
    "k8s_namespace": "test-ns",
    "k8s_modifiers": {},
    "application": {"id": 42, "slug": "test-app"},
    "scope": {"id": 123, "slug": "test-scope"},
    "account": {"id": 20, "slug": "test-account"},
    "namespace": {"id": 300, "slug": "test-namespace"}
  }'
}

@test "build_service_account: a pattern prefix names the service account from the context" {
  export IAM='{"ENABLED":"true","PREFIX":"{.account.slug}-{.namespace.slug}"}'
  export CONTEXT='{"k8s_namespace":"test-ns","account":{"slug":"acme"},"namespace":{"slug":"payments"},"scope":{"id":"123"}}'
  kubectl() { return 0; }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: acme-payments-test-scope-123"
}

@test "build_service_account: a pattern prefix keeps the name of the scope's existing service account" {
  export IAM='{"ENABLED":"true","PREFIX":"{.account.slug}-{.namespace.slug}"}'
  export CONTEXT='{"k8s_namespace":"test-ns","account":{"slug":"acme"},"namespace":{"slug":"renamed"},"scope":{"id":"123"}}'
  kubectl() {
    case "$*" in
      "get serviceaccounts -n test-ns -l scope_id=test-scope-123"*) printf '%s' "acme-payments-test-scope-123" ;;
    esac
  }
  export -f kubectl
  aws() {
    case "$*" in
      *"iam get-role"*"scope_id"*) echo "test-scope-123" ;;
      *"iam get-role"*) echo "arn:aws:iam::123456789012:role/acme-payments-test-scope-123" ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: acme-payments-test-scope-123"
}

@test "build_service_account: irsa annotates the service account with the role ARN" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  render_real_template

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(yq -r '.metadata.annotations["eks.amazonaws.com/role-arn"]' "$rendered")" "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
  assert_equal "$(yq -r '.metadata.name' "$rendered")" "test-prefix-test-scope-123"
}

@test "build_service_account: pod_identity leaves the service account without the IRSA annotation" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  render_real_template

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(yq -r '.metadata.annotations' "$rendered")" "null"
  assert_equal "$(yq -r '.metadata.name' "$rendered")" "test-prefix-test-scope-123"
  assert_equal "$(yq -r '.metadata.labels.scope_id' "$rendered")" "123"
}

@test "build_service_account: a prefix that cannot be rendered fails before looking up the role" {
  export IAM='{"ENABLED":"true","PREFIX":"{.account.slug | ascii}"}'
  export CONTEXT='{"k8s_namespace":"test-ns","scope":{"id":"123"}}'
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  kubectl() { return 0; }
  aws() { echo "$*" >> "$AWS_LOG"; }
  export -f kubectl aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Could not render the IAM role name from prefix '{.account.slug | ascii}'"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "build_service_account: gke builds the application and environment service account without an IAM role or scope labels" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"gke"}'
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  aws() { echo "$*" >> "$AWS_LOG"; return 1; }
  kubectl() { return 0; }
  export -f aws kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "Production"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM mode is gke, building service account 'np-42-production' without an IAM role"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(yq -r '.metadata.name' "$rendered")" "np-42-production"
  assert_equal "$(yq -r '.metadata.namespace' "$rendered")" "test-ns"
  assert_equal "$(yq -r '.metadata.annotations' "$rendered")" "null"
  assert_equal "$(yq -r '.metadata.labels.application_id' "$rendered")" "42"
  assert_equal "$(yq -r '.metadata.labels.environment' "$rendered")" "production"
  assert_equal "$(yq -r '.metadata.labels.scope_id' "$rendered")" "null"
  assert_equal "$(yq -r '.metadata.labels.scope' "$rendered")" "null"
}

@test "build_service_account: gke renders the same service account for every scope of the application in the environment" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  kubectl() { return 0; }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')
  first="$OUTPUT_DIR/first.yaml"

  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  cp "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml" "$first"

  export SCOPE_ID="other-scope-456"
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.id = 456 | .scope.slug = "other-scope"')
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"

  assert_equal "$(cat "$OUTPUT_DIR/service_account-other-scope-456.yaml")" "$(cat "$first")"
}

@test "build_service_account: gke keeps its application_id and environment labels over k8s_modifiers labels with those keys" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  kubectl() { return 0; }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}
    | .k8s_modifiers = {"global": {"labels": {"environment": "prd", "application_id": "7", "team": "payments"}},
                        "service_account": {"labels": {"environment": "other"}}}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(grep -c '^    environment:' "$rendered")" "1"
  assert_equal "$(grep -c '^    application_id:' "$rendered")" "1"
  assert_equal "$(yq -r '.metadata.labels.environment' "$rendered")" "production"
  assert_equal "$(yq -r '.metadata.labels.application_id' "$rendered")" "42"
  assert_equal "$(yq -r '.metadata.labels.team' "$rendered")" "payments"
}

@test "build_service_account: gke reuses an existing service account of the same application and environment" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  kubectl() {
    case "$*" in
      "get serviceaccount np-42-production -n test-ns"*) echo '{"metadata":{"labels":{"application_id":"42","environment":"production"}}}' ;;
    esac
  }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'np-42-production' belongs to application 42 in environment 'production'"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml")" "np-42-production"
}

@test "build_service_account: gke reads the existing service account apart from kubectl warnings" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  kubectl() {
    case "$*" in
      "get serviceaccount np-42-production -n test-ns"*)
        echo "Warning: client version is older than the server" >&2
        echo '{"metadata":{"labels":{"application_id":"42","environment":"production"}}}' ;;
    esac
  }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'np-42-production' belongs to application 42 in environment 'production'"
}

@test "build_service_account: gke refuses an existing service account labelled for another application or environment" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')
  for labels in '{"application_id":"7","environment":"production"}' '{"application_id":"42","environment":"staging"}' '{}'; do
    export MOCK_LABELS="$labels"
    kubectl() {
      case "$*" in
        "get serviceaccount np-42-production -n test-ns"*) echo "{\"metadata\":{\"labels\":$MOCK_LABELS}}" ;;
      esac
    }
    export -f kubectl

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "1"
    assert_contains "$output" "❌ Service account 'test-ns/np-42-production' already exists with application_id/environment labels"
    assert_contains "$output" "not '42 production'"
    assert_contains "$output" "💡 Possible causes:"
    assert_contains "$output" "🔧 How to fix:"
    assert_equal "$(ls "$OUTPUT_DIR")" ""
  done
}

@test "build_service_account: gke fails when it cannot look up the service account" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  kubectl() { echo "forbidden"; return 1; }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to look up service account 'test-ns/np-42-production': forbidden"
}

@test "build_service_account: gke names the service account after the dimension set in IAM.DIMENSION" {
  export IAM='{"ENABLED":"true","MODE":"gke","DIMENSION":"env"}'
  kubectl() { return 0; }
  export -f kubectl
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production", "env": "qa"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(yq -r '.metadata.name' "$rendered")" "np-42-qa"
  assert_equal "$(yq -r '.metadata.labels.environment' "$rendered")" "qa"
}

@test "build_service_account: gke fails when the scope has no environment dimension" {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  render_real_template

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Could not name the service account of scope test-scope-123: IAM.MODE gke needs the scope's 'environment' dimension"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

gke_delete_setup() {
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  export ACTION="delete"
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  export NP_LOG="$BATS_TEST_TMPDIR/np.log"
  export MOCK_SA_LABELS='{"application_id":"42","environment":"production"}'
  aws() { echo "$*" >> "$AWS_LOG"; return 1; }
  kubectl() {
    case "$*" in
      "get serviceaccount np-42-production -n test-ns"*) echo "{\"metadata\":{\"labels\":$MOCK_SA_LABELS}}" ;;
    esac
  }
  np() {
    echo "$*" >> "$NP_LOG"
    if [[ -n "${MOCK_NP_ERROR:-}" ]]; then echo "$MOCK_NP_ERROR"; return 1; fi
    echo "$MOCK_SCOPES"
  }
  export -f aws kubectl np
  render_real_template
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "production"}')
}

@test "build_service_account: gke on delete of the last scope of the application in the environment deletes the service account" {
  gke_delete_setup
  export MOCK_SCOPES='{"results":[
    {"id":123,"status":"deleting","dimensions":{"environment":"production"}},
    {"id":7,"status":"deleted","dimensions":{"environment":"production"}},
    {"id":8,"status":"active","dimensions":{"environment":"staging"}},
    {"id":9,"status":"active","dimensions":{}}]}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 No other scope of application 42 in 'production' is left, deleting service account 'np-42-production'"
  assert_contains "$(cat "$NP_LOG")" "scope list --application-id 42 --all --limit 200 --format json"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml")" "np-42-production"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "build_service_account: gke on delete keeps the service account while another scope of the application in the environment is left" {
  gke_delete_setup
  for other in '{"id":456,"status":"active","dimensions":{"environment":"Production"}}' \
               '{"id":456,"status":"creating","dimensions":{"environment":"production"}}' \
               '{"id":456,"status":"failed","dimensions":{"environment":"production"}}'; do
    export MOCK_SCOPES="[{\"id\":123,\"status\":\"deleting\",\"dimensions\":{\"environment\":\"production\"}},$other]"

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "0"
    assert_contains "$output" "📋 Keeping service account 'np-42-production': scopes 456 of application 42 in 'production' still use it"
    assert_equal "$(ls "$OUTPUT_DIR")" ""
  done
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "build_service_account: gke on delete keeps the service account when the scopes cannot be listed" {
  gke_delete_setup
  export MOCK_NP_ERROR="session expired"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping service account 'np-42-production': could not tell whether other scopes of application 42 in 'production' use it: session expired"
  assert_contains "$output" "• Check that the agent can run: np scope list --application-id 42"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "build_service_account: gke on delete keeps the service account when the scope list is not understood" {
  gke_delete_setup
  for scopes in 'not json' '{"items":[]}'; do
    export MOCK_SCOPES="$scopes"

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "0"
    assert_contains "$output" "⚠️  Keeping service account 'np-42-production': could not tell whether other scopes"
    assert_equal "$(ls "$OUTPUT_DIR")" ""
  done
}

@test "build_service_account: gke on delete keeps the service account when a listed scope has no dimensions" {
  gke_delete_setup
  for other in '{"id":456,"status":"active"}' '{"id":456,"status":"active","dimensions":null}'; do
    export MOCK_SCOPES="[{\"id\":123,\"status\":\"deleting\",\"dimensions\":{\"environment\":\"production\"}},$other]"

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "0"
    assert_contains "$output" "⚠️  Keeping service account 'np-42-production': could not tell whether other scopes of application 42 in 'production' use it"
    assert_contains "$output" "scope 456 has no dimensions"
    assert_equal "$(ls "$OUTPUT_DIR")" ""
  done
}

@test "build_service_account: gke on delete keeps a service account labelled for another application or environment" {
  gke_delete_setup
  export MOCK_SCOPES='[]'
  export MOCK_SA_LABELS='{"application_id":"7","environment":"production"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping service account 'test-ns/np-42-production': its application_id/environment labels '7 production' are not '42 production'"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "build_service_account: gke on delete of a scope without the dimension deletes nothing" {
  gke_delete_setup
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  IAM mode is gke and the scope's 'environment' dimension cannot name a service account: nothing to delete"
  assert_empty "$(cat "$NP_LOG" 2>/dev/null)"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}


# =============================================================================
# Per-scope service account (service_account_enabled) — rendered with the real
# template, read from CONTEXT.service_account (not from env vars).
# =============================================================================
sa_context() {
  local enabled="$1" name="$2"
  jq -n --argjson enabled "$enabled" --arg name "$name" '{
    k8s_namespace: "apps-ns",
    account: {slug: "acc", id: 1},
    application: {slug: "app", id: 2},
    namespace: {slug: "ns", id: 3},
    scope: {slug: "scope-a", id: 4},
    k8s_modifiers: {},
    service_account: {enabled: $enabled, name: $name}
  }'
}

use_real_render() {
  unset -f gomplate rm
  export SERVICE_ACCOUNT_TEMPLATE="$PROJECT_ROOT/k8s/scope/templates/service-account.yaml.tpl"
  export SA_FILE="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  # aws must not be reached on the non-IAM path
  aws() { echo "aws called: $*" >&2; return 1; }
  export -f aws
  # Default: the service account does not exist yet
  kubectl() {
    echo "kubectl $*" >> "$BATS_TEST_TMPDIR/kubectl.log"
    [[ " $* " == *" --ignore-not-found "* ]] && return 0
    echo "Error from server (NotFound): serviceaccounts \"$4\" not found" >&2
    return 1
  }
  export -f kubectl
}

# live_sa <scope_id-label|""> : the service account exists, labeled with that scope_id (none when empty)
live_sa() {
  export LIVE_SCOPE_ID="$1"
  kubectl() {
    if [ -n "$LIVE_SCOPE_ID" ]; then
      jq -n --arg id "$LIVE_SCOPE_ID" '{kind:"ServiceAccount",metadata:{name:"app-acc-sa",labels:{scope_id:$id}}}'
    else
      echo '{"kind":"ServiceAccount","metadata":{"name":"app-acc-sa"}}'
    fi
  }
  export -f kubectl
}

@test "build_service_account: IAM off + SA on renders the per-scope service account without role annotation" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_file_exists "$SA_FILE"
  run yq -r '.metadata.name' "$SA_FILE"
  assert_equal "$output" "app-acc-sa"
  run yq -r '.metadata.namespace' "$SA_FILE"
  assert_equal "$output" "apps-ns"
  run yq -r '.metadata.labels.scope_id + "," + .metadata.labels.application_id + "," + .metadata.labels.namespace_id + "," + .metadata.labels.account_id' "$SA_FILE"
  assert_equal "$output" "4,2,3,1"
  run yq -r '.metadata | has("annotations")' "$SA_FILE"
  assert_equal "$output" "false"
  run grep -c "eks.amazonaws.com/role-arn" "$SA_FILE"
  assert_equal "$output" "0"
  run yq -r '.automountServiceAccountToken' "$SA_FILE"
  assert_equal "$output" "true"
}

@test "build_service_account: IAM off + SA on does not call aws" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  [[ "$output" != *"aws called"* ]] || false
}

@test "build_service_account: IAM off + SA off renders nothing (unchanged behavior)" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context false "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping service account setup"
  assert_file_not_exists "$SA_FILE"
  run find "$OUTPUT_DIR" -type f
  assert_empty "$output"
}

@test "build_service_account: a CONTEXT without service_account renders nothing" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT='{"k8s_namespace":"apps-ns"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: reads the service account from CONTEXT, not from SERVICE_ACCOUNT_* env vars" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export SERVICE_ACCOUNT_ENABLED=true
  export SERVICE_ACCOUNT_NAME_RESOLVED=from-env
  export CONTEXT="$(sa_context false "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_file_not_exists "$SA_FILE"
}


@test "build_service_account: SA enabled with an empty name fails" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Service account is enabled but its name is empty"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: IAM on renders the IAM service account with the role annotation" {
  unset -f gomplate rm
  export SERVICE_ACCOUNT_TEMPLATE="$PROJECT_ROOT/k8s/scope/templates/service-account.yaml.tpl"
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export CONTEXT="$(sa_context false "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  SA_FILE="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  run yq -r '.metadata.name' "$SA_FILE"
  assert_equal "$output" "test-prefix-test-scope-123"
  run yq -r '.metadata.annotations["eks.amazonaws.com/role-arn"]' "$SA_FILE"
  assert_equal "$output" "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
}

@test "build_service_account: SERVICE_ACCOUNT_MODE=per-scope-only leaves the IAM service account to the scope workflows" {
  use_real_render
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export SERVICE_ACCOUNT_MODE=per-scope-only
  export CONTEXT="$(sa_context false "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  [[ "$output" != *"aws called"* ]] || false
  assert_contains "$output" "📋 IAM service account is managed by the scope workflows, skipping"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: SERVICE_ACCOUNT_MODE=per-scope-only still renders the per-scope service account" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export SERVICE_ACCOUNT_MODE=per-scope-only
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  run yq -r '.metadata.name' "$SA_FILE"
  assert_equal "$output" "app-acc-sa"
}

# =============================================================================
# Ownership by the scope_id label (per-scope path only)
# =============================================================================
@test "build_service_account: absent service account is looked up read-only and rendered" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_file_exists "$SA_FILE"
  run cat "$BATS_TEST_TMPDIR/kubectl.log"
  assert_equal "$output" "kubectl get serviceaccount app-acc-sa -n apps-ns -o json --ignore-not-found"
}

@test "build_service_account: service account owned by this scope is rendered" {
  use_real_render
  live_sa 4
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  run yq -r '.metadata.labels.scope_id' "$SA_FILE"
  assert_equal "$output" "4"
}

@test "build_service_account: service account owned by another scope fails on create" {
  use_real_render
  live_sa 99
  export IAM='{"ENABLED":false}'
  export ACTION=create
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Service account 'app-acc-sa' in namespace 'apps-ns' belongs to scope 99"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" '• Make the name unique per scope, e.g. include ${np.scope_id} in security.service_account_name'
  assert_contains "$output" "• To share a service account deliberately, pre-create it in the namespace without a scope_id label"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: service account owned by another scope fails on the deployment ensure step" {
  use_real_render
  live_sa 99
  export IAM='{"ENABLED":false}'
  export ACTION=create SERVICE_ACCOUNT_MODE=per-scope-only
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "belongs to scope 99"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: unlabeled service account is used as-is with a warning" {
  use_real_render
  live_sa ""
  export IAM='{"ENABLED":false}'
  export ACTION=create
  export CONTEXT="$(sa_context true app-acc-sa)"
  # the warning must survive a logger that filters debug and info
  log() { case "$1" in debug|info) return 0 ;; esac; echo "$1: $2"; }
  export -f log

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "warn: ⚠️  Using existing unmanaged service account 'app-acc-sa' in namespace 'apps-ns' as-is (no scope_id label: never modified or deleted by this scope)"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: delete renders the service account owned by this scope" {
  use_real_render
  live_sa 4
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  run yq -r '.metadata.name' "$SA_FILE"
  assert_equal "$output" "app-acc-sa"
}

@test "build_service_account: delete leaves a foreign service account in place" {
  use_real_render
  live_sa 99
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "is not owned by scope 4, leaving it in place"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: delete leaves an unlabeled service account in place" {
  use_real_render
  live_sa ""
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: delete of an absent service account renders nothing" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'app-acc-sa' does not exist in namespace 'apps-ns', nothing to delete"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: a kubectl error other than NotFound fails" {
  use_real_render
  kubectl() { echo "error: You must be logged in to the server (Unauthorized)" >&2; return 1; }
  export -f kubectl
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to read service account 'app-acc-sa' in namespace 'apps-ns': error: You must be logged in to the server (Unauthorized)"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "🔧 How to fix:"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: the IAM path never looks up the service account with kubectl" {
  use_real_render
  aws() { echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"; }
  export -f aws
  kubectl() { echo "kubectl called" >&2; return 1; }
  export -f kubectl
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export CONTEXT="$(sa_context false "")"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  [[ "$output" != *"kubectl called"* ]] || false
}

@test "build_service_account: a kubectl warning on stderr does not corrupt the ownership lookup" {
  use_real_render
  kubectl() {
    echo "Warning: kubectl client version is newer than the server" >&2
    jq -n '{kind:"ServiceAccount",metadata:{name:"app-acc-sa",labels:{scope_id:"4"}}}'
  }
  export -f kubectl
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  run yq -r '.metadata.labels.scope_id' "$SA_FILE"
  assert_equal "$output" "4"
}

@test "build_service_account: any non-zero kubectl exit is an error, even with NotFound on stderr" {
  use_real_render
  kubectl() {
    echo 'Error from server (NotFound): namespaces "apps-ns" not found' >&2
    return 1
  }
  export -f kubectl
  export IAM='{"ENABLED":false}'
  export ACTION=create
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to read service account 'app-acc-sa' in namespace 'apps-ns'"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: delete with a kubectl read error warns and succeeds without deleting" {
  use_real_render
  kubectl() { echo "error: You must be logged in to the server (Unauthorized)" >&2; return 1; }
  export -f kubectl
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"
  log() { case "$1" in debug|info) return 0 ;; esac; echo "$1: $2"; }
  export -f log

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "warn: ⚠️  Could not read service account 'app-acc-sa' in namespace 'apps-ns' (error: You must be logged in to the server (Unauthorized)); leaving it in place, it may be orphaned"
  [[ "$output" != *"❌"* ]] || false
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: the lookup temp file is removed on success and on error" {
  use_real_render
  export TMPDIR="$BATS_TEST_TMPDIR/tmp" && mkdir -p "$TMPDIR"
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(ls -A "$TMPDIR")" ""

  kubectl() { echo "boom" >&2; return 1; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
  assert_equal "$(ls -A "$TMPDIR")" ""
}

@test "build_service_account: the rendering context file is removed when gomplate fails" {
  use_real_render
  gomplate() { echo "Error: template rendering failed" >&2; return 1; }
  export -f gomplate
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_file_not_exists "$OUTPUT_DIR/context-$SCOPE_ID.json"
}

@test "build_service_account: empty scope id fails on create without looking up or rendering" {
  use_real_render
  export IAM='{"ENABLED":false}'
  export ACTION=create
  export CONTEXT="$(sa_context true app-acc-sa | jq '.scope.id = null')"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Scope id is missing from the context, cannot decide who owns service account 'app-acc-sa'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "🔧 How to fix:"
  assert_file_not_exists "$SA_FILE"
  assert_file_not_exists "$BATS_TEST_TMPDIR/kubectl.log"
}

@test "build_service_account: empty scope id on delete leaves an unlabeled service account in place" {
  use_real_render
  live_sa ""
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa | jq '.scope.id = ""')"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Scope id is missing from the context, leaving service account 'app-acc-sa' in place"
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: IAM and per-scope SA both enabled fails on scope create" {
  use_real_render
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION=create
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ IAM and service_account_enabled are both enabled for this scope"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "• Disable security.iam_enabled or security.service_account_enabled in scope-configurations"
  [[ "$output" != *"aws called"* ]] || false
  assert_file_not_exists "$SA_FILE"
}

@test "build_service_account: IAM and per-scope SA both enabled fails on the deployment ensure step" {
  use_real_render
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION=create SERVICE_ACCOUNT_MODE=per-scope-only
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ IAM and service_account_enabled are both enabled for this scope"
}

@test "build_service_account: IAM and per-scope SA both enabled does not block scope delete" {
  use_real_render
  aws() { echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"; }
  export -f aws
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION=delete
  export CONTEXT="$(sa_context true app-acc-sa)"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  run yq -r '.metadata.name' "$SA_FILE"
  assert_equal "$output" "test-prefix-test-scope-123"
}
