#!/usr/bin/env bats
# =============================================================================
# Unit tests for networking/wait_for_alb
# =============================================================================

setup() {
	export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
	source "$PROJECT_ROOT/testing/assertions.sh"

	log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
	export -f log

	source "$PROJECT_ROOT/k8s/utils/get_config_value"
	export -f get_config_value

	export SCRIPT="$PROJECT_ROOT/k8s/scope/networking/wait_for_alb"
	export REGION="us-east-1"
	export ALB_NAME="test-alb"
	export INGRESS_VISIBILITY="internet-facing"
	export DNS_TYPE="route53"
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="2"

	export CONTEXT='{
		"scope": { "id": "scope-1" },
		"providers": { "container-orchestration": {} }
	}'

	aws() { return 1; }
	export -f aws
}

teardown() {
	unset -f log aws get_config_value kubectl np np_scope_step_begin np_scope_wait_heartbeat np_scope_step_timeout np_scope_explain
	unset ALB_AUTOCREATED KUBECTL_GET_FAILS KUBECTL_DELETE_FAILS NP_PATCH_FAILS
}

# Builds an aws() mock that returns the given state in a single
# describe-load-balancers --output json response. add-tags returns 0.
mock_aws_state() {
	local state="$1"
	local arn="arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/$ALB_NAME/abc"
	eval "aws() {
		case \"\$*\" in
			*describe-load-balancers*)
				echo '{\"LoadBalancers\":[{\"LoadBalancerArn\":\"${arn}\",\"State\":{\"Code\":\"${state}\"}}]}'
				return 0
				;;
			*add-tags*) return 0 ;;
		esac
		return 1
	}
	export -f aws"
}

# =============================================================================
# Active state
# =============================================================================
@test "wait_for_alb: success path logs full sequence when ALB is already active" {
	mock_aws_state "active"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "⏳ Waiting up to 2s for ALB 'test-alb' to become active..."
	assert_contains "$output" "📋 ALB 'test-alb' state: active"
	assert_contains "$output" "✅ ALB 'test-alb' is active"
}

@test "wait_for_alb: honors timeout value in the initial wait log" {
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="120"
	mock_aws_state "active"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "⏳ Waiting up to 120s for ALB 'test-alb' to become active..."
}

# =============================================================================
# Failed state
# =============================================================================
@test "wait_for_alb: exits with full failure log when ALB reaches state=failed" {
	mock_aws_state "failed"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⏳ Waiting up to 2s for ALB 'test-alb' to become active..."
	assert_contains "$output" "📋 ALB 'test-alb' state: failed"
	assert_contains "$output" "❌ ALB 'test-alb' reached state 'failed'"
}

# =============================================================================
# Timeout with full diagnostic log
# =============================================================================
@test "wait_for_alb: timeout emits diagnostic causes and fix hints" {
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="1"
	mock_aws_state "provisioning"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⏳ Waiting up to 1s for ALB 'test-alb' to become active..."
	assert_contains "$output" "📋 ALB 'test-alb' state: provisioning"
	assert_contains "$output" "❌ Timed out after 1s waiting for ALB 'test-alb' to become active"
	assert_contains "$output" "💡 Possible causes:"
	assert_contains "$output" "   The AWS Load Balancer Controller may be slow, mis-configured, or the AWS account may be hitting an ALB quota"
	assert_contains "$output" "🔧 How to fix:"
	assert_contains "$output" "   • Check controller logs: kubectl -n kube-system logs deploy/aws-load-balancer-controller"
	assert_contains "$output" "   • Verify ALB quota: aws service-quotas get-service-quota --service-code elasticloadbalancing --quota-code L-53DA6B97"
}

# =============================================================================
# Heartbeat
# =============================================================================
@test "wait_for_alb: emits heartbeat info log on clean elapsed boundaries" {
	# Shrink the poll interval and the polls-per-heartbeat so the test runs
	# in seconds instead of full 30s intervals. With poll_interval=1 and
	# polls_per_heartbeat=2, the first heartbeat fires after 2 polls and
	# the displayed elapsed is 2*1=2s.
	PATCHED_SCRIPT="$BATS_TEST_TMPDIR/wait_for_alb_patched"
	sed -e 's/^poll_interval=10$/poll_interval=1/' \
	    -e 's/^polls_per_heartbeat=3$/polls_per_heartbeat=2/' \
	    "$SCRIPT" > "$PATCHED_SCRIPT"

	export ALB_AUTOCREATE_TIMEOUT_SECONDS="5"
	mock_aws_state "provisioning"

	run bash -c "source '$PATCHED_SCRIPT'"

	# Times out as expected. We should see at least one heartbeat with a clean
	# elapsed multiple (2s, 4s) — never odd numbers like 3s or 5s.
	assert_equal "$status" "1"
	assert_contains "$output" "⏳ Still waiting for ALB 'test-alb' to become active (provisioning, ~2s elapsed)"
}

