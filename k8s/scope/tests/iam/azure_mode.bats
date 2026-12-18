#!/usr/bin/env bats
# =============================================================================
# Unit tests for IAM.MODE azure: the managed identity and federated credential
# behind the shared service account np-<application id>-<environment>
# (create_role, build_service_account, delete_role, ensure_service_account)
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  source "$BATS_TEST_DIRNAME/azure_arm_mock.bash"
  azure_mock_setup

  export CREATE_ROLE="$PROJECT_ROOT/k8s/scope/iam/create_role"
  export BUILD_SERVICE_ACCOUNT="$PROJECT_ROOT/k8s/scope/iam/build_service_account"
  export DELETE_ROLE="$PROJECT_ROOT/k8s/scope/iam/delete_role"
  export ENSURE_SERVICE_ACCOUNT="$PROJECT_ROOT/k8s/deployment/ensure_service_account"
  export SERVICE_ACCOUNT_TEMPLATE="$PROJECT_ROOT/k8s/scope/templates/service-account.yaml.tpl"

  export SCOPE_ID="123"
  export OUTPUT_DIR="$BATS_TEST_TMPDIR/output"
  mkdir -p "$OUTPUT_DIR"
  export IAM='{"ENABLED":"true","MODE":"azure","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'
  export CONTEXT='{
    "k8s_namespace": "apps",
    "k8s_modifiers": {},
    "application": {"id": 42, "slug": "test-app"},
    "scope": {"id": 123, "slug": "test-scope", "dimensions": {"environment": "Production"}},
    "account": {"id": 20, "slug": "test-account", "organization_id": 1},
    "namespace": {"id": 30, "slug": "test-namespace"}
  }'

  export MI_RE='/userAssignedIdentities/np-42-production\?'
  export CREDENTIAL_RE='/userAssignedIdentities/np-42-production/federatedIdentityCredentials/np-[0-9a-f]{24}\?'
  export CREDENTIALS_RE='/userAssignedIdentities/np-42-production/federatedIdentityCredentials\?'
  export OWNED_MI='{"name":"np-42-production","tags":{"application_id":"42","environment":"production"},"properties":{"clientId":"client-1","principalId":"principal-1"}}'

  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  kubectl() { echo "$*" >> "$KUBECTL_LOG"; return 0; }
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f kubectl aws
}

assert_not_contains() {
  if [[ "$1" == *"$2"* ]]; then
    echo "Expected string not to contain: '$2'"
    echo "Actual: '$1'"
    return 1
  fi
}

# =============================================================================
# create_role
# =============================================================================

@test "create_role: azure creates the managed identity of the application in the environment and trusts the cluster's service account" {
  azure_mock_route GET '/resourcegroups/rg-identities\?' 200 '{"location":"eastus"}'
  azure_mock_route PUT "$MI_RE" 201 '{"properties":{"clientId":"client-1","principalId":"principal-1"}}'
  azure_mock_route PUT "$CREDENTIAL_RE" 201 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ Managed identity 'np-42-production' created"
  assert_contains "$output" "✅ Managed identity 'np-42-production' trusts service account 'apps/np-42-production'"

  identity=$(azure_mock_calls | grep '^PUT /subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production?' | cut -d' ' -f3-)
  assert_equal "$(echo "$identity" | jq -r .location)" "eastus"
  assert_equal "$(echo "$identity" | jq -c '.tags | {nullplatform, application_id, environment, service_account}')" \
    '{"nullplatform":"true","application_id":"42","environment":"production","service_account":"np-42-production"}'

  credential=$(azure_mock_calls | grep -E "^PUT [^ ]*federatedIdentityCredentials/np-[0-9a-f]{24}\?" | cut -d' ' -f3-)
  assert_equal "$(echo "$credential" | jq -r .properties.issuer)" "$AZURE_MOCK_ISSUER"
  assert_equal "$(echo "$credential" | jq -r .properties.subject)" "system:serviceaccount:apps:np-42-production"
  assert_equal "$(echo "$credential" | jq -c .properties.audiences)" '["api://AzureADTokenExchange"]'
}

@test "create_role: azure keeps the token off curl's arguments" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 200 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_equal "$(cat "$AZURE_MOCK_DIR/last-config")" 'header = "Authorization: Bearer arm-token"'
  assert_not_contains "$(azure_mock_calls)" "arm-token"
}

