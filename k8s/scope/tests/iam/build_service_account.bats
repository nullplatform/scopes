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

  export TRACE_LOG="$OUTPUT_DIR/trace.log"
  np_scope_step_begin() { echo "begin $*" >> "$TRACE_LOG"; }
  np_scope_step_end() { echo "end $*" >> "$TRACE_LOG"; }
  export -f np_scope_step_begin np_scope_step_end
}

teardown() {
  rm -rf "$OUTPUT_DIR" 2>/dev/null || true
  unset -f aws gomplate rm kubectl np 2>/dev/null || true
}

# =============================================================================
# Test: IAM disabled builds the scope's own service account, without a role
# =============================================================================
@test "build_service_account: IAM disabled (ENABLED=false) builds nullplatform-scope-<scope id> without a role" {
  export IAM='{"ENABLED":"false"}'
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws
  gomplate() {
    local ctx out
    while [ $# -gt 0 ]; do
      case "$1" in
        -c) ctx="${2#.=}"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    cp "$ctx" "$out"
  }
  export -f gomplate

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, building service account 'nullplatform-scope-test-scope-123' without an IAM role"
  assert_contains "$output" "✅ Service account template built successfully"
  local file="$OUTPUT_DIR/service_account-test-scope-123.yaml"
  assert_equal "$(jq -r .service_account_name "$file")" "nullplatform-scope-test-scope-123"
  assert_equal "$(jq -r .iam_mode "$file")" "none"
  assert_equal "$(jq -r .role_arn "$file")" ""
}

@test "build_service_account: IAM disabled (ENABLED=null) builds the service account without a role" {
  export IAM='{"ENABLED":null}'
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, building service account 'nullplatform-scope-test-scope-123' without an IAM role"
}

@test "build_service_account: IAM not set builds the service account without a role" {
  unset IAM
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, building service account 'nullplatform-scope-test-scope-123' without an IAM role"
}

@test "build_service_account: IAM disabled names the service account with IAM.PREFIX and ignores IAM.MODE" {
  export IAM='{"ENABLED":false,"PREFIX":"other","MODE":"gke"}'
  aws() { echo "aws must not be called" >&2; return 1; }
  kubectl() { echo "kubectl must not be called" >&2; return 1; }
  export -f aws kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, building service account 'other-test-scope-123' without an IAM role"
}

@test "build_service_account: IAM disabled on delete builds the manifest of the scope's service account" {
  export IAM='{"ENABLED":false}'
  export ACTION=delete
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "building service account 'nullplatform-scope-test-scope-123' without an IAM role"
  assert_contains "$output" "✅ Service account template built successfully"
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

@test "build_service_account: get-role AccessDenied reports missing permissions and creates nothing" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export AWS_LOG="$OUTPUT_DIR/aws.log"

  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (AccessDenied) when calling the GetRole operation: User is not authorized to perform: iam:GetRole" >&2
        return 1
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "❌ Failed to find IAM role 'test-prefix-test-scope-123': An error occurred (AccessDenied) when calling the GetRole operation: User is not authorized to perform: iam:GetRole"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The agent is not allowed to read the IAM role"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Grant the agent role iam:GetRole on test-prefix-test-scope-123"
  [[ "$output" != *"does not exist, creating it"* ]] || false
  [[ "$(cat "$AWS_LOG")" != *"create-role"* ]] || false
}

@test "build_service_account: get-role failure other than missing role or permissions points to credentials" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (ExpiredToken) when calling the GetRole operation: The security token included in the request is expired" >&2
        return 254
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to find IAM role 'test-prefix-test-scope-123': An error occurred (ExpiredToken) when calling the GetRole operation: The security token included in the request is expired"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "AWS credentials may not be configured or have expired, or IAM could not be reached"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Check AWS credentials: aws sts get-caller-identity"
  assert_contains "$output" "• Verify the role can be read: aws iam get-role --role-name test-prefix-test-scope-123"
}

# =============================================================================
# Test: Delete action with NoSuchEntity skips service account deletion
# =============================================================================
@test "build_service_account: delete action with NoSuchEntity still builds the manifest to delete the service account" {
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
  assert_contains "$output" "📋 IAM role 'test-prefix-test-scope-123' does not exist, deleting only the service account"
  assert_contains "$output" "✅ Service account template built successfully"
}

