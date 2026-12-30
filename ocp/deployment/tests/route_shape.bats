#!/usr/bin/env bats
# =============================================================================
# Renders the ocp Route templates with gomplate and checks the host, the
# backends and the TLS termination.
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export TPL_DIR="$PROJECT_ROOT/ocp/deployment/templates"
  export INITIAL="$TPL_DIR/initial-route.yaml.tpl"
  export BLUE_GREEN="$TPL_DIR/blue-green-route.yaml.tpl"

  if ! command -v gomplate >/dev/null 2>&1; then
    skip "gomplate not installed"
  fi
}

_context() {
  cat <<'JSON'
{
  "account": {"id": "acc1", "slug": "acct"},
  "namespace": {"id": "ns1", "slug": "nsps"},
  "application": {"id": "app1", "slug": "appslug"},
  "scope": {"id": "scope-123", "slug": "scopeslug", "domain": "scopeslug.apps.example.com"},
  "deployment": {"id": "deploy-456", "strategy_data": {"desired_switched_traffic": 30}},
  "names": {
    "deployment": "d-scope-123-deploy-456",
    "scope_ingress": "k-8-s-scopeslug-scope-123-internal",
    "blue_service": "d-scope-123-deploy-123"
  },
  "k8s_namespace": "ns-test",
  "k8s_modifiers": {},
  "main_traffic_manager_port": 10080
}
JSON
}

# Prints the rendered Route as JSON.
_render() {
  local tpl="$1" filter="${2:-.}"
  _context | jq "$filter" > "$BATS_TEST_TMPDIR/ctx.json"
  gomplate -c .="$BATS_TEST_TMPDIR/ctx.json" -f "$tpl" > "$BATS_TEST_TMPDIR/route.yaml"
  gomplate -c .="$BATS_TEST_TMPDIR/route.yaml" -i '{{ . | data.ToJSON }}'
}

@test "values: the ingress paths point at the ocp Route templates" {
  run grep -E '_INGRESS_PATH' "$PROJECT_ROOT/ocp/values.yaml"

  assert_contains "$output" "\$OVERRIDES_PATH/deployment/templates/$(basename "$INITIAL")"
  assert_contains "$output" "\$OVERRIDES_PATH/deployment/templates/$(basename "$BLUE_GREEN")"
}

@test "routes: publish the scope domain with edge TLS and redirect HTTP" {
  for tpl in "$INITIAL" "$BLUE_GREEN"; do
    route=$(_render "$tpl")

    assert_equal "$(jq -r '.kind' <<< "$route")" "Route"
    assert_equal "$(jq -r '.metadata.namespace' <<< "$route")" "ns-test"
    assert_equal "$(jq -r '.spec.host' <<< "$route")" "scopeslug.apps.example.com"
    assert_equal "$(jq -r '.spec.port.targetPort' <<< "$route")" "10080"
    assert_equal "$(jq -cS '.spec.tls' <<< "$route")" '{"insecureEdgeTerminationPolicy":"Redirect","termination":"edge"}'
  done
}

@test "initial-route: sends all the traffic to the deployment" {
  route=$(_render "$INITIAL")

  assert_equal "$(jq -r '.spec.to.name' <<< "$route")" "d-scope-123-deploy-456"
  assert_equal "$(jq -r '.spec.alternateBackends' <<< "$route")" "null"
}

@test "blue-green-route: splits the traffic by the switched percentage" {
  route=$(_render "$BLUE_GREEN")

  assert_equal "$(jq -cS '.spec.to' <<< "$route")" '{"kind":"Service","name":"d-scope-123-deploy-123","weight":70}'
  assert_equal "$(jq -cS '.spec.alternateBackends' <<< "$route")" '[{"kind":"Service","name":"d-scope-123-deploy-456","weight":30}]'
}

@test "routes: carry the ingress modifiers" {
  for tpl in "$INITIAL" "$BLUE_GREEN"; do
    route=$(_render "$tpl" '.k8s_modifiers = {ingress: {labels: {team: "payments"}, annotations: {"haproxy.router.openshift.io/timeout": "60s"}}}')

    assert_equal "$(jq -r '.metadata.labels.team' <<< "$route")" "payments"
    assert_equal "$(jq -r '.metadata.annotations["haproxy.router.openshift.io/timeout"]' <<< "$route")" "60s"
  done
}
