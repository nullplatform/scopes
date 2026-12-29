#!/usr/bin/env bats
# =============================================================================
# Unit tests for networking/resolve_balancer
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/utils/get_config_value"
  export -f get_config_value
  source "$PROJECT_ROOT/k8s/utils/ensure_namespace_access"
  export -f k8s_labeled_access
  unset NP_RBAC_CLUSTER_ROLE NP_RBAC_SUBJECT

  export SCRIPT="$PROJECT_ROOT/k8s/scope/networking/resolve_balancer"
  export REGION="us-east-1"
  export DNS_TYPE="route53"
  export K8S_NAMESPACE="test-ns"

  export MOCK_KUBECTL_LOG="$(mktemp)"
  export MOCK_INGRESSES='{"items":[]}'
  kubectl() {
    echo "$*" >> "$MOCK_KUBECTL_LOG"
    echo "$MOCK_INGRESSES"
  }
  export -f kubectl

  # Default: aws returns failure (no Route53 record, no ALBs)
  aws() { return 1; }
  export -f aws

  # Temp file for tracking ALB rule counts in mocks
  export MOCK_RULES_FILE="$(mktemp)"

  # Base CONTEXT
  export CONTEXT='{
    "scope": {
      "id": "test-scope-123",
      "domain": "test.nullapps.io"
    },
    "providers": {
      "scope-configurations": {},
      "cloud-providers": {
        "networking": {
          "hosted_public_zone_id": "Z1234567890",
          "hosted_zone_id": "Z0987654321"
        }
      },
      "container-orchestration": {
        "cluster": {
          "namespace": "test-ns"
        },
        "balancer": {
          "public_name": "co-balancer-public",
          "private_name": "co-balancer-private"
        }
      }
    }
  }'
}

teardown() {
  unset -f aws
  unset -f kubectl
  unset -f log
  unset -f get_config_value
  rm -f "$MOCK_RULES_FILE" "$MOCK_KUBECTL_LOG"
  unset ALB_NAME
  unset ADDITIONAL_BALANCERS
  unset MOCK_ALIAS_PREFIX
}

# =============================================================================
# Mock helpers
# =============================================================================

# Sets up aws mock that returns a Route53 record pointing to a specific ALB.
mock_route53_alb() {
  local alb_name="$1"
  local alb_dns="${alb_name}-123.us-east-1.elb.amazonaws.com"

  eval "aws() {
    case \"\$*\" in
      *list-resource-record-sets*)
        echo '${alb_dns}.'
        return 0
        ;;
      *describe-load-balancers*)
        echo '{\"LoadBalancers\":[{\"LoadBalancerName\":\"${alb_name}\",\"DNSName\":\"${alb_dns}\"}]}'
        return 0
        ;;
      *)
        return 1
        ;;
    esac
  }
  export -f aws"
}

# Sets up an aws mock where each hosted zone holds its own Route53 record.
# Args: "zone_id=alb_name" pairs. Zones not listed have no record.
# MOCK_ALIAS_PREFIX (optional) is prepended to the alias target, e.g. "dualstack.".
mock_route53_zones() {
  > "$MOCK_RULES_FILE"
  for pair in "$@"; do
    echo "${pair%%=*} ${pair#*=}" >> "$MOCK_RULES_FILE"
  done

  aws() {
    local zone="" prev=""
    for arg in "$@"; do
      if [ "$prev" = "--hosted-zone-id" ]; then zone="$arg"; fi
      prev="$arg"
    done
    case "$*" in
      *list-resource-record-sets*)
        local alb
        alb=$(grep "^${zone} " "$MOCK_RULES_FILE" | awk '{print $2}')
        if [ -z "$alb" ]; then echo "None"; return 0; fi
        echo "${MOCK_ALIAS_PREFIX:-}${alb}-123.us-east-1.elb.amazonaws.com."
        ;;
      *describe-load-balancers*--names*)
        return 1
        ;;
      *describe-load-balancers*)
        awk '{print $2}' "$MOCK_RULES_FILE" | jq -R '{LoadBalancerName: ., DNSName: (. + "-123.us-east-1.elb.amazonaws.com")}' | jq -s '{LoadBalancers: .}'
        ;;
      *) return 1 ;;
    esac
  }
  export -f aws
}