@test "create_role: azure uses IAM.AZURE.LOCATION and IAM.AZURE.OIDC_ISSUER when they are set" {
  export IAM='{"ENABLED":"true","MODE":"azure","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities","LOCATION":"westeurope","OIDC_ISSUER":"https://oidc.example.com/other/"}}'
  azure_mock_route PUT "$MI_RE" 201 '{"properties":{"clientId":"client-1"}}'
  azure_mock_route PUT "$CREDENTIAL_RE" 201 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_not_contains "$(azure_mock_calls)" "/resourcegroups/rg-identities?"
  assert_equal "$(azure_mock_calls | grep "^PUT [^ ]*np-42-production?" | cut -d' ' -f3- | jq -r .location)" "westeurope"
  assert_equal "$(azure_mock_calls | grep federatedIdentityCredentials | cut -d' ' -f3- | jq -r .properties.issuer)" "https://oidc.example.com/other/"
}

@test "create_role: azure reuses the managed identity of the same application and environment" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 200 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Managed identity 'np-42-production' belongs to application 42 in environment 'production'"
  assert_not_contains "$(azure_mock_calls)" "PUT /subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production?"
}

@test "create_role: azure refuses a managed identity tagged for another application or environment" {
  for tags in '{"application_id":"7","environment":"production"}' '{"application_id":"42","environment":"staging"}' '{}'; do
    : > "$AZURE_MOCK_DIR/routes"
    : > "$AZURE_MOCK_DIR/calls"
    azure_mock_route GET "$MI_RE" 200 "{\"tags\":$tags,\"properties\":{\"clientId\":\"client-1\"}}"

    run bash -c 'source "$CREATE_ROLE"'

    assert_equal "$status" "1"
    assert_contains "$output" "Managed identity 'np-42-production' already exists with application_id/environment tags that are not '42 production'"
    assert_not_contains "$(azure_mock_calls)" "federatedIdentityCredentials"
  done
}

@test "create_role: azure fails before calling Azure without IAM.AZURE.SUBSCRIPTION_ID and IAM.AZURE.RESOURCE_GROUP" {
  for iam in '{"ENABLED":"true","MODE":"azure"}' '{"ENABLED":"true","MODE":"azure","AZURE":{"SUBSCRIPTION_ID":"sub-0"}}'; do
    export IAM="$iam"

    run bash -c 'source "$CREATE_ROLE"'

    assert_equal "$status" "1"
    assert_contains "$output" "IAM.MODE azure needs IAM.AZURE.SUBSCRIPTION_ID and IAM.AZURE.RESOURCE_GROUP"
    assert_empty "$(azure_mock_calls)"
  done
}

@test "create_role: azure without a workload identity token needs IAM.AZURE.OIDC_ISSUER" {
  export AZURE_FEDERATED_TOKEN_FILE="$BATS_TEST_TMPDIR/missing-token"

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "1"
  assert_contains "$output" "Could not tell the cluster's OIDC issuer"
  assert_contains "$output" "Set IAM.AZURE.OIDC_ISSUER"
  assert_empty "$(azure_mock_calls)"
}

@test "create_role: azure fails when the scope has no environment dimension" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {}')

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "1"
  assert_contains "$output" "IAM.MODE azure needs the scope's 'environment' dimension"
  assert_empty "$(azure_mock_calls)"
}

@test "create_role: azure names the role to grant when Azure refuses to create the managed identity" {
  azure_mock_route GET '/resourcegroups/rg-identities\?' 200 '{"location":"eastus"}'
  azure_mock_route PUT "$MI_RE" 403 '{"error":{"code":"AuthorizationFailed","message":"The client does not have authorization to perform action."}}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "1"
  assert_contains "$output" "Failed to create managed identity 'np-42-production': The client does not have authorization to perform action."
  assert_contains "$output" "Grant the agent's identity Managed Identity Contributor on resource group 'rg-identities'"
}

@test "create_role: azure retries the federated credential while Azure reports a concurrent write" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 409 '{"error":{"code":"ConcurrentFederatedIdentityCredentialsWritesForSingleManagedIdentity"}}' once
  azure_mock_route PUT "$CREDENTIAL_RE" 409 '{"error":{"code":"ConcurrentFederatedIdentityCredentialsWritesForSingleManagedIdentity"}}' once
  azure_mock_route PUT "$CREDENTIAL_RE" 201 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_equal "$(azure_mock_calls | grep -c '^PUT .*federatedIdentityCredentials')" "3"
}