_mock_aws_role_created_on_demand() {
  export CLUSTER_NAME="test-cluster"
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  export ROLE_CREATED="$OUTPUT_DIR/role-created"
  export CONTEXT='{
    "k8s_namespace": "test-ns",
    "application": {"id": "app-1", "slug": "test-app"},
    "scope": {"id": "test-scope-123", "slug": "test-scope", "dimensions": null},
    "account": {"id": "acc-1", "slug": "test-account", "organization_id": "org-1"},
    "namespace": {"id": "ns-1", "slug": "test-namespace"}
  }'

  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*)
        if [ -f "$ROLE_CREATED" ]; then
          echo "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/test-prefix-test-scope-123"
          return 0
        fi
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role with name test-prefix-test-scope-123 cannot be found." >&2
        return 254
        ;;
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890" ;;
      *"sts get-caller-identity"*) echo "123456789012" ;;
      *"iam create-role"*)
        : > "$ROLE_CREATED"
        echo '{"Role": {"Arn": "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/test-prefix-test-scope-123"}}'
        ;;
    esac
  }
  export -f aws

  gomplate() {
    local ctx out
    while [ $# -gt 0 ]; do
      case "$1" in
        -c) ctx="${2#.=}"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    cp "$ctx" "$out"
  }
  export -f gomplate
}

@test "build_service_account: a missing IAM role is created and its ARN annotates the service account" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION="create"
  _mock_aws_role_created_on_demand

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "📝 IAM role 'test-prefix-test-scope-123' does not exist, creating it"
  assert_contains "$output" "📝 Creating IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "✅ IAM role created successfully"
  assert_contains "$output" "📝 Building service account template: /templates/service_account.yaml"
  assert_contains "$output" "✅ Service account template built successfully"
  assert_command_order "$AWS_LOG" "iam get-role --role-name test-prefix-test-scope-123" "iam create-role --role-name test-prefix-test-scope-123"
  [[ "$(tail -n 1 "$AWS_LOG")" == "iam get-role --role-name test-prefix-test-scope-123"* ]] || false
  local file="$OUTPUT_DIR/service_account-test-scope-123.yaml"
  assert_equal "$(jq -r .role_arn "$file")" "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/test-prefix-test-scope-123"
  assert_equal "$(jq -r .service_account_name "$file")" "test-prefix-test-scope-123"
  assert_equal "$(cat "$TRACE_LOG")" "begin create-iam-role --title Create IAM role 'test-prefix-test-scope-123'
end 0"
}

@test "build_service_account: a missing IAM role that cannot be created stops the build" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'
  export ACTION="create"
  _mock_aws_role_created_on_demand
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role with name test-prefix-test-scope-123 cannot be found." >&2
        return 254
        ;;
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890" ;;
      *"sts get-caller-identity"*) echo "123456789012" ;;
      *"iam create-role"*)
        echo "An error occurred (AccessDenied) when calling the CreateRole operation" >&2
        return 254
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"; echo NEXT_STEP_RAN'

  assert_equal "$status" "1"
  assert_contains "$output" "📝 IAM role 'test-prefix-test-scope-123' does not exist, creating it"
  assert_contains "$output" "❌ Failed to create IAM role 'test-prefix-test-scope-123': An error occurred (AccessDenied) when calling the CreateRole operation"
  [[ "$output" != *"Service account template built successfully"* ]] || false
  [[ "$output" != *NEXT_STEP_RAN* ]] || false
  [ ! -f "$OUTPUT_DIR/service_account-test-scope-123.yaml" ]
  assert_equal "$(cat "$TRACE_LOG")" "begin create-iam-role --title Create IAM role 'test-prefix-test-scope-123'
end 1"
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