# Handles the three elbv2 describe-* calls used by get_alb_rule_count.
# Reads rule counts from MOCK_RULES_FILE ("alb_name count" lines).
# Returns non-zero when an ALB name is not found in MOCK_RULES_FILE.
_mock_aws_elbv2_rule_count() {
  case "$*" in
    *describe-load-balancers*--names*)
      local name="" prev=""
      for arg in "$@"; do
        if [ "$prev" = "--names" ]; then name="$arg"; fi
        prev="$arg"
      done
      if ! grep -q "^${name} " "$MOCK_RULES_FILE" 2>/dev/null; then
        return 1
      fi
      echo "arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/${name}/abc"
      ;;
    *describe-listeners*)
      local lb_arn="" prev=""
      for arg in "$@"; do
        if [ "$prev" = "--load-balancer-arn" ]; then lb_arn="$arg"; fi
        prev="$arg"
      done
      local alb_name
      alb_name=$(echo "$lb_arn" | sed 's|.*/app/||;s|/.*||')
      echo "arn:aws:elasticloadbalancing:us-east-1:123:listener/app/${alb_name}/abc/def"
      ;;
    *describe-rules*)
      local listener_arn="" prev=""
      for arg in "$@"; do
        if [ "$prev" = "--listener-arn" ]; then listener_arn="$arg"; fi
        prev="$arg"
      done
      local alb_name
      alb_name=$(echo "$listener_arn" | sed 's|.*/app/||;s|/.*||')
      local count
      count=$(grep "^${alb_name} " "$MOCK_RULES_FILE" | awk '{print $2}')
      if [ -z "$count" ]; then
        return 1
      fi
      local rules='{"Rules": [{"IsDefault": true}'
      local i=0
      while [ "$i" -lt "$count" ]; do
        rules="${rules}, {\"IsDefault\": false}"
        i=$((i + 1))
      done
      echo "${rules}]}"
      ;;
    *)
      return 1
      ;;
  esac
}
export -f _mock_aws_elbv2_rule_count

# Sets up aws mock with no Route53 record but with rule counts for ALBs.
# Write rule counts to MOCK_RULES_FILE as "alb_name count" lines before calling.
# The mock returns ARNs with the name embedded so describe-rules can look up counts.
mock_alb_rules() {
  > "$MOCK_RULES_FILE"
  for pair in "$@"; do
    echo "$pair" >> "$MOCK_RULES_FILE"
  done

  aws() {
    case "$*" in
      *list-resource-record-sets*) echo "None" ;;
      *describe-load-balancers*--names* | *describe-listeners* | *describe-rules*)
        _mock_aws_elbv2_rule_count "$@"
        ;;
      *) return 1 ;;
    esac
  }
  export -f aws
}

# Mocks kubectl so the autocreate dummy ingress of the given ALB exists.
# Args: alb_name [age_seconds] (default 0, a fresh ingress).
mock_dummy_ingress() {
  export MOCK_DUMMY_ALB="$1"
  export MOCK_DUMMY_CREATED=$(jq -nr --argjson age "${2:-0}" 'now - $age | todate')
  kubectl() {
    echo "$*" >> "$MOCK_KUBECTL_LOG"
    case "$*" in
      *"nullplatform-autocreate=true,alb_name=$MOCK_DUMMY_ALB"*)
        echo "{\"items\":[{\"metadata\":{\"name\":\"dummy\",\"creationTimestamp\":\"$MOCK_DUMMY_CREATED\"}}]}"
        ;;
      *) echo '{"items":[]}' ;;
    esac
  }
  export -f kubectl
}

# Sets MOCK_INGRESSES to a list with one ingress per "alb_name:scheme" argument.
mock_ingresses() {
  MOCK_INGRESSES=$(printf '%s\n' "$@" | jq -R 'split(":") | {metadata: {annotations: {
    "alb.ingress.kubernetes.io/load-balancer-name": .[0],
    "alb.ingress.kubernetes.io/scheme": .[1]
  }}}' | jq -sc '{items: .}')
  export MOCK_INGRESSES
}

# =============================================================================
# Default ALB name (no provider config)
# =============================================================================
@test "resolve_balancer: uses default ALB name when no provider config (public)" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT='{ "providers": {} }'

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "k8s-nullplatform-internet-facing"
}

@test "resolve_balancer: uses default ALB name when no provider config (private)" {
  export INGRESS_VISIBILITY="internal"
  export CONTEXT='{ "providers": {} }'

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "k8s-nullplatform-internal"
}

# =============================================================================
# Provider overrides - container-orchestration
# =============================================================================
@test "resolve_balancer: resolves public ALB from container-orchestration provider" {
  export INGRESS_VISIBILITY="internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: resolves private ALB from container-orchestration provider" {
  export INGRESS_VISIBILITY="internal"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-private"
}

# =============================================================================
# Provider overrides - scope-configurations takes priority
# =============================================================================
@test "resolve_balancer: scope-configurations overrides container-orchestration (public)" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.balancer_public_name = "scope-alb-public"')

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "scope-alb-public"
}

@test "resolve_balancer: scope-configurations overrides container-orchestration (private)" {
  export INGRESS_VISIBILITY="internal"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.balancer_private_name = "scope-alb-private"')

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "scope-alb-private"
}

# =============================================================================
# Additional balancers from container-orchestration provider
# =============================================================================
@test "resolve_balancer: reads additional public balancers from container-orchestration" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].balancer.additional_public_names = ["co-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 45" "co-extra-1 10"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-extra-1"
}

