#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
task_test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/tokentracker-provider-state-tests.XXXXXX")
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$task_test_dir/modules" \
  TokenTracker/Models/UsageData.swift Tests/ProviderStateTests.swift \
  -o "$task_test_dir/provider-state-tests"
"$task_test_dir/provider-state-tests"