@test "create_role: azure names the federated credential after the cluster and the service account" {
  source "$PROJECT_ROOT/k8s/scope/iam/azure_managed_identity"

  first=$(azure_mi_credential_name "https://oidc.example.com/cluster-0/" "system:serviceaccount:apps:np-42-production")
  again=$(azure_mi_credential_name "https://oidc.example.com/cluster-0/" "system:serviceaccount:apps:np-42-production")
  other_cluster=$(azure_mi_credential_name "https://oidc.example.com/cluster-1/" "system:serviceaccount:apps:np-42-production")

  [[ "$first" =~ ^np-[0-9a-f]{24}$ ]]
  assert_equal "$again" "$first"
  [ "$other_cluster" != "$first" ]
}

@test "create_role: azure ignores IAM.PATH" {
  export IAM='{"ENABLED":"true","MODE":"azure","PATH":"not-a-path","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 200 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_not_contains "$output" "Invalid IAM role path"
}

# =============================================================================
# build_service_account
# =============================================================================

@test "build_service_account: azure annotates the shared service account with the managed identity's client id" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"

  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_contains "$(cat "$rendered")" "name: np-42-production"
  assert_contains "$(cat "$rendered")" 'azure.workload.identity/client-id: "client-1"'
  assert_contains "$(cat "$rendered")" 'environment: "production"'
  assert_not_contains "$(cat "$rendered")" "eks.amazonaws.com/role-arn"
  assert_not_contains "$(cat "$rendered")" "scope_id"
}

@test "build_service_account: azure keeps its application_id and environment labels over k8s_modifiers labels with those keys" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  export CONTEXT=$(echo "$CONTEXT" | jq '.k8s_modifiers = {"global": {"labels": {"environment": "prd", "application_id": "7", "team": "payments"}},
                                                        "service_account": {"labels": {"environment": "other"}}}')

  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_equal "$(yq -r '.metadata.labels.environment' "$rendered")" "production"
  assert_equal "$(yq -r '.metadata.labels.application_id' "$rendered")" "42"
  assert_equal "$(yq -r '.metadata.labels.team' "$rendered")" "payments"
}

@test "build_service_account: azure fails when the managed identity does not exist" {
  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "1"
  assert_contains "$output" "Managed identity 'np-42-production' does not exist"
  [ ! -f "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml" ]
}

@test "build_service_account: azure on delete does not look the managed identity up" {
  export ACTION="delete"
  kubectl() {
    case "$*" in
      "get serviceaccount np-42-production -n apps"*) echo '{"metadata":{"labels":{"application_id":"42","environment":"production"}}}' ;;
    esac
  }
  np() { echo '{"results":[{"id":123,"status":"deleting","dimensions":{"environment":"production"}}]}'; }
  export -f kubectl np

  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  assert_contains "$output" "deleting service account 'np-42-production'"
  assert_empty "$(azure_mock_calls)"
}

# =============================================================================
# delete_role
# =============================================================================

@test "delete_role: azure keeps the managed identity while the service account is still in use" {
  kubectl() { echo "serviceaccount/np-42-production"; }
  export -f kubectl

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Keeping managed identity 'np-42-production': service account 'apps/np-42-production' is still in use"
  assert_empty "$(azure_mock_calls)"
}

@test "delete_role: azure keeps the managed identity when it cannot look the service account up" {
  kubectl() { echo "forbidden"; return 1; }
  export -f kubectl

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "Keeping managed identity 'np-42-production': could not look up service account 'apps/np-42-production': forbidden"
  assert_empty "$(azure_mock_calls)"
}

@test "delete_role: azure deletes this cluster's federated credential, then the managed identity once no credential is left" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route DELETE "$CREDENTIAL_RE" 200 ''
  azure_mock_route GET "$CREDENTIALS_RE" 200 '{"value":[]}'
  azure_mock_route DELETE "$MI_RE" 200 ''

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ Managed identity 'np-42-production' deleted"
  calls=$(azure_mock_calls)
  assert_contains "$calls" "DELETE /subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production/federatedIdentityCredentials/np-"
  assert_contains "$calls" "DELETE /subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production?"
}