@test "resolve_balancer: reads additional private balancers from container-orchestration" {
  export INGRESS_VISIBILITY="internal"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].balancer.additional_private_names = ["co-priv-extra-1"]
  ')
  mock_alb_rules "co-balancer-private 45" "co-priv-extra-1 10"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-priv-extra-1"
}

@test "resolve_balancer: scope-configurations additional balancers override container-orchestration" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["scope-extra-1"] |
    .providers["container-orchestration"].balancer.additional_public_names = ["co-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 45" "scope-extra-1 10" "co-extra-1 5"

  source "$SCRIPT"

  # scope-configurations wins — co-extra-1 is not even a candidate
  assert_equal "$ALB_NAME" "scope-extra-1"
}

# =============================================================================
# Priority 1: Route53 lookup takes precedence over everything
# =============================================================================
@test "resolve_balancer: uses ALB from Route53 when record exists" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

@test "resolve_balancer: Route53 takes priority over additional balancers config" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1", "alb-extra-2"]
  ')
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

@test "resolve_balancer: Route53 takes priority over provider config" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.balancer_public_name = "scope-alb-public"')
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

@test "resolve_balancer: logs when using Route53 ALB" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_route53_alb "alb-from-dns"

  run bash -c 'source "$SCRIPT"'

  assert_contains "$output" "📝 Using ALB 'alb-from-dns' from Route53 record for test.nullapps.io"
}

@test "resolve_balancer: falls through to config when Route53 has no record" {
  export INGRESS_VISIBILITY="internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

# =============================================================================
# Route53 lookup — hosted zone order and alias normalization
# =============================================================================
@test "resolve_balancer: internal scope finds Route53 record that only exists in the private zone" {
  export INGRESS_VISIBILITY="internal"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_private_balancers = ["alb-extra-1"]
  ')
  mock_route53_zones "Z0987654321=alb-from-private-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-private-dns"
}

@test "resolve_balancer: internet-facing scope falls back to the private zone when the public zone has no record" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_route53_zones "Z0987654321=alb-from-private-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-private-dns"
}

@test "resolve_balancer: internal scope prefers the private zone record over the public one" {
  export INGRESS_VISIBILITY="internal"
  mock_route53_zones "Z1234567890=alb-from-public-dns" "Z0987654321=alb-from-private-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-private-dns"
}

@test "resolve_balancer: internet-facing scope prefers the public zone record over the private one" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_route53_zones "Z1234567890=alb-from-public-dns" "Z0987654321=alb-from-private-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-public-dns"
}

@test "resolve_balancer: looks up the private zone when it is the only one configured" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers["cloud-providers"].networking.hosted_public_zone_id)')
  mock_route53_zones "Z0987654321=alb-from-private-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-private-dns"
}

@test "resolve_balancer: matches a Route53 alias that has the dualstack prefix" {
  export INGRESS_VISIBILITY="internal"
  export MOCK_ALIAS_PREFIX="dualstack."
  mock_route53_zones "Z0987654321=alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

@test "resolve_balancer: matches a dualstack alias regardless of case" {
  export INGRESS_VISIBILITY="internal"
  export MOCK_ALIAS_PREFIX="DualStack."
  mock_route53_zones "Z0987654321=alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

# =============================================================================
# Priority 2: additional balancers — least-loaded selection
# =============================================================================
@test "resolve_balancer: selects ALB with fewest rules from candidates (public)" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1", "alb-extra-2"]
  ')
  mock_alb_rules "co-balancer-public 45" "alb-extra-1 12" "alb-extra-2 30"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-extra-1"
}

@test "resolve_balancer: selects ALB with fewest rules from candidates (private)" {
  export INGRESS_VISIBILITY="internal"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_private_balancers = ["alb-priv-extra-1", "alb-priv-extra-2"]
  ')
  mock_alb_rules "co-balancer-private 50" "alb-priv-extra-1 20" "alb-priv-extra-2 5"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-priv-extra-2"
}

@test "resolve_balancer: keeps default ALB when it has fewest rules" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 5" "alb-extra-1 30"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: logs selected ALB when different from default" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 45" "alb-extra-1 12"

  run bash -c 'source "$SCRIPT"'

  assert_contains "$output" "📝 Selected ALB 'alb-extra-1' (12 rules) over default 'co-balancer-public'"
}

@test "resolve_balancer: logs candidate balancers list" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1", "alb-extra-2"]
  ')
  mock_alb_rules "co-balancer-public 10" "alb-extra-1 10" "alb-extra-2 10"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"'

  assert_contains "$output" "🔍 Resolving ALB for visibility=internet-facing (DNS_TYPE=route53)"
  assert_contains "$output" "📋 Candidate balancers (base + additional): co-balancer-public, alb-extra-1, alb-extra-2"
}

# =============================================================================
# AWS API failure handling
# =============================================================================
@test "resolve_balancer: skips candidate when rule count query fails" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1", "alb-extra-2"]
  ')
  # alb-extra-1 not in mock → describe-load-balancers returns 1
  mock_alb_rules "co-balancer-public 45" "alb-extra-2 20"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-extra-2"
}

