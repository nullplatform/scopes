#!/usr/bin/env bats
# =============================================================================
# Unit tests for utils/azure_app_identity - the application's managed identity
# and its federated credential, for IAM.MODE aks
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  source "$BATS_TEST_DIRNAME/azure_arm_mock"
  azure_arm_mock_setup
  source "$BATS_TEST_DIRNAME/../azure_app_identity"

  export IAM='{"ENABLED":true,"MODE":"aks","AKS":{"RESOURCE_GROUP":"apps-rg","OIDC_ISSUER":"https://oidc.example/cluster-1/"}}'
  export CONTEXT='{}'
  IDENTITY_URL="https://management.azure.com/subscriptions/sub-1/resourceGroups/apps-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/np-42-production"
}

@test "azure_app_identity: configuration reads the resource group, subscription and issuer from IAM.AKS" {
  export IAM='{"AKS":{"RESOURCE_GROUP":"apps-rg","SUBSCRIPTION_ID":"sub-9","OIDC_ISSUER":"https://oidc.example/cluster-1/"}}'

  azure_app_identity_configuration "$IAM"

  assert_equal "$AZURE_APP_IDENTITY_RESOURCE_GROUP" "apps-rg"
  assert_equal "$AZURE_APP_IDENTITY_SUBSCRIPTION_ID" "sub-9"
  assert_equal "$AZURE_APP_IDENTITY_ISSUER" "https://oidc.example/cluster-1/"
}

@test "azure_app_identity: configuration falls back to the scope's subscription and to the issuer of the agent's token" {
  azure_arm_mock_token_file "https://oidc.example/from-token/"

  azure_app_identity_configuration '{"AKS":{"RESOURCE_GROUP":"apps-rg"}}'

  assert_equal "$AZURE_APP_IDENTITY_SUBSCRIPTION_ID" "sub-1"
  assert_equal "$AZURE_APP_IDENTITY_ISSUER" "https://oidc.example/from-token/"
}

@test "azure_app_identity: configuration takes the subscription from the scope configuration provider when the variable is not set" {
  unset AZURE_SUBSCRIPTION_ID
  export CONTEXT='{"providers":{"scope-configurations":{"networking":{"azure_subscription_id":"sub-from-provider"}}}}'

  azure_app_identity_configuration "$IAM"

  assert_equal "$AZURE_APP_IDENTITY_SUBSCRIPTION_ID" "sub-from-provider"
}

@test "azure_app_identity: configuration fails without a resource group, a subscription or an issuer" {
  run azure_app_identity_configuration '{"AKS":{"OIDC_ISSUER":"https://oidc.example/"}}'
  assert_equal "$status" "1"
  azure_app_identity_configuration '{"AKS":{"OIDC_ISSUER":"https://oidc.example/"}}' || true
  assert_equal "$AZURE_APP_IDENTITY_ERROR" "IAM.AKS.RESOURCE_GROUP is not set"

  unset AZURE_SUBSCRIPTION_ID
  azure_app_identity_configuration "$IAM" || true
  assert_equal "$AZURE_APP_IDENTITY_ERROR" "no Azure subscription: set IAM.AKS.SUBSCRIPTION_ID or AZURE_SUBSCRIPTION_ID"

  export AZURE_SUBSCRIPTION_ID="sub-1"
  azure_app_identity_configuration '{"AKS":{"RESOURCE_GROUP":"apps-rg"}}' || true
  assert_contains "$AZURE_APP_IDENTITY_ERROR" "no OIDC issuer"
}

@test "azure_app_identity: ensure reuses the identity of the same application and environment" {
  azure_app_identity_configuration "$IAM"

  azure_app_identity_ensure "np-42-production" "42" "production"

  assert_equal "$AZURE_APP_IDENTITY_CLIENT_ID" "app-client-id"
  assert_equal "$AZURE_APP_IDENTITY_CREATED" "false"
  assert_equal "$(cat "$ARM_LOG")" "GET $IDENTITY_URL?api-version=2023-01-31 "
}

