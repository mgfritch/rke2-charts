#!/bin/bash
set -eu

source $(dirname $0)/create-issue.sh

ISSUE_TITLE="Updatecli failed for calico ${CALICO_VERSION}"
trap report-error EXIT INT

IMAGES_UPDATED=false
CHART_UPDATED=false

if [ -n "$CALICO_PRIME_VERSION" ] || [ -n "${CALICO_OPERATOR_PRIME_VERSION:-}" ]; then
	GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico' make prepare
	values=packages/rke2-calico/charts/values.yaml
	yq_expr=""

	if [ -n "$CALICO_PRIME_VERSION" ]; then
		current_calico_prime_version=$(yq '.global.prime.imageTagOverrides[]' "$values" | sort -u)
		if [ -z "$current_calico_prime_version" ]; then
			echo "Unable to find the Calico Prime image tag overrides in $values" >&2
			exit 1
		fi
		if [ "$current_calico_prime_version" != "$CALICO_PRIME_VERSION" ]; then
			echo "Updating Calico Prime images to $CALICO_PRIME_VERSION"
			yq_expr="${yq_expr:+$yq_expr | }.global.prime.imageTagOverrides[] |= strenv(CALICO_PRIME_VERSION)"
		fi
	fi

	if [ -n "${CALICO_OPERATOR_PRIME_VERSION:-}" ]; then
		current_calico_operator_prime_version=$(yq '.global.prime.operator.version // ""' "$values")
		if [ -z "$current_calico_operator_prime_version" ]; then
			echo "Unable to find the Calico Prime operator image version in $values" >&2
			exit 1
		fi
		if [ "$current_calico_operator_prime_version" != "$CALICO_OPERATOR_PRIME_VERSION" ]; then
			echo "Updating Calico Prime operator image to $CALICO_OPERATOR_PRIME_VERSION"
			yq_expr="${yq_expr:+$yq_expr | }.global.prime.operator.version = strenv(CALICO_OPERATOR_PRIME_VERSION)"
		fi
	fi

	if [ -n "$yq_expr" ]; then
		# Diff yq's round-trip of the file against the edited output so only the changed values
		# are in the diff, then apply it whitespace-insensitively to keep the file's formatting.
		diff -U0 <(yq '.' "$values") \
			<(CALICO_PRIME_VERSION="$CALICO_PRIME_VERSION" \
				CALICO_OPERATOR_PRIME_VERSION="${CALICO_OPERATOR_PRIME_VERSION:-}" \
				yq "$yq_expr" "$values") \
			| patch -l "$values"
		find packages/rke2-calico/charts -name '*.orig' -delete
		GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico' make patch
		IMAGES_UPDATED=true
	fi
	make clean
fi

if [ "$IMAGES_UPDATED" = true ]; then
	package_version=$(yq '.packageVersion' packages/rke2-calico/package.yaml)
	new_version=$(printf "%02d" $((10#$package_version + 1)))
	yq -i ".packageVersion = $new_version" packages/rke2-calico/package.yaml
fi

if [ -n "$CALICO_VERSION" ]; then
	current_calico_version=$(yq '.url | capture("/download/(?P<v>v[0-9.]+)/").v' packages/rke2-calico/package.yaml)
	if [ "$current_calico_version" != "$CALICO_VERSION" ]; then
		echo "Updating Calico chart to $CALICO_VERSION"
		mkdir workdir
		wget -P workdir/ https://github.com/projectcalico/calico/releases/download/$CALICO_VERSION/tigera-operator-$CALICO_VERSION.tgz
		tar --directory=workdir -xf workdir/tigera-operator-$CALICO_VERSION.tgz tigera-operator/values.yaml
		current_tigera_operator_version=$(yq '.tigeraOperator.version' workdir/tigera-operator/values.yaml)
		rm -fr workdir
		sed -i "s/ version: .*/ version: $CALICO_VERSION/g" packages/rke2-calico/generated-changes/patch/Chart.yaml.patch
		sed -i "s/^   version: .*/   version: $current_tigera_operator_version/g" packages/rke2-calico/generated-changes/patch/values.yaml.patch
		sed -i "s/   tag: .*/   tag: $CALICO_VERSION/g" packages/rke2-calico/generated-changes/patch/values.yaml.patch
		sed -i "s/ appVersion: .*/ appVersion: $CALICO_VERSION/g" packages/rke2-calico-crd/generated-changes/patch/Chart.yaml.patch
		sed -i "s/ version: .*/ version: $CALICO_VERSION/g" packages/rke2-calico-crd/generated-changes/patch/Chart.yaml.patch
		yq -i ".url = \"https://github.com/projectcalico/calico/releases/download/$CALICO_VERSION/tigera-operator-$CALICO_VERSION.tgz\" |
			.packageVersion = 01" packages/rke2-calico/package.yaml
		yq -i ".url = \"https://github.com/projectcalico/calico/releases/download/$CALICO_VERSION/crd.projectcalico.org.v1-$CALICO_VERSION.tgz\" |
			.packageVersion = 01" packages/rke2-calico-crd/package.yaml
		CHART_UPDATED=true
	fi
fi

if [ "$IMAGES_UPDATED" = true ] || [ "$CHART_UPDATED" = true ]; then
	GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico' make prepare
	GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico-crd' make prepare
	find packages/rke2-calico/charts -name '*.orig' -delete
	find packages/rke2-calico-crd/charts -name '*.orig' -delete
	GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico' make patch
	GOCACHE='/home/runner/.cache/go-build' GOPATH='/home/runner/go' PACKAGE='rke2-calico-crd' make patch
	make clean
fi