@test "delete_role: azure keeps the managed identity while another cluster's federated credential is left" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route DELETE "$CREDENTIAL_RE" 200 ''
  azure_mock_route GET "$CREDENTIALS_RE" 200 '{"value":[{"name":"np-000000000000000000000000"}]}'

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "Keeping managed identity 'np-42-production': 1 federated credential(s) of other clusters still use it"
  assert_not_contains "$(azure_mock_calls)" "DELETE /subscriptions/sub-0/resourceGroups/rg-identities/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production?"
}

@test "delete_role: azure keeps a managed identity tagged for another application or environment" {
  azure_mock_route GET "$MI_RE" 200 '{"tags":{"application_id":"7","environment":"production"}}'

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "Keeping managed identity 'np-42-production': its application_id/environment tags are not '42 production'"
  assert_not_contains "$(azure_mock_calls)" "DELETE"
}

@test "delete_role: azure does nothing when the managed identity does not exist" {
  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Managed identity 'np-42-production' does not exist, nothing to delete"
  assert_not_contains "$(azure_mock_calls)" "DELETE"
}

@test "delete_role: azure only warns when Azure refuses to delete the managed identity" {
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route DELETE "$CREDENTIAL_RE" 200 ''
  azure_mock_route GET "$CREDENTIALS_RE" 200 '{"value":[]}'
  azure_mock_route DELETE "$MI_RE" 403 '{"error":{"code":"AuthorizationFailed","message":"Not allowed."}}'

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "Failed to delete managed identity 'np-42-production': Not allowed."
}

@test "delete_role: azure without IAM.AZURE keeps the managed identity with a warning" {
  export IAM='{"ENABLED":"true","MODE":"azure"}'

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "IAM.MODE azure needs IAM.AZURE.SUBSCRIPTION_ID and IAM.AZURE.RESOURCE_GROUP"
  assert_empty "$(azure_mock_calls)"
}

# =============================================================================
# ensure_service_account (deployment)
# =============================================================================

@test "ensure_service_account: azure makes sure of the managed identity and applies the annotated service account" {
  export K8S_NAMESPACE="apps"
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.k8s_namespace)')
  export APPLIED="$BATS_TEST_TMPDIR/applied.yaml"
  kubectl() { if [ "$1" = "apply" ]; then cp "$3" "$APPLIED"; fi; return 0; }
  export -f kubectl
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 200 '{}'

  run bash -c 'source "$ENSURE_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  assert_contains "$(azure_mock_calls)" "federatedIdentityCredentials/np-"
  assert_contains "$(cat "$APPLIED")" "namespace: apps"
  assert_contains "$(cat "$APPLIED")" 'azure.workload.identity/client-id: "client-1"'
  [ ! -e "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml" ]
}

@test "ensure_service_account: azure leaves the shell options and ACTION of the next steps as they were" {
  export K8S_NAMESPACE="apps"
  azure_mock_route GET "$MI_RE" 200 "$OWNED_MI"
  azure_mock_route PUT "$CREDENTIAL_RE" 200 '{}'

  run bash -c 'export ACTION=apply; before="$-:$SHELLOPTS"; source "$ENSURE_SERVICE_ACCOUNT"; echo "options:$([ "$-:$SHELLOPTS" = "$before" ] && echo same || echo "changed to $-:$SHELLOPTS")"; echo "action:$ACTION"; false; echo "a failing command did not stop the next step"'

  assert_equal "$status" "0"
  assert_contains "$output" "options:same"
  assert_contains "$output" "action:apply"
  assert_contains "$output" "a failing command did not stop the next step"
}

# =============================================================================
# IAM.IDENTITY scope: a service account and managed identity per scope
# =============================================================================

scope_identity_setup() {
  export IAM='{"ENABLED":"true","MODE":"azure","IDENTITY":"scope","AZURE":{"SUBSCRIPTION_ID":"sub-0","RESOURCE_GROUP":"rg-identities"}}'
  export SCOPE_MI_RE='/userAssignedIdentities/np-scope-123\?'
  export SCOPE_CREDENTIAL_RE='/userAssignedIdentities/np-scope-123/federatedIdentityCredentials/np-[0-9a-f]{24}\?'
  export SCOPE_CREDENTIALS_RE='/userAssignedIdentities/np-scope-123/federatedIdentityCredentials\?'
  export SCOPE_OWNED_MI='{"name":"np-scope-123","tags":{"application_id":"42","scope_id":"123"},"properties":{"clientId":"client-9","principalId":"principal-9"}}'
}