@test "azure_app_identity: ensure refuses an identity tagged for another application or environment" {
  azure_app_identity_configuration "$IAM"
  export MOCK_IDENTITY_TAGS='{"application_id":"7","environment":"production"}'

  run azure_app_identity_ensure "np-42-production" "42" "production"
  assert_equal "$status" "1"
  azure_app_identity_ensure "np-42-production" "42" "production" || true

  assert_equal "$AZURE_APP_IDENTITY_ERROR" "identity 'np-42-production' in resource group 'apps-rg' has application_id/environment tags '7 production', not '42 production'"
  assert_empty "$AZURE_APP_IDENTITY_CLIENT_ID"
  if grep -q "^PUT " "$ARM_LOG"; then wrote="true"; else wrote="false"; fi
  assert_equal "$wrote" "false"
}

@test "azure_app_identity: ensure creates a missing identity in the resource group's location with the contract tags" {
  azure_app_identity_configuration "$IAM"
  export MOCK_IDENTITY_STATUS=404

  azure_app_identity_ensure "np-42-production" "42" "production"

  assert_equal "$AZURE_APP_IDENTITY_CREATED" "true"
  assert_equal "$AZURE_APP_IDENTITY_CLIENT_ID" "app-client-id"
  put=$(grep "^PUT " "$ARM_LOG")
  assert_contains "$put" "PUT $IDENTITY_URL?api-version=2023-01-31 "
  body="${put#PUT * }"
  assert_equal "$(echo "$body" | jq -c .)" '{"location":"westus3","tags":{"application_id":"42","environment":"production","managed_by":"nullplatform"}}'
}

@test "azure_app_identity: ensure reports why a missing identity could not be created" {
  azure_app_identity_configuration "$IAM"
  export MOCK_IDENTITY_STATUS=404

  export MOCK_RG_STATUS=404
  azure_app_identity_ensure "np-42-production" "42" "production" || true
  assert_equal "$AZURE_APP_IDENTITY_ERROR" "could not read resource group 'apps-rg' (HTTP 404): resource group not found"

  export MOCK_RG_STATUS=200 MOCK_IDENTITY_PUT_STATUS=403
  azure_app_identity_ensure "np-42-production" "42" "production" || true
  assert_equal "$AZURE_APP_IDENTITY_ERROR" "could not create identity 'np-42-production' in resource group 'apps-rg' (HTTP 403): identity create refused"
}

@test "azure_app_identity: ensure reports a refused token request" {
  azure_app_identity_configuration "$IAM"
  export MOCK_TOKEN_STATUS=401

  run azure_app_identity_ensure "np-42-production" "42" "production"
  assert_equal "$status" "1"
  azure_app_identity_ensure "np-42-production" "42" "production" || true

  assert_equal "$AZURE_APP_IDENTITY_ERROR" "the Azure token request returned HTTP 401: token refused"
  assert_empty "$(cat "$ARM_LOG")"
}

@test "azure_app_identity: federate trusts the service account of this cluster" {
  azure_app_identity_configuration "$IAM"

  azure_app_identity_federate "np-42-production" "apps" "np-42-production"

  put=$(cat "$ARM_LOG")
  [[ "$put" =~ ^PUT\ "$IDENTITY_URL"/federatedIdentityCredentials/np-[0-9a-f]{32}\?api-version=2023-01-31\  ]]
  body="${put#PUT * }"
  assert_equal "$(echo "$body" | jq -c .)" '{"properties":{"issuer":"https://oidc.example/cluster-1/","subject":"system:serviceaccount:apps:np-42-production","audiences":["api://AzureADTokenExchange"]}}'
}

@test "azure_app_identity: the credential name is the same for a cluster and service account and differs for any other" {
  azure_app_identity_configuration "$IAM"
  first=$(azure_app_identity_credential_name "apps" "np-42-production")

  assert_equal "$(azure_app_identity_credential_name "apps" "np-42-production")" "$first"
  [ "$(azure_app_identity_credential_name "other" "np-42-production")" != "$first" ]

  AZURE_APP_IDENTITY_ISSUER="https://oidc.example/cluster-2/"
  [ "$(azure_app_identity_credential_name "apps" "np-42-production")" != "$first" ]
}

