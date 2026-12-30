#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
task_test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/tokentracker-secretstore-tests.XXXXXX")
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$task_test_dir/modules" \
  TokenTracker/Storage/SecretStore.swift TokenTracker/Storage/FileBackend.swift \
  Tests/SecretStoreTests.swift \
  -o "$task_test_dir/secretstore-tests"
"$task_test_dir/secretstore-tests"