_mock_aws_pod_identity() {
  export CLUSTER_NAME="test-cluster"
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  export ASSOCIATION_ID="${1-}"
  if [ "$(echo "$CONTEXT" | jq -r '.k8s_namespace // ""')" = "" ]; then
    export CONTEXT='{"k8s_namespace":"test-ns","scope":{"id":"123"}}'
  fi
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Role.Tags"*)
        echo '[{"Key":"scope_id","Value":"123"},{"Key":"nullplatform","Value":"true"}]'
        ;;
      *"iam get-role"*)
        echo "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/test-prefix-test-scope-123"
        ;;
      *"eks list-pod-identity-associations"*)
        if [ -n "$ASSOCIATION_ID" ]; then echo "$ASSOCIATION_ID"; else echo "None"; fi
        ;;
      *"eks create-pod-identity-association"*)
        echo '{"association":{"associationId":"a-new"}}'
        ;;
    esac
  }
  export -f aws
}

@test "build_service_account: pod_identity keeps an existing pod identity association" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  _mock_aws_pod_identity "a-123"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for the pod identity association of service account: test-ns/test-prefix-test-scope-123"
  assert_contains "$output" "📋 Pod identity association a-123 exists for service account 'test-ns/test-prefix-test-scope-123'"
  assert_contains "$(cat "$AWS_LOG")" "eks list-pod-identity-associations --cluster-name test-cluster --namespace test-ns --service-account test-prefix-test-scope-123"
  [[ "$(cat "$AWS_LOG")" != *"create-pod-identity-association"* ]] || false
  [ ! -f "$TRACE_LOG" ]
}

@test "build_service_account: pod_identity creates the missing association of an existing role with the role's tags" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  _mock_aws_pod_identity ""

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Pod identity association for 'test-ns/test-prefix-test-scope-123' does not exist, creating it"
  assert_contains "$output" "📝 Creating pod identity association for service account: test-ns/test-prefix-test-scope-123"
  assert_contains "$output" "✅ Pod identity association created successfully"
  assert_contains "$output" "✅ Service account template built successfully"
  association_call="$(grep "eks create-pod-identity-association" "$AWS_LOG")"
  assert_contains "$association_call" "--cluster-name test-cluster --namespace test-ns --service-account test-prefix-test-scope-123"
  assert_contains "$association_call" "--role-arn arn:aws:iam::000000000000:role/nullplatform/custom-scopes/test-prefix-test-scope-123"
  assert_contains "$association_call" '--tags {"scope_id":"123","nullplatform":"true"}'
  assert_equal "$(cat "$TRACE_LOG")" "begin create-pod-identity-association --title Create pod identity association for 'test-prefix-test-scope-123'
end 0"
}

@test "build_service_account: pod_identity fails when the missing association cannot be created" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  _mock_aws_pod_identity ""
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Role.Tags"*) echo '[]' ;;
      *"iam get-role"*) echo "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/test-prefix-test-scope-123" ;;
      *"eks list-pod-identity-associations"*) echo "None" ;;
      *"eks create-pod-identity-association"*)
        echo "An error occurred (AccessDeniedException) when calling the CreatePodIdentityAssociation operation" >&2
        return 254
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"; echo NEXT_STEP_RAN'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to create pod identity association for 'test-ns/test-prefix-test-scope-123': An error occurred (AccessDeniedException) when calling the CreatePodIdentityAssociation operation"
  assert_contains "$output" "The association may already exist or the agent lacks eks:CreatePodIdentityAssociation or iam:PassRole"
  assert_contains "$output" "• Check existing associations: aws eks list-pod-identity-associations --cluster-name test-cluster --namespace test-ns"
  assert_contains "$output" "• Verify the agent role can pass roles under /nullplatform/custom-scopes/"
  [[ "$output" != *NEXT_STEP_RAN* ]] || false
  assert_equal "$(tail -n 1 "$TRACE_LOG")" "end 1"
}

@test "build_service_account: pod_identity fails when the association cannot be looked up" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  _mock_aws_pod_identity ""
  aws() {
    case "$*" in
      *"iam get-role"*) echo "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/test-prefix-test-scope-123" ;;
      *"eks list-pod-identity-associations"*)
        echo "An error occurred (AccessDeniedException) when calling the ListPodIdentityAssociations operation" >&2
        return 254
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to look up the pod identity association of 'test-ns/test-prefix-test-scope-123': An error occurred (AccessDeniedException) when calling the ListPodIdentityAssociations operation"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Grant the agent role eks:ListPodIdentityAssociations on cluster test-cluster"
}