# =============================================================================
# Tagging on autocreate
# =============================================================================
@test "wait_for_alb: tags ALB and logs full tag-success message when ALB_AUTOCREATED=true" {
	export ALB_AUTOCREATED="true"
	mock_aws_state "active"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "⏳ Waiting up to 2s for ALB 'test-alb' to become active..."
	assert_contains "$output" "📋 ALB 'test-alb' state: active"
	assert_contains "$output" "✅ ALB 'test-alb' is active"
	assert_contains "$output" "📋 Tagged ALB 'test-alb' with managed-by=autocreate"
}

@test "wait_for_alb: does not tag (no tag log) when ALB_AUTOCREATED is unset" {
	mock_aws_state "active"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "✅ ALB 'test-alb' is active"
	# No tagging log should appear
	[[ "$output" != *"Tagged ALB"* ]]
	[[ "$output" != *"Could not tag ALB"* ]]
}

@test "wait_for_alb: early returns for DNS_TYPE != route53 without polling" {
	export DNS_TYPE="external_dns"
	# If the polling code ran, the default `aws()` returning 1 would loop until
	# timeout (2s) and exit 1. The early-return must skip that entirely.
	aws() { echo "AWS SHOULD NOT BE CALLED" >&2; return 1; }
	export -f aws

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "📋 DNS type is 'external_dns', skipping ALB active-state wait"
	[[ "$output" != *"AWS SHOULD NOT BE CALLED"* ]]
	[[ "$output" != *"Waiting up to"* ]]
}

@test "wait_for_alb: exits with validation error when ALB_AUTOCREATE_TIMEOUT_SECONDS is non-numeric" {
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="not-a-number"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "❌ ALB_AUTOCREATE_TIMEOUT_SECONDS must be a positive integer, got: 'not-a-number'"
}

@test "wait_for_alb: exits with validation error when ALB_AUTOCREATE_TIMEOUT_SECONDS is zero" {
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="0"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "❌ ALB_AUTOCREATE_TIMEOUT_SECONDS must be a positive integer, got: '0'"
}

@test "wait_for_alb: tag failure logs warn with required IAM permission but exits 0" {
	export ALB_AUTOCREATED="true"
	local arn="arn:aws:elasticloadbalancing:us-east-1:123:loadbalancer/app/$ALB_NAME/abc"
	eval "aws() {
		case \"\$*\" in
			*describe-load-balancers*)
				echo '{\"LoadBalancers\":[{\"LoadBalancerArn\":\"${arn}\",\"State\":{\"Code\":\"active\"}}]}'
				return 0
				;;
			*add-tags*) return 1 ;;
		esac
		return 1
	}
	export -f aws"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "0"
	assert_contains "$output" "✅ ALB 'test-alb' is active"
	assert_contains "$output" "⚠️  Could not tag ALB 'test-alb' (audit only — provider registration already succeeded, continuing)"
	assert_contains "$output" "💡 The agent role needs the IAM permission 'elasticloadbalancing:AddTags' on Application Load Balancers in region 'us-east-1' to write the audit tags (nullplatform:managed-by, nullplatform:visibility, nullplatform:created-by-scope-id)"
}

# =============================================================================
# Release of an autocreated ALB that never comes up
# =============================================================================

# kubectl and np mocks that log each call to $CALLS. INGRESSES is what
# `kubectl get ingress -A` returns; KUBECTL_GET_FAILS / KUBECTL_DELETE_FAILS /
# NP_PATCH_FAILS make that call fail.
mock_release() {
	export ALB_AUTOCREATED="true"
	export ALB_AUTOCREATE_TIMEOUT_SECONDS="1"
	export CALLS="$BATS_TEST_TMPDIR/calls"
	: > "$CALLS"
	export CONTEXT='{
		"scope": { "id": "scope-1", "nrn": "organization=1:account=2:namespace=3:application=4:scope=5" },
		"providers": { "container-orchestration": {} }
	}'
	export INGRESSES='{"items":[{"metadata":{"labels":{"nullplatform-autocreate":"true","alb_name":"test-alb"},"annotations":{"alb.ingress.kubernetes.io/group.name":"test-alb"}}}]}'
	kubectl() {
		echo "kubectl $*" >> "$CALLS"
		case "$1" in
			get) [ -z "${KUBECTL_GET_FAILS:-}" ] && echo "$INGRESSES" ;;
			delete) [ -z "${KUBECTL_DELETE_FAILS:-}" ] ;;
		esac
	}
	np() {
		echo "np $*" >> "$CALLS"
		case "$2" in
			list) echo '{"results":[{"id":"prov-1","attributes":{"balancer":{"public_name":"base","additional_public_names":["other-alb","test-alb"]}}}]}' ;;
			patch) [ -z "${NP_PATCH_FAILS:-}" ] ;;
		esac
	}
	export -f kubectl np
	mock_aws_state "provisioning"
}

