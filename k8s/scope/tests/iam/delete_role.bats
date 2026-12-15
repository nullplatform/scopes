#!/usr/bin/env bats
# =============================================================================
# Unit tests for iam/delete_role - IAM role deletion with policy cleanup
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"

  # Source assertions
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  # Script under test
  export SCRIPT="$BATS_TEST_DIRNAME/../../iam/delete_role"

  # Default environment variables
  export SCOPE_ID="test-scope-123"
  export SERVICE_ACCOUNT_NAME="test-prefix-test-scope-123"

  # Mock aws - default success
  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
        ;;
      *"iam detach-role-policy"*)
        return 0
        ;;
      *"iam list-role-policies"*)
        echo "inline-policy-1"
        ;;
      *"iam delete-role-policy"*)
        return 0
        ;;
      *"iam delete-role"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws
}

teardown() {
  unset -f aws 2>/dev/null || true
}

# =============================================================================
# Test: IAM disabled (ENABLED=false) skips role deletion
# =============================================================================
@test "delete_role: IAM disabled (ENABLED=false) skips with message" {
  export IAM='{"ENABLED":"false"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping role deletion"
}

# =============================================================================
# Test: IAM disabled (ENABLED=null) skips role deletion
# =============================================================================
@test "delete_role: IAM disabled (ENABLED=null) skips with message" {
  export IAM='{"ENABLED":null}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping role deletion"
}

# =============================================================================
# Test: IAM not set defaults to empty JSON and skips
# =============================================================================
@test "delete_role: IAM not set defaults to empty JSON and skips" {
  unset IAM

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM is not enabled, skipping role deletion"
}

# =============================================================================
# Test: Role not found (NoSuchEntity) skips deletion
# =============================================================================
@test "delete_role: role not found with NoSuchEntity skips deletion" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role with name test-prefix-test-scope-123 cannot be found." >&2
        return 1
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "📋 IAM role 'test-prefix-test-scope-123' does not exist, skipping role deletion"
}

# =============================================================================
# Test: Error - get-role fails (not NoSuchEntity)
# =============================================================================
@test "delete_role: get-role failure (not NoSuchEntity) shows error with hints" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "An error occurred (AccessDenied) when calling the GetRole operation: Access denied" >&2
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
# Test: Success flow - detach policies, delete inline, delete role
# =============================================================================
@test "delete_role: success flow detaches managed policies, deletes inline, deletes role" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Looking for IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "📝 Detaching managed policies..."
  assert_contains "$output" "📋 Detaching policy: arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
  assert_contains "$output" "✅ Detached policy: arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
  assert_contains "$output" "📝 Deleting inline policies..."
  assert_contains "$output" "📋 Deleting inline policy: inline-policy-1"
  assert_contains "$output" "✅ Deleted inline policy: inline-policy-1"
  assert_contains "$output" "📝 Deleting IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "✅ IAM role deletion completed"
}

# =============================================================================
# Test: Success flow with multiple managed policies
# =============================================================================
@test "delete_role: detaches multiple managed policies" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo -e "arn:aws:iam::aws:policy/Policy1\tarn:aws:iam::aws:policy/Policy2"
        ;;
      *"iam detach-role-policy"*)
        return 0
        ;;
      *"iam list-role-policies"*)
        echo ""
        ;;
      *"iam delete-role"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Detaching managed policies..."
  assert_contains "$output" "📋 Detaching policy: arn:aws:iam::aws:policy/Policy1"
  assert_contains "$output" "✅ Detached policy: arn:aws:iam::aws:policy/Policy1"
  assert_contains "$output" "📋 Detaching policy: arn:aws:iam::aws:policy/Policy2"
  assert_contains "$output" "✅ Detached policy: arn:aws:iam::aws:policy/Policy2"
}