@test "resolve_balancer: warns when a candidate fails" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-broken"]
  ')
  mock_alb_rules "co-balancer-public 10"

  run bash -c 'source "$SCRIPT"'

  assert_contains "$output" "⚠️  Could not query rules for ALB 'alb-broken', skipping"
}

@test "resolve_balancer: keeps default when all candidates fail" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-broken-1", "alb-broken-2"]
  ')
  aws() {
    case "$*" in
      *list-resource-record-sets*) echo "None"; return 0 ;;
      *) return 1 ;;
    esac
  }
  export -f aws

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

# =============================================================================
# No additional balancers — no AWS calls for rule counts
# =============================================================================
@test "resolve_balancer: does not calculate when no additional balancers configured" {
  export INGRESS_VISIBILITY="internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: handles empty additional balancers array gracefully" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = []
  ')

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

# =============================================================================
# Tie-breaking: first candidate with fewest rules wins
# =============================================================================
@test "resolve_balancer: picks first candidate on tie" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1", "alb-extra-2"]
  ')
  mock_alb_rules "co-balancer-public 10" "alb-extra-1 10" "alb-extra-2 10"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

# =============================================================================
# DNS_TYPE guard — non-route53 skips Route53 lookup and load balancing
# =============================================================================
@test "resolve_balancer: skips Route53 and load balancing for external_dns" {
  export INGRESS_VISIBILITY="internet-facing"
  export DNS_TYPE="external_dns"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: skips Route53 and load balancing for azure" {
  export INGRESS_VISIBILITY="internet-facing"
  export DNS_TYPE="azure"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: uses provider config for non-route53 (private)" {
  export INGRESS_VISIBILITY="internal"
  export DNS_TYPE="external_dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-private"
}

@test "resolve_balancer: logs skip message for non-route53 DNS" {
  export INGRESS_VISIBILITY="internet-facing"
  export DNS_TYPE="external_dns"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"'

  assert_contains "$output" "DNS type is 'external_dns', skipping Route53 lookup and load balancing"
}

# =============================================================================
# LoadBalancerNotFound treated as 0 rules (concurrent autocreate race case)
# =============================================================================
@test "resolve_balancer: LoadBalancerNotFound is treated as 0 rules and the in-flight ALB wins selection" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["in-flight-alb"]
  ')

  aws() {
    case "$*" in
      *list-resource-record-sets*) echo "None"; return 0 ;;
      *describe-load-balancers*--names*in-flight-alb*)
        echo "An error occurred (LoadBalancerNotFound) when calling the DescribeLoadBalancers operation" >&2
        return 254
        ;;
      *describe-load-balancers*--names*)
        echo "arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/co-balancer-public/abc"
        return 0
        ;;
      *describe-listeners*)
        echo "arn:aws:elasticloadbalancing:us-east-1:123:listener/app/co-balancer-public/abc/def"
        return 0
        ;;
      *describe-rules*)
        local rules='{"Rules": [{"IsDefault": true}'
        local i=0
        while [ $i -lt 50 ]; do
          rules="${rules}, {\"IsDefault\": false}"
          i=$((i + 1))
        done
        rules="${rules}]}"
        echo "$rules"
        return 0
        ;;
      *) return 1 ;;
    esac
  }
  export -f aws
  mock_dummy_ingress "in-flight-alb"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "🔍 Resolving ALB for visibility=internet-facing (DNS_TYPE=route53)"
  assert_contains "$output" "📋 Candidate balancers (base + additional): co-balancer-public, in-flight-alb"
  assert_contains "$output" "📋 ALB 'co-balancer-public': 50 rules"
  assert_contains "$output" "📋 ALB 'in-flight-alb' not yet visible in AWS (likely being provisioned); treating as 0 rules"
  assert_contains "$output" "📋 ALB 'in-flight-alb': 0 rules"
  assert_contains "$output" "📝 Selected ALB 'in-flight-alb' (0 rules) over default 'co-balancer-public'"
  assert_contains "$output" "ALB_NAME=in-flight-alb"
}

# Mocks aws with a full base ALB (60 rules) and a missing ALB (LoadBalancerNotFound).
mock_base_full_and_missing_alb() {
  aws() {
    case "$*" in
      *list-resource-record-sets*) echo "None"; return 0 ;;
      *describe-load-balancers*--names*missing-alb*)
        echo "An error occurred (LoadBalancerNotFound) when calling the DescribeLoadBalancers operation" >&2
        return 254
        ;;
      *describe-load-balancers*--names* | *describe-listeners* | *describe-rules*)
        _mock_aws_elbv2_rule_count "$@"
        ;;
      *) return 1 ;;
    esac
  }
  export -f aws
  echo "co-balancer-public 60" > "$MOCK_RULES_FILE"
}

