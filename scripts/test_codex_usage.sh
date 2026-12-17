#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
task_test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/tokentracker-codex-usage-tests.XXXXXX")
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$task_test_dir/modules" \
  TokenTracker/Models/ProviderConfig.swift TokenTracker/Models/UsageData.swift \
  TokenTracker/Utilities/Extensions.swift TokenTracker/Providers/UsageProvider.swift \
  TokenTracker/Providers/CodexUsageFileProvider.swift Tests/CodexUsageFileTests.swift \
  -o "$task_test_dir/codex-usage-tests"
"$task_test_dir/codex-usage-tests"