# =============================================================================
# Test: Success flow with multiple inline policies
# =============================================================================
@test "delete_role: deletes multiple inline policies" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo ""
        ;;
      *"iam list-role-policies"*)
        echo -e "inline-1\tinline-2"
        ;;
      *"iam delete-role-policy"*)
        return 0
        ;;
      *"iam delete-role"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Deleting inline policy: inline-1"
  assert_contains "$output" "✅ Deleted inline policy: inline-1"
  assert_contains "$output" "📋 Deleting inline policy: inline-2"
  assert_contains "$output" "✅ Deleted inline policy: inline-2"
}

# =============================================================================
# Test: No policies to detach or delete
# =============================================================================
@test "delete_role: no policies proceeds directly to role deletion" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo ""
        ;;
      *"iam list-role-policies"*)
        echo ""
        ;;
      *"iam delete-role"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Detaching managed policies..."
  assert_contains "$output" "📝 Deleting inline policies..."
  assert_contains "$output" "📝 Deleting IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "✅ IAM role deletion completed"
}

# =============================================================================
# Test: Role deletion fails
# =============================================================================
@test "delete_role: role deletion failure logs warning but does not fail" {
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  aws() {
    case "$*" in
      *"iam get-role"*)
        echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo ""
        ;;
      *"iam list-role-policies"*)
        echo ""
        ;;
      *"iam delete-role"*)
        echo "An error occurred (DeleteConflict)" >&2
        return 1
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Deleting IAM role: test-prefix-test-scope-123"
  assert_contains "$output" "⚠️  Failed to delete IAM role 'test-prefix-test-scope-123'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The role may still have attached policies, instance profiles, or was already deleted"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Check attached policies: aws iam list-attached-role-policies --role-name test-prefix-test-scope-123"
  assert_contains "$output" "• Check instance profiles: aws iam list-instance-profiles-for-role --role-name test-prefix-test-scope-123"
  assert_contains "$output" "✅ IAM role deletion completed"
}

recording_aws() {
  export AWS_LOG="$(mktemp)"
  export MOCK_TRUSTED_SERVICE="${1:-None}"
  export MOCK_ASSOCIATIONS="${2:-}"
  export CLUSTER_NAME="test-cluster"
  export CONTEXT='{"k8s_namespace": "test-ns"}'
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Principal.Service"*) echo "$MOCK_TRUSTED_SERVICE" ;;
      *"iam get-role"*) echo "arn:aws:iam::123456789012:role/$SERVICE_ACCOUNT_NAME" ;;
      *"eks list-pod-identity-associations"*) echo "$MOCK_ASSOCIATIONS" ;;
      *"iam list-attached-role-policies"*) echo "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess" ;;
      *) return 0 ;;
    esac
  }
  export -f aws
}

@test "delete_role: a pattern prefix deletes the role named after the scope's service account" {
  recording_aws
  export IAM='{"ENABLED":"true","PREFIX":"{.account.slug}-{.namespace.slug}"}'
  export SERVICE_ACCOUNT_NAME="acme-payments-test-scope-123"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Deleting IAM role: acme-payments-test-scope-123"
  assert_contains "$(cat "$AWS_LOG")" "iam delete-role --role-name acme-payments-test-scope-123"
}

@test "delete_role: a role trusted by EKS Pod Identity has its associations deleted before the role" {
  recording_aws "pods.eks.amazonaws.com" "a-abc123	a-def456"
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Deleting pod identity associations of service account: test-ns/test-prefix-test-scope-123"
  assert_contains "$output" "✅ Deleted pod identity association: a-abc123"
  assert_contains "$output" "✅ Deleted pod identity association: a-def456"
  log_text="$(cat "$AWS_LOG")"
  assert_contains "$log_text" "eks list-pod-identity-associations --cluster-name test-cluster --namespace test-ns --service-account test-prefix-test-scope-123"
  assert_contains "$log_text" "eks delete-pod-identity-association --cluster-name test-cluster --association-id a-abc123"
  assert_contains "$log_text" "eks delete-pod-identity-association --cluster-name test-cluster --association-id a-def456"
  association_line=$(grep -n "delete-pod-identity-association" "$AWS_LOG" | tail -1 | cut -d: -f1)
  role_line=$(grep -n "iam delete-role --role-name" "$AWS_LOG" | cut -d: -f1)
  [ "$association_line" -lt "$role_line" ]
}