@test "create_role: azure with identity scope creates the scope's own managed identity, tagged with its scope" {
  scope_identity_setup
  azure_mock_route GET '/resourcegroups/rg-identities\?' 200 '{"location":"eastus"}'
  azure_mock_route PUT "$SCOPE_MI_RE" 201 '{"properties":{"clientId":"client-9","principalId":"principal-9"}}'
  azure_mock_route PUT "$SCOPE_CREDENTIAL_RE" 201 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ Managed identity 'np-scope-123' created"
  identity=$(azure_mock_calls | grep '^PUT [^ ]*/userAssignedIdentities/np-scope-123?' | cut -d' ' -f3-)
  assert_equal "$(echo "$identity" | jq -c '.tags | {application_id, scope_id, scope, environment, service_account}')" \
    '{"application_id":"42","scope_id":"123","scope":"test-scope","environment":"production","service_account":"np-scope-123"}'
  credential=$(azure_mock_calls | grep -E "^PUT [^ ]*np-scope-123/federatedIdentityCredentials/np-[0-9a-f]{24}\?" | cut -d' ' -f3-)
  assert_equal "$(echo "$credential" | jq -r .properties.subject)" "system:serviceaccount:apps:np-scope-123"
}

@test "create_role: azure with identity scope does not need the environment dimension" {
  scope_identity_setup
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.dimensions = {}')
  azure_mock_route GET "$SCOPE_MI_RE" 200 "$SCOPE_OWNED_MI"
  azure_mock_route PUT "$SCOPE_CREDENTIAL_RE" 200 '{}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Managed identity 'np-scope-123' belongs to scope 123 of application 42"
}

@test "create_role: azure with identity scope refuses a managed identity of another scope" {
  scope_identity_setup
  azure_mock_route GET "$SCOPE_MI_RE" 200 '{"tags":{"application_id":"42","scope_id":"999"},"properties":{"clientId":"client-9"}}'

  run bash -c 'source "$CREATE_ROLE"'

  assert_equal "$status" "1"
  assert_contains "$output" "Managed identity 'np-scope-123' already exists with application_id/scope_id tags that are not '42 123'"
  assert_not_contains "$(azure_mock_calls)" "federatedIdentityCredentials"
}

@test "build_service_account: azure with identity scope annotates the scope's service account with its managed identity" {
  scope_identity_setup
  azure_mock_route GET "$SCOPE_MI_RE" 200 "$SCOPE_OWNED_MI"

  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  rendered="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  assert_contains "$(cat "$rendered")" "name: np-scope-123"
  assert_contains "$(cat "$rendered")" 'azure.workload.identity/client-id: "client-9"'
  assert_contains "$(cat "$rendered")" 'scope_id: "123"'
}

@test "delete_role: azure with identity scope deletes the scope's managed identity once its service account is gone" {
  scope_identity_setup
  azure_mock_route GET "$SCOPE_MI_RE" 200 "$SCOPE_OWNED_MI"
  azure_mock_route DELETE "$SCOPE_CREDENTIAL_RE" 200 ''
  azure_mock_route GET "$SCOPE_CREDENTIALS_RE" 200 '{"value":[]}'
  azure_mock_route DELETE "$SCOPE_MI_RE" 200 ''

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ Managed identity 'np-scope-123' deleted"
}

@test "delete_role: azure with identity scope keeps a managed identity of another scope" {
  scope_identity_setup
  azure_mock_route GET "$SCOPE_MI_RE" 200 '{"tags":{"application_id":"42","scope_id":"999"}}'

  run bash -c 'source "$DELETE_ROLE"'

  assert_equal "$status" "0"
  assert_contains "$output" "Keeping managed identity 'np-scope-123': its application_id/scope_id tags are not '42 123'"
  assert_not_contains "$(azure_mock_calls)" "DELETE"
}

@test "build_service_account: azure with identity scope deletes the scope's service account without asking for other scopes" {
  scope_identity_setup
  export ACTION="delete"
  np() { echo "np should not be called" >&2; return 1; }
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-123 -n apps"*) echo '{"metadata":{"labels":{"application_id":"42","scope_id":"123"}}}' ;;
    esac
  }
  export -f np kubectl

  run bash -c 'source "$BUILD_SERVICE_ACCOUNT"'

  assert_equal "$status" "0"
  assert_not_contains "$output" "np should not be called"
  assert_contains "$(cat "$OUTPUT_DIR/service_account-$SCOPE_ID.yaml")" "name: np-scope-123"
}