@test "resolve_balancer: skips an ALB missing in AWS with no dummy ingress and autocreates" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb

  cat > "$BATS_TEST_TMPDIR/autocreate_alb_stub" <<'STUB'
export ALB_NAME="auto-public-stubbed"
export ALB_AUTOCREATED="true"
STUB
  PATCHED_SCRIPT="$BATS_TEST_TMPDIR/resolve_balancer_patched"
  sed "s|\\\$_RESOLVE_BALANCER_DIR/autocreate_alb|$BATS_TEST_TMPDIR/autocreate_alb_stub|" "$SCRIPT" > "$PATCHED_SCRIPT"

  run bash -c "export LOG_LEVEL=debug; source '$PATCHED_SCRIPT'; echo \"ALB_NAME=\$ALB_NAME ALB_AUTOCREATED=\$ALB_AUTOCREATED\""

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  ALB 'missing-alb' is registered in the provider but does not exist in AWS and is not being provisioned, skipping"
  assert_contains "$output" "🔧 Best candidate ALB 'co-balancer-public' is at or above capacity (60/50); triggering autocreate"
  assert_contains "$output" "ALB_NAME=auto-public-stubbed ALB_AUTOCREATED=true"
  assert_contains "$(cat "$MOCK_KUBECTL_LOG")" "get ingress -A -l nullplatform-autocreate=true,alb_name=missing-alb -o json"
}

@test "resolve_balancer: checks the dummy ingress only in the scope's namespace when ingresses cannot be listed across namespaces" {
  export INGRESS_VISIBILITY="internet-facing" NP_RBAC_CLUSTER_ROLE="scopes-role" NP_RBAC_SUBJECT="agents:worker" K8S_NAMESPACE="team-a"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  export MOCK_KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  kubectl() { echo "$*" >> "$MOCK_KUBECTL_LOG"; echo '{"items": []}'; }
  export -f kubectl

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$MOCK_KUBECTL_LOG")" "get ingress -n team-a -l nullplatform-autocreate=true,alb_name=missing-alb -o json"
}

@test "resolve_balancer: treats a missing ALB as in-flight when the dummy ingress check fails" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  kubectl() { echo "Error from server (Forbidden)" >&2; return 1; }
  export -f kubectl

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not list ingresses to check whether ALB 'missing-alb' is being provisioned; assuming it is"
  assert_contains "$output" "ALB_NAME=missing-alb"
}

# Runs resolve_balancer with autocreate_alb replaced by a stub that exports a new ALB name.
run_with_autocreate_stub() {
  cat > "$BATS_TEST_TMPDIR/autocreate_alb_stub" <<'STUB'
export ALB_NAME="auto-public-stubbed"
export ALB_AUTOCREATED="true"
STUB
  PATCHED_SCRIPT="$BATS_TEST_TMPDIR/resolve_balancer_patched"
  sed "s|\\\$_RESOLVE_BALANCER_DIR/autocreate_alb|$BATS_TEST_TMPDIR/autocreate_alb_stub|" "$SCRIPT" > "$PATCHED_SCRIPT"
  run bash -c "export LOG_LEVEL=debug; source '$PATCHED_SCRIPT'; echo \"ALB_NAME=\$ALB_NAME ALB_AUTOCREATED=\$ALB_AUTOCREATED\""
}

@test "resolve_balancer: logs a single warning for an ALB missing in AWS" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  [[ "$output" != *"Could not query rules for ALB 'missing-alb'"* ]]
}

@test "resolve_balancer: uses the base ALB under capacity over an ALB missing in AWS, without autocreate" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="75"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb

  run_with_autocreate_stub

  assert_equal "$status" "0"
  assert_contains "$output" "ALB_NAME=co-balancer-public ALB_AUTOCREATED="
  [[ "$output" != *"triggering autocreate"* ]]
}

@test "resolve_balancer: skips an ALB missing in AWS whose dummy ingress is older than the autocreate timeout" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  mock_dummy_ingress "missing-alb" 361

  run_with_autocreate_stub

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  ALB 'missing-alb' is registered in the provider but does not exist in AWS and is not being provisioned, skipping"
  assert_contains "$output" "ALB_NAME=auto-public-stubbed ALB_AUTOCREATED=true"
}

@test "resolve_balancer: the dummy ingress age limit follows ALB_AUTOCREATE_TIMEOUT_SECONDS" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_TIMEOUT_SECONDS="600"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  mock_dummy_ingress "missing-alb" 361

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "ALB_NAME=missing-alb"
}

@test "resolve_balancer: treats a missing ALB as in-flight when kubectl returns output that is not JSON" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  kubectl() { echo "not json"; }
  export -f kubectl

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not read ingresses to check whether ALB 'missing-alb' is being provisioned; assuming it is"
  assert_contains "$output" "ALB_NAME=missing-alb"
}

