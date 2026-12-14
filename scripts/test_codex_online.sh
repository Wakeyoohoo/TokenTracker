#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
task_test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/tokentracker-codex-online-tests.XXXXXX")
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$task_test_dir/modules" \
  TokenTracker/Models/ProviderConfig.swift TokenTracker/Models/UsageData.swift \
  TokenTracker/Utilities/Extensions.swift TokenTracker/Providers/UsageProvider.swift \
  TokenTracker/Providers/CodexLocalProvider.swift TokenTracker/Providers/CodexOnlineQuotaProvider.swift \
  Tests/CodexOnlineTests.swift \
  -o "$task_test_dir/codex-online-tests"
"$task_test_dir/codex-online-tests"
