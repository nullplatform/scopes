#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export NRN="organization=1:account=2"
  command -v gomplate >/dev/null 2>&1 || skip "gomplate not installed"
}

render() {
  gomplate -f "$PROJECT_ROOT/k8s/specs/service-spec.json.tpl"
}

@test "service spec: service_to_service_name is an optional DNS-1035 string" {
  local expected
  expected=$(cat <<'EOF2'
{
  "type": "string",
  "title": "Cluster-local URL name",
  "pattern": "^[a-z]([-a-z0-9]*[a-z0-9])?$",
  "maxLength": 63,
  "description": "Name the scope's cluster-local URL starts with ({name}.{namespace}.svc.cluster.local). Empty: {app}-{scope}, or the provider's URL name pattern. Changing it is on you: clients of the old URL stop resolving, and the deploy fails if a Service with this name already exists in the namespace."
}
false
EOF2
)
  assert_equal "$(render | jq '.attributes.schema | .properties.service_to_service_name, (.required | index("service_to_service_name") != null)')" "$expected"
}

@test "service spec: the Cluster-local URL name category is in ADVANCED" {
  run bash -c "$(declare -f render); PROJECT_ROOT='$PROJECT_ROOT' render | jq -c '.. | objects | select(.options.collapsable.label? == \"ADVANCED\") | .. | objects | select(.label? == \"Cluster-local URL name\")'"
  assert_equal "$output" '{"type":"Category","label":"Cluster-local URL name","elements":[{"type":"Control","scope":"#/properties/service_to_service_name"}]}'
}