@test "resolve_balancer: skips an internal ALB missing in AWS and autocreates" {
  export INGRESS_VISIBILITY="internal"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_private_balancers = ["missing-alb"]
  ')
  mock_base_full_and_missing_alb
  echo "co-balancer-private 60" > "$MOCK_RULES_FILE"

  run_with_autocreate_stub

  assert_equal "$status" "0"
  assert_contains "$output" "🔧 Best candidate ALB 'co-balancer-private' is at or above capacity (60/50); triggering autocreate"
  assert_contains "$output" "ALB_AUTOCREATED=true"
}

@test "resolve_balancer: does not check for a dummy ingress when the ALB exists or the AWS error is not LoadBalancerNotFound" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["throttled-alb"]
  ')
  aws() {
    case "$*" in
      *list-resource-record-sets*) echo "None" ;;
      *describe-load-balancers*--names*throttled-alb*)
        echo "An error occurred (Throttling) when calling the DescribeLoadBalancers operation" >&2
        return 254
        ;;
      *describe-load-balancers*--names* | *describe-listeners* | *describe-rules*)
        _mock_aws_elbv2_rule_count "$@"
        ;;
      *) return 1 ;;
    esac
  }
  export -f aws
  echo "co-balancer-public 10" > "$MOCK_RULES_FILE"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not query rules for ALB 'throttled-alb', skipping"
  [[ "$(cat "$MOCK_KUBECTL_LOG")" != *"nullplatform-autocreate"* ]]
}

@test "resolve_balancer: does not autocreate outside scope creation even if candidates are full" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  unset ALB_AUTOCREATE_ALLOWED
  export ALB_MAX_CAPACITY="50"
  mock_alb_rules "co-balancer-public 60"

  run_with_autocreate_stub

  assert_equal "$status" "0"
  assert_contains "$output" "📋 Best candidate ALB 'co-balancer-public' is over capacity (60/50); autocreate only runs on scope creation"
  assert_contains "$output" "ALB_NAME=co-balancer-public ALB_AUTOCREATED="
}

@test "resolve_balancer: only the scope create workflow allows ALB autocreate" {
  run grep -rl "ALB_AUTOCREATE_ALLOWED" "$PROJECT_ROOT/k8s" --include=*.yaml

  assert_equal "$output" "$PROJECT_ROOT/k8s/scope/workflows/create.yaml"
}

# =============================================================================
# Autocreate trigger
# =============================================================================
@test "resolve_balancer: sources autocreate_alb and logs full trigger sequence when all candidates over threshold" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 60" "alb-extra-1 55"

  # Stub autocreate_alb so the trigger path runs end-to-end without requiring
  # gomplate / np. The stub exports the new ALB name as the real script would.
  cat > "$BATS_TEST_TMPDIR/autocreate_alb_stub" <<'STUB'
export ALB_NAME="auto-public-stubbed"
export ALB_AUTOCREATED="true"
STUB
  PATCHED_SCRIPT="$BATS_TEST_TMPDIR/resolve_balancer_patched"
  AUTOCREATE_STUB="$BATS_TEST_TMPDIR/autocreate_alb_stub"
  sed "s|\\\$_RESOLVE_BALANCER_DIR/autocreate_alb|$AUTOCREATE_STUB|" "$SCRIPT" > "$PATCHED_SCRIPT"

  run bash -c "export LOG_LEVEL=debug; source '$PATCHED_SCRIPT'; echo \"ALB_NAME=\$ALB_NAME ALB_AUTOCREATED=\$ALB_AUTOCREATED\""

  assert_equal "$status" "0"
  assert_contains "$output" "📋 ALB 'co-balancer-public': 60 rules"
  assert_contains "$output" "📋 ALB 'alb-extra-1': 55 rules"
  assert_contains "$output" "🔧 Best candidate ALB 'alb-extra-1' is at or above capacity (55/50); triggering autocreate"
  assert_contains "$output" "ALB_NAME=auto-public-stubbed ALB_AUTOCREATED=true"
}

@test "resolve_balancer: does not autocreate (no trigger log) when feature disabled even if candidates full" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="false"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 60" "alb-extra-1 55"

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Selected ALB 'alb-extra-1' (55 rules) over default 'co-balancer-public'"
  assert_contains "$output" "ALB_NAME=alb-extra-1"
  # No autocreate trigger log
  [[ "$output" != *"triggering autocreate"* ]]
}

@test "resolve_balancer: does not autocreate when at least one candidate below threshold" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="50"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 60" "alb-extra-1 10"

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Selected ALB 'alb-extra-1' (10 rules) over default 'co-balancer-public'"
  assert_contains "$output" "ALB_NAME=alb-extra-1"
  [[ "$output" != *"triggering autocreate"* ]]
}

@test "resolve_balancer: triggers autocreate on single-ALB setup (no additional balancers) when over capacity" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="10"
  # No additional_public_balancers — pool is just the base ALB
  mock_alb_rules "co-balancer-public 16"

  cat > "$BATS_TEST_TMPDIR/autocreate_alb_stub" <<'STUB'