@test "delete_role: a role trusted by EKS Pod Identity without associations goes on to delete the role" {
  recording_aws "pods.eks.amazonaws.com" "None"
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  if grep -q "delete-pod-identity-association" "$AWS_LOG"; then deleted="true"; else deleted="false"; fi
  assert_false "$deleted" "pod identity association deleted"
  assert_contains "$output" "✅ IAM role deletion completed"
}

@test "delete_role: an IRSA role never looks for pod identity associations, whatever IAM.MODE says now" {
  recording_aws "None"
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"pod_identity"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  if grep -q "pod-identity" "$AWS_LOG"; then looked="true"; else looked="false"; fi
  assert_false "$looked" "pod identity associations looked up"
}

@test "delete_role: failing to list pod identity associations stops before deleting the role" {
  recording_aws "pods.eks.amazonaws.com"
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Principal.Service"*) echo "pods.eks.amazonaws.com" ;;
      *"iam get-role"*) echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123" ;;
      *"eks list-pod-identity-associations"*) echo "An error occurred (AccessDeniedException)" >&2; return 1 ;;
      *) return 0 ;;
    esac
  }
  export -f aws
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to list pod identity associations of 'test-ns/test-prefix-test-scope-123': An error occurred (AccessDeniedException)"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The agent lacks eks:ListPodIdentityAssociations or eks:DeletePodIdentityAssociation"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Check the associations: aws eks list-pod-identity-associations --cluster-name test-cluster --namespace test-ns"
  if grep -q "iam delete-role --role-name" "$AWS_LOG"; then deleted="true"; else deleted="false"; fi
  assert_false "$deleted" "role deleted"
}

@test "delete_role: failing to delete a pod identity association stops before deleting the role" {
  recording_aws "pods.eks.amazonaws.com"
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Principal.Service"*) echo "pods.eks.amazonaws.com" ;;
      *"iam get-role"*) echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123" ;;
      *"eks list-pod-identity-associations"*) echo "a-abc123" ;;
      *"eks delete-pod-identity-association"*) echo "An error occurred (AccessDeniedException)" >&2; return 1 ;;
      *) return 0 ;;
    esac
  }
  export -f aws
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to delete pod identity association 'a-abc123': An error occurred (AccessDeniedException)"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The agent lacks eks:ListPodIdentityAssociations or eks:DeletePodIdentityAssociation"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Check the associations: aws eks list-pod-identity-associations --cluster-name test-cluster --namespace test-ns"
  if grep -q "iam delete-role --role-name" "$AWS_LOG"; then deleted="true"; else deleted="false"; fi
  assert_false "$deleted" "role deleted"
}

@test "delete_role: failing to read the role trust policy stops before deleting the role" {
  recording_aws
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*"Principal.Service"*) echo "An error occurred (AccessDenied)" >&2; return 1 ;;
      *"iam get-role"*) echo "arn:aws:iam::123456789012:role/test-prefix-test-scope-123" ;;
      *) return 0 ;;
    esac
  }
  export -f aws
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to read the trust policy of IAM role 'test-prefix-test-scope-123': An error occurred (AccessDenied)"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Check IAM permissions for the agent role"
  if grep -q "iam delete-role --role-name" "$AWS_LOG"; then deleted="true"; else deleted="false"; fi
  assert_false "$deleted" "role deleted"
}

@test "delete_role: gke skips role deletion without calling AWS" {
  recording_aws
  export IAM='{"ENABLED":"true","PREFIX":"test-prefix","MODE":"gke"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM mode is gke, skipping role deletion"
  assert_empty "$(cat "$AWS_LOG")"
}