@test "build_service_account: pod_identity on delete does not look up the association" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  export ACTION="delete"
  _mock_aws_pod_identity ""

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  [[ "$(cat "$AWS_LOG")" != *"pod-identity-association"* ]] || false
}

@test "build_service_account: pod_identity leaves the service account without the IRSA annotation" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  render_real_template
  _mock_aws_pod_identity "a-123"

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

gke_setup() {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"gke"}'
  export SCOPE_ID="123"
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  export NP_LOG="$BATS_TEST_TMPDIR/np.log"
  aws() { echo "$*" >> "$AWS_LOG"; return 1; }
  np() { echo "$*" >> "$NP_LOG"; return 1; }
  kubectl() { return 0; }
  export -f aws np kubectl
  render_real_template
}

@test "build_service_account: gke builds the scope's own service account without an IAM role" {
  gke_setup

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM mode is gke, building service account 'np-scope-123' without an IAM role"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
  rendered="$OUTPUT_DIR/service_account-123.yaml"
  assert_equal "$(yq -r '.metadata.name' "$rendered")" "np-scope-123"
  assert_equal "$(yq -r '.metadata.namespace' "$rendered")" "test-ns"
  assert_equal "$(yq -r '.metadata.annotations' "$rendered")" "null"
  assert_equal "$(yq -r '.metadata.labels.application_id' "$rendered")" "42"
  assert_equal "$(yq -r '.metadata.labels.scope_id' "$rendered")" "123"
  assert_equal "$(yq -r '.metadata.labels.scope' "$rendered")" "test-scope"
  assert_equal "$(yq -r '.metadata.labels.environment' "$rendered")" "null"
}

@test "build_service_account: gke gives every scope of the application a service account of its own" {
  gke_setup

  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"

  export SCOPE_ID="456"
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.id = 456 | .scope.slug = "other-scope"')
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"

  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-123.yaml")" "np-scope-123"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-456.yaml")" "np-scope-456"
}

@test "build_service_account: gke ignores IAM.PREFIX and the scope's dimensions" {
  gke_setup
  export IAM='{"ENABLED":"true","PREFIX":"{.account.slug}","MODE":"gke","DIMENSION":"env"}'
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {"environment": "Production", "env": "qa"}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-123.yaml")" "np-scope-123"
}

@test "build_service_account: gke keeps its application_id and scope_id labels over k8s_modifiers labels with those keys" {
  gke_setup
  CONTEXT=$(echo "$CONTEXT" | jq '.k8s_modifiers = {"global": {"labels": {"scope_id": "9", "application_id": "7", "team": "payments"}},
                                                    "service_account": {"labels": {"scope_id": "8"}}}')

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-123.yaml"
  assert_equal "$(grep -c '^    scope_id:' "$rendered")" "1"
  assert_equal "$(grep -c '^    application_id:' "$rendered")" "1"
  assert_equal "$(yq -r '.metadata.labels.scope_id' "$rendered")" "123"
  assert_equal "$(yq -r '.metadata.labels.application_id' "$rendered")" "42"
  assert_equal "$(yq -r '.metadata.labels.team' "$rendered")" "payments"
}

@test "build_service_account: gke reuses the scope's existing service account" {
  gke_setup
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-123 -n test-ns"*) echo '{"metadata":{"labels":{"application_id":"42","scope_id":"123"}}}' ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'np-scope-123' belongs to scope 123 of application 42"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-123.yaml")" "np-scope-123"
}

@test "build_service_account: gke reads the existing service account apart from kubectl warnings" {
  gke_setup
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-123 -n test-ns"*)
        echo "Warning: client version is older than the server" >&2
        echo '{"metadata":{"labels":{"application_id":"42","scope_id":"123"}}}' ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'np-scope-123' belongs to scope 123 of application 42"
}