export ALB_NAME="auto-public-stubbed"
export ALB_AUTOCREATED="true"
STUB
  PATCHED_SCRIPT="$BATS_TEST_TMPDIR/resolve_balancer_patched"
  AUTOCREATE_STUB="$BATS_TEST_TMPDIR/autocreate_alb_stub"
  sed "s|\\\$_RESOLVE_BALANCER_DIR/autocreate_alb|$AUTOCREATE_STUB|" "$SCRIPT" > "$PATCHED_SCRIPT"

  run bash -c "export LOG_LEVEL=debug; source '$PATCHED_SCRIPT'; echo \"ALB_NAME=\$ALB_NAME ALB_AUTOCREATED=\$ALB_AUTOCREATED\""

  assert_equal "$status" "0"
  assert_contains "$output" "📋 No additional balancers configured; candidate pool is just the base ALB 'co-balancer-public'"
  assert_contains "$output" "📋 ALB 'co-balancer-public': 16 rules"
  assert_contains "$output" "🔧 Best candidate ALB 'co-balancer-public' is at or above capacity (16/10); triggering autocreate"
  assert_contains "$output" "ALB_NAME=auto-public-stubbed ALB_AUTOCREATED=true"
}

@test "resolve_balancer: single-ALB setup over capacity but autocreate disabled logs reason and lets validate reject" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="false"
  export ALB_MAX_CAPACITY="10"
  mock_alb_rules "co-balancer-public 16"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "📋 ALB 'co-balancer-public': 16 rules"
  assert_contains "$output" "📋 Best candidate ALB 'co-balancer-public' is over capacity (16/10) but autocreate is disabled; validate_alb_capacity will reject the deployment"
  assert_contains "$output" "ALB_NAME=co-balancer-public"
}

@test "resolve_balancer: emits full warn when ALB_MAX_CAPACITY is non-numeric and skips autocreate" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_AUTOCREATE_ENABLED="true"
  export ALB_AUTOCREATE_ALLOWED="true"
  export ALB_MAX_CAPACITY="not-a-number"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 60" "alb-extra-1 55"

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  ALB_MAX_CAPACITY must be numeric, got: 'not-a-number' — skipping autocreate evaluation"
  assert_contains "$output" "ALB_NAME=alb-extra-1"
  [[ "$output" != *"triggering autocreate"* ]]
}

# =============================================================================
# Priority 2: existing ingress of the scope
# =============================================================================
@test "resolve_balancer: uses ALB from the scope's existing ingress when Route53 has no record" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 45" "alb-extra-1 10"
  mock_ingresses "alb-from-ingress:internet-facing"

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "📝 Using ALB 'alb-from-ingress' from the existing ingress of scope test-scope-123"
  assert_contains "$output" "ALB_NAME=alb-from-ingress"
}

@test "resolve_balancer: looks up the ingress by scope_id label in the scope namespace" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_ingresses "alb-from-ingress:internet-facing"

  source "$SCRIPT"

  assert_equal "$(cat "$MOCK_KUBECTL_LOG")" "get ingress -n test-ns -l scope_id=test-scope-123,nullplatform=true -o json"
}

@test "resolve_balancer: Route53 takes priority over the existing ingress" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_route53_alb "alb-from-dns"
  mock_ingresses "alb-from-ingress:internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
  assert_equal "$(cat "$MOCK_KUBECTL_LOG")" ""
}

@test "resolve_balancer: uses the ingress ALB even when its scheme differs from the visibility" {
  export INGRESS_VISIBILITY="internal"
  mock_ingresses "alb-public:internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-public"
}

@test "resolve_balancer: skips the ingress lookup for non-route53 DNS" {
  export INGRESS_VISIBILITY="internet-facing"
  export DNS_TYPE="external_dns"
  mock_ingresses "alb-from-ingress:internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
  assert_equal "$(cat "$MOCK_KUBECTL_LOG")" ""
}

@test "resolve_balancer: warns and uses the first ALB when the scope's ingresses point to different ALBs" {
  export INGRESS_VISIBILITY="internet-facing"
  mock_ingresses "alb-b:internet-facing" "alb-a:internet-facing" "alb-b:internet-facing"

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Ingresses of scope test-scope-123 point to more than one ALB (alb-a, alb-b); using 'alb-a'"
  assert_contains "$output" "ALB_NAME=alb-a"
}

@test "resolve_balancer: warns and falls through to load balancing when the ingress lookup fails" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["scope-configurations"].networking.additional_public_balancers = ["alb-extra-1"]
  ')
  mock_alb_rules "co-balancer-public 45" "alb-extra-1 10"
  kubectl() { echo "Error from server (Forbidden): ingresses is forbidden" >&2; return 1; }
  export -f kubectl

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not list the ingresses of scope test-scope-123 in namespace 'test-ns': Error from server (Forbidden): ingresses is forbidden"
  assert_contains "$output" "ALB_NAME=alb-extra-1"
}