@test "azure_app_identity: federate retries a concurrent write and gives up after its attempts" {
  azure_app_identity_configuration "$IAM"
  export MOCK_FIC_CONFLICTS=2

  azure_app_identity_federate "np-42-production" "apps" "np-42-production"
  assert_equal "$(grep -c "^PUT " "$ARM_LOG")" "3"

  : > "$ARM_LOG"
  rm -f "$BATS_TEST_TMPDIR/fic_puts"
  export MOCK_FIC_CONFLICTS=99 AZURE_APP_IDENTITY_WRITE_ATTEMPTS=3
  azure_app_identity_federate "np-42-production" "apps" "np-42-production" || failed="true"

  assert_equal "$failed" "true"
  assert_equal "$(grep -c "^PUT " "$ARM_LOG")" "3"
  assert_equal "$AZURE_APP_IDENTITY_ERROR" "could not federate identity 'np-42-production' with service account 'apps/np-42-production' (HTTP 409): credential refused"
}

@test "azure_app_identity: unfederate accepts a credential that is already gone and reports a refusal" {
  azure_app_identity_configuration "$IAM"

  export MOCK_FIC_DELETE_STATUS=404
  azure_app_identity_unfederate "np-42-production" "apps" "np-42-production"
  [[ "$(cat "$ARM_LOG")" =~ ^DELETE\ "$IDENTITY_URL"/federatedIdentityCredentials/np-[0-9a-f]{32} ]]

  export MOCK_FIC_DELETE_STATUS=403
  azure_app_identity_unfederate "np-42-production" "apps" "np-42-production" || failed="true"
  assert_equal "$failed" "true"
  assert_contains "$AZURE_APP_IDENTITY_ERROR" "could not remove the federated credential of 'apps/np-42-production' from identity 'np-42-production' (HTTP 403)"
}

@test "azure_app_identity: links_left counts the links of the environment and the ones without that dimension" {
  np() {
    echo "$*" > "$BATS_TEST_TMPDIR/np.log"
    echo '{"results":[
      {"id":"a","status":"active","dimensions":{"environment":"Production"}},
      {"id":"b","status":"failed","dimensions":{}},
      {"id":"c","status":"active"},
      {"id":"d","status":"active","dimensions":{"environment":"staging"}},
      {"id":"e","status":"archived","dimensions":{"environment":"production"}},
      {"id":"f","status":"cancelled","dimensions":{"environment":"production"}}]}'
  }

  left=$(azure_app_identity_links_left "organization=1:account=2:namespace=3:application=42" "environment" "production")

  assert_equal "$left" "3"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/np.log")" "link list --nrn organization=1:account=2:namespace=3:application=42 --show-descendants --all --format json"
}

@test "azure_app_identity: links_left fails when the links cannot be listed or read" {
  np() { return 1; }
  run azure_app_identity_links_left "organization=1:application=42" "environment" "production"
  assert_equal "$status" "1"

  np() { echo "not json"; }
  run azure_app_identity_links_left "organization=1:application=42" "environment" "production"
  assert_equal "$status" "1"

  run azure_app_identity_links_left "" "environment" "production"
  assert_equal "$status" "1"
}

@test "azure_app_identity: delete removes the identity of this application and environment" {
  azure_app_identity_configuration "$IAM"

  azure_app_identity_delete "np-42-production" "42" "production"

  assert_equal "$AZURE_APP_IDENTITY_DELETED" "true"
  assert_contains "$(cat "$ARM_LOG")" "DELETE $IDENTITY_URL?api-version=2023-01-31"
}

@test "azure_app_identity: delete keeps an identity tagged for something else and accepts one that is gone" {
  azure_app_identity_configuration "$IAM"

  export MOCK_IDENTITY_TAGS='{"application_id":"42","environment":"staging"}'
  azure_app_identity_delete "np-42-production" "42" "production" || failed="true"
  assert_equal "$failed" "true"
  assert_equal "$AZURE_APP_IDENTITY_DELETED" "false"
  if grep -q "^DELETE " "$ARM_LOG"; then deleted="true"; else deleted="false"; fi
  assert_equal "$deleted" "false"

  export MOCK_IDENTITY_STATUS=404
  azure_app_identity_delete "np-42-production" "42" "production"
  assert_equal "$AZURE_APP_IDENTITY_DELETED" "false"
}