# =============================================================================
# IAM.MODE aks: the application's managed identity outlives the scope while a
# scope or a service link uses it
# =============================================================================
aks_delete_role_setup() {
  export IAM='{"ENABLED":"true","MODE":"aks","AKS":{"RESOURCE_GROUP":"apps-rg","OIDC_ISSUER":"https://oidc.example/cluster-1/"}}'
  export SERVICE_ACCOUNT_NAME="np-42-production"
  export SERVICE_ACCOUNT_NAMESPACE="apps"
  export APPLICATION_ID="42"
  export IAM_DIMENSION="environment"
  export IAM_GKE_ENVIRONMENT="production"
  export IAM_AKS_RELEASE_IDENTITY="true"
  export CONTEXT='{"application":{"id":42,"nrn":"organization=1:account=2:namespace=3:application=42"}}'
  export AWS_LOG="$BATS_TEST_TMPDIR/aws.log"
  aws() { echo "$*" >> "$AWS_LOG"; return 1; }
  export MOCK_LINKS='{"results":[]}'
  np() {
    if [[ -n "${MOCK_NP_ERROR:-}" ]]; then return 1; fi
    echo "$MOCK_LINKS"
  }
  export -f aws np
  source "$PROJECT_ROOT/k8s/utils/tests/azure_arm_mock"
  azure_arm_mock_setup
}

@test "delete_role: aks keeps the identity and its credential when the service account stays" {
  aks_delete_role_setup
  export IAM_AKS_RELEASE_IDENTITY="false"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 IAM mode is aks and the service account stays, keeping the managed identity and its federated credential"
  assert_empty "$(cat "$ARM_LOG")"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "delete_role: aks removes the credential and deletes the identity once no scope or link uses it" {
  aks_delete_role_setup

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ Managed identity 'np-42-production' no longer trusts service account 'apps/np-42-production'"
  assert_contains "$output" "✅ Managed identity 'np-42-production' deleted: no scope or service link of application 42 in 'production' uses it"
  assert_equal "$(grep -c "^DELETE .*/federatedIdentityCredentials/" "$ARM_LOG")" "1"
  assert_equal "$(grep -c "^DELETE .*/userAssignedIdentities/np-42-production?" "$ARM_LOG")" "1"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "delete_role: aks keeps the identity while a service link of the application may hold a role on it" {
  aks_delete_role_setup
  export MOCK_LINKS='{"results":[{"id":"a","status":"active","dimensions":{"environment":"production"}}]}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Keeping managed identity 'np-42-production': 1 service link(s) of application 42 may hold a role on it"
  assert_equal "$(grep -c "^DELETE .*/federatedIdentityCredentials/" "$ARM_LOG")" "1"
  assert_equal "$(grep -c "^DELETE .*/userAssignedIdentities/np-42-production?" "$ARM_LOG")" "0"
}

@test "delete_role: aks keeps the identity when the links cannot be listed" {
  aks_delete_role_setup
  export MOCK_NP_ERROR="true"

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping managed identity 'np-42-production': could not tell whether service links of application 42 still use it"
  assert_equal "$(grep -c "^DELETE .*/userAssignedIdentities/np-42-production?" "$ARM_LOG")" "0"
}

@test "delete_role: aks never fails the scope delete when Azure refuses" {
  aks_delete_role_setup
  export MOCK_FIC_DELETE_STATUS=403

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  could not remove the federated credential of 'apps/np-42-production' from identity 'np-42-production' (HTTP 403)"
  assert_contains "$output" "• Remove it by hand: az identity federated-credential delete --identity-name np-42-production --resource-group apps-rg --name np-"
  assert_equal "$(grep -c "^DELETE .*/userAssignedIdentities/np-42-production?" "$ARM_LOG")" "0"

  export MOCK_FIC_DELETE_STATUS=204 MOCK_IDENTITY_DELETE_STATUS=403
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping managed identity 'np-42-production': could not delete identity 'np-42-production' (HTTP 403): identity delete refused"
}

@test "delete_role: aks keeps everything when IAM.AKS.RESOURCE_GROUP is not set" {
  aks_delete_role_setup
  export IAM='{"ENABLED":"true","MODE":"aks"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Keeping managed identity 'np-42-production' as it is: IAM.AKS.RESOURCE_GROUP is not set"
  assert_empty "$(cat "$ARM_LOG")"
}