@test "resolve_balancer: logs when no ingress exists for the scope" {
  export INGRESS_VISIBILITY="internet-facing"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"'

  assert_contains "$output" "📋 No existing ingress for scope test-scope-123"
}

# =============================================================================
# Route53 lookup flag
# =============================================================================
@test "resolve_balancer: skips Route53 and uses the ingress when ALB_ROUTE53_LOOKUP_ENABLED is false" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_ROUTE53_LOOKUP_ENABLED="false"
  mock_route53_alb "alb-from-dns"
  mock_ingresses "alb-from-ingress:internet-facing"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_contains "$output" "📋 Route53 lookup disabled; skipping DNS record check"
  assert_contains "$output" "ALB_NAME=alb-from-ingress"
}

@test "resolve_balancer: scope-configurations alb_route53_lookup_enabled false skips Route53" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.alb_route53_lookup_enabled = false')
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: container-orchestration route53_lookup_enabled false skips Route53" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].balancer.route53_lookup_enabled = false')
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: Route53 lookup stays on when the flag is unset" {
  export INGRESS_VISIBILITY="internet-facing"
  unset ALB_ROUTE53_LOOKUP_ENABLED
  mock_route53_alb "alb-from-dns"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-dns"
}

@test "resolve_balancer: ignores an ALB name with an embedded newline from the ingress" {
  export INGRESS_VISIBILITY="internet-facing"
  export MOCK_INGRESSES=$(jq -nc '{items: [{metadata: {annotations: {
    "alb.ingress.kubernetes.io/load-balancer-name": "evil\n---\nkind: Secret",
    "alb.ingress.kubernetes.io/scheme": "internet-facing"
  }}}]}')

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Ignoring invalid ALB name in an ingress of scope test-scope-123: \$'evil\\n---\\nkind: Secret'"
  assert_contains "$output" "📋 No existing ingress for scope test-scope-123"
  assert_contains "$output" "ALB_NAME=co-balancer-public"
}

@test "resolve_balancer: ignores an ALB name with a quote and keeps the valid one" {
  export INGRESS_VISIBILITY="internet-facing"
  export MOCK_INGRESSES=$(jq -nc '{items: [
    {metadata: {annotations: {"alb.ingress.kubernetes.io/load-balancer-name": "bad\"name", "alb.ingress.kubernetes.io/scheme": "internet-facing"}}},
    {metadata: {annotations: {"alb.ingress.kubernetes.io/load-balancer-name": "good-alb", "alb.ingress.kubernetes.io/scheme": "internet-facing"}}}
  ]}')

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Ignoring invalid ALB name in an ingress of scope test-scope-123: bad\\\"name"
  assert_contains "$output" "ALB_NAME=good-alb"
}

@test "resolve_balancer: ignores an ingress without the load-balancer-name annotation" {
  export INGRESS_VISIBILITY="internet-facing"
  export MOCK_INGRESSES='{"items":[{"metadata":{"annotations":{"alb.ingress.kubernetes.io/scheme":"internet-facing"}}},{"metadata":{}}]}'

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
}

@test "resolve_balancer: skips the ingress lookup when the scope has no id" {
  export INGRESS_VISIBILITY="internet-facing"
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.scope.id)')
  mock_ingresses "alb-from-ingress:internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "co-balancer-public"
  assert_equal "$(cat "$MOCK_KUBECTL_LOG")" ""
}

@test "resolve_balancer: provider alb_route53_lookup_enabled false wins over ALB_ROUTE53_LOOKUP_ENABLED true from values" {
  export INGRESS_VISIBILITY="internet-facing"
  export ALB_ROUTE53_LOOKUP_ENABLED="true"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.alb_route53_lookup_enabled = false')
  mock_route53_alb "alb-from-dns"
  mock_ingresses "alb-from-ingress:internet-facing"

  source "$SCRIPT"

  assert_equal "$ALB_NAME" "alb-from-ingress"
}

@test "resolve_balancer: logs the Route53 lookup when no record exists" {
  export INGRESS_VISIBILITY="internet-facing"

  run bash -c 'export LOG_LEVEL=debug; source "$SCRIPT"'

  assert_contains "$output" "📋 Looking up Route53 alias for domain 'test.nullapps.io'..."
  assert_contains "$output" "📋 No Route53 record found"
  assert_contains "$output" "📋 Evaluating candidate pool"
}

@test "resolve_balancer: warns when kubectl returns ingresses that are not JSON" {
  export INGRESS_VISIBILITY="internet-facing"
  export MOCK_INGRESSES='not json'

  run bash -c 'source "$SCRIPT"; echo "ALB_NAME=$ALB_NAME"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Could not read the ingresses of scope test-scope-123: jq: parse error: Invalid numeric literal at line 1, column 4"
  assert_contains "$output" "ALB_NAME=co-balancer-public"
}
