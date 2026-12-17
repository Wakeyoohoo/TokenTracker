#!/bin/zsh
set -euo pipefail
if [[ $# -gt 1 ]]; then
  print -u2 'Usage: scripts/install-codex-usage-agent.sh [interval-seconds]'
  exit 1
fi
task_root="${0:A:h:h}"
task_interval="${1:-300}"
task_label="com.tokentracker.codex-usage"
task_plist="$HOME/Library/LaunchAgents/$task_label.plist"

mkdir -p "$HOME/Library/LaunchAgents" /tmp/tokentracker
sed -e "s|__FETCH_SCRIPT__|$task_root/scripts/codex-usage.py|g" \
    -e "s|__INTERVAL__|$task_interval|g" \
    "$task_root/packaging/$task_label.plist" > "$task_plist"
plutil -lint "$task_plist"
# Replace any previous copy so only one job fetches quota.
launchctl bootout "gui/$UID/$task_label" 2>/dev/null || true
launchctl bootstrap "gui/$UID" "$task_plist"
launchctl kickstart -k "gui/$UID/$task_label"
print "已安装 $task_label：每 ${task_interval}s 写入 /tmp/tokentracker/codex-usage.json"