@test "wait_for_alb: timeout releases the autocreated ALB from the cluster and the provider" {
	mock_release

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "🧹 Released autocreated ALB 'test-alb': deleted its dummy ingress and removed it from the provider"
	calls=$(cat "$CALLS")
	assert_contains "$calls" "kubectl delete ingress --all-namespaces -l nullplatform-autocreate=true,alb_name=test-alb --ignore-not-found"
	assert_contains "$calls" "np provider list --categories container-orchestration --nrn organization=1:account=2:namespace=3:application=4:scope=5 --format json"
	assert_contains "$calls" 'np provider patch --id prov-1 --body {"attributes":{"balancer":{"public_name":"base","additional_public_names":["other-alb"]}}} --no-output'
}

@test "wait_for_alb: state=failed also releases the autocreated ALB" {
	mock_release
	mock_aws_state "failed"

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "❌ ALB 'test-alb' reached state 'failed'"
	assert_contains "$output" "🧹 Released autocreated ALB 'test-alb'"
}

@test "wait_for_alb: keeps the autocreated ALB when another ingress joined its group" {
	mock_release
	export INGRESSES='{"items":[
		{"metadata":{"labels":{"nullplatform-autocreate":"true"},"annotations":{"alb.ingress.kubernetes.io/group.name":"test-alb"}}},
		{"metadata":{"labels":{"nullplatform":"true"},"annotations":{"alb.ingress.kubernetes.io/group.name":"test-alb"}}}
	]}'

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⚠️  Keeping autocreated ALB 'test-alb' registered: 1 other ingresses use it"
	calls=$(cat "$CALLS")
	[[ "$calls" != *"kubectl delete"* ]]
	[[ "$calls" != *"np provider"* ]]
}

@test "wait_for_alb: keeps the autocreated ALB when the ingresses cannot be listed" {
	mock_release
	export KUBECTL_GET_FAILS=1

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⚠️  Could not list ingresses; keeping autocreated ALB 'test-alb' registered"
	[[ "$(cat "$CALLS")" != *"kubectl delete"* ]]
}

@test "wait_for_alb: keeps the ALB registered when the dummy ingress cannot be deleted" {
	mock_release
	export KUBECTL_DELETE_FAILS=1

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⚠️  Could not delete the dummy ingress 'nullplatform-autocreate-test-alb'; keeping ALB 'test-alb' registered"
	[[ "$(cat "$CALLS")" != *"np provider"* ]]
}

@test "wait_for_alb: warns when the provider cannot be patched" {
	mock_release
	export NP_PATCH_FAILS=1

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_contains "$output" "⚠️  Deleted the dummy ingress but could not remove 'test-alb' from the container-orchestration provider; remove it from additional_public_names / additional_private_names"
}

@test "wait_for_alb: timeout without autocreate releases nothing" {
	mock_release
	unset ALB_AUTOCREATED

	run bash -c 'source "$SCRIPT"'

	assert_equal "$status" "1"
	assert_empty "$(cat "$CALLS")"
}

@test "wait_for_alb: timeout explain says what follows the release" {
	mock_release
	np_scope_step_begin() { :; }
	np_scope_wait_heartbeat() { :; }
	np_scope_step_timeout() { :; }
	np_scope_explain() { echo "explain: $*"; }
	export -f np_scope_step_begin np_scope_wait_heartbeat np_scope_step_timeout np_scope_explain

	run bash -c 'source "$SCRIPT"'
	assert_contains "$output" "--next The next scope creation autocreates a new ALB"

	export KUBECTL_GET_FAILS=1
	run bash -c 'source "$SCRIPT"'
	assert_contains "$output" "--next Remove 'test-alb' from the provider's additional_*_names and delete ingress 'nullplatform-autocreate-test-alb'"
}
