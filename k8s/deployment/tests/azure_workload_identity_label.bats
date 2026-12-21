#!/usr/bin/env bats
# =============================================================================
# With IAM.MODE azure the pods carry azure.workload.identity/use, so the AKS
# workload identity webhook gives them the service account's Azure identity.
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export DEPLOYMENT="$PROJECT_ROOT/k8s/deployment/templates/deployment.yaml.tpl"
  # The deployment context of the traffic proxy shape tests.
  eval "$(awk '/^_context\(\) \{/ {p = 1} p {print} p && /^CTXEOF$/ {e = 1} e && /^}$/ {exit}' \
    "$BATS_TEST_DIRNAME/traffic_proxy_shape.bats")"
}

_render_with_iam_mode() {
  local ctx="$BATS_TEST_TMPDIR/ctx.json"
  _context nginx | jq --arg mode "$1" '. + {iam_mode: $mode, service_account_name: "np-app1-dev"}' > "$ctx"
  gomplate -c .="$ctx" -f "$DEPLOYMENT"
}

_pod_labels() {
  awk '/^  template:/{t=1} t && /^      labels:/{l=1; next} l && /^      [^ ]/{exit} l' <<< "$1"
}

@test "azure workload identity: IAM.MODE azure labels the pods for the webhook" {
  run _render_with_iam_mode azure

  assert_equal "$status" "0"
  assert_contains "$(_pod_labels "$output")" 'azure.workload.identity/use: "true"'
  assert_contains "$output" "serviceAccountName: np-app1-dev"
}

@test "azure workload identity: other IAM modes leave the pods without the label" {
  for mode in irsa pod_identity gke ""; do
    run _render_with_iam_mode "$mode"

    assert_equal "$status" "0"
    if [[ "$output" == *"azure.workload.identity/use"* ]]; then
      echo "IAM.MODE '$mode' rendered the azure workload identity label"
      return 1
    fi
  done
}