@test "build_service_account: gke refuses an existing service account labelled for another application or scope" {
  gke_setup
  for labels in '{"application_id":"7","scope_id":"123"}' '{"application_id":"42","scope_id":"456"}' '{}'; do
    export MOCK_LABELS="$labels"
    kubectl() {
      case "$*" in
        "get serviceaccount np-scope-123 -n test-ns"*) echo "{\"metadata\":{\"labels\":$MOCK_LABELS}}" ;;
      esac
    }
    export -f kubectl

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "1"
    assert_contains "$output" "❌ Service account 'test-ns/np-scope-123' already exists with application_id/scope_id labels"
    assert_contains "$output" "not '42 123'"
    assert_contains "$output" "💡 Possible causes:"
    assert_contains "$output" "🔧 How to fix:"
    assert_equal "$(ls "$OUTPUT_DIR")" ""
  done
}

@test "build_service_account: gke fails when it cannot look up the service account" {
  gke_setup
  kubectl() { echo "forbidden"; return 1; }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to look up service account 'test-ns/np-scope-123': forbidden"
}

@test "build_service_account: gke fails on a scope id that is not a number" {
  gke_setup
  export SCOPE_ID="test-scope-123"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Could not name the service account of scope 'test-scope-123': IAM.MODE gke needs a numeric scope id"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "build_service_account: gke on delete deletes the scope's service account without listing the scopes" {
  gke_setup
  export ACTION="delete"
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-123 -n test-ns"*) echo '{"metadata":{"labels":{"application_id":"42","scope_id":"123"}}}' ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_equal "$(yq -r '.metadata.name' "$OUTPUT_DIR/service_account-123.yaml")" "np-scope-123"
  assert_empty "$(cat "$NP_LOG" 2>/dev/null)"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "build_service_account: gke on delete keeps a service account labelled for another application or scope" {
  gke_setup
  export ACTION="delete"
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-123 -n test-ns"*) echo '{"metadata":{"labels":{"application_id":"7","scope_id":"123"}}}' ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping service account 'test-ns/np-scope-123': its application_id/scope_id labels '7 123' are not '42 123'"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "build_service_account: gke on delete of a scope whose service account does not exist deletes nothing" {
  gke_setup
  export ACTION="delete"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Service account 'np-scope-123' does not exist, skipping service account deletion"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "build_service_account: pod_identity creates the missing association of a role without tags" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'
  _mock_aws_pod_identity ""
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Role.Tags"*) echo "null" ;;
      *"iam get-role"*) echo "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/test-prefix-test-scope-123" ;;
      *"eks list-pod-identity-associations"*) echo "None" ;;
      *"eks create-pod-identity-association"*) echo '{"association":{"associationId":"a-new"}}' ;;
    esac
  }
  export -f aws

  run bash -c 'true && { source "$SCRIPT"; } && echo NEXT_STEP'

  assert_equal "$status" "0"
  assert_contains "$(grep "eks create-pod-identity-association" "$AWS_LOG")" '--tags {}'
}

@test "build_service_account: an IAM value that is not a JSON object fails even where set -e is ignored" {
  export IAM='{"ENABLED":'

  run bash -c 'true && { source "$SCRIPT"; } && echo NEXT_STEP'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ IAM is not a valid JSON object"
  assert_contains "$output" "The IAM environment variable of the agent is not valid JSON"
  assert_contains "$output" "Set IAM to a JSON object"
  [[ "$output" != *NEXT_STEP* ]]
}

@test "build_service_account: a context that cannot be written fails even where set -e is ignored" {
  export IAM='{"ENABLED":"false"}'
  export CONTEXT='{"k8s_namespace":"test-ns","scope":{"id":"123"}}'
  export OUTPUT_DIR="$OUTPUT_DIR/missing"

  run bash -c 'true && { source "$SCRIPT"; } && echo NEXT_STEP'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to write the service account context"
  [[ "$output" != *NEXT_STEP* ]]
}

@test "build_service_account: IAM null builds the scope's own service account without a role" {
  export IAM='null'
  export CONTEXT='{"k8s_namespace":"test-ns","scope":{"id":"123"}}'
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "IAM is not enabled, building service account 'nullplatform-scope-test-scope-123' without an IAM role"
}
