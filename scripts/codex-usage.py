#!/usr/bin/env python3
"""Single Codex quota fetcher.

Calls `codex app-server` -> account/rateLimits/read, falling back to the newest
local session event when the CLI or the request is unavailable. Writes the
unified JSON to a fixed path; every other consumer reads that file instead of
talking to Codex or scanning session logs.

Output fields (both sources): source (api|snapshot), sampledAt (UTC ISO 8601),
fiveHour/weekly {usedPct, resetsAt}, credits {balance, availableCount}, plan.
In snapshot mode sampledAt is the event timestamp; credits/plan are null.
"""

import datetime
import json
import os
import select
import shutil
import subprocess
import sys
import time

DEFAULT_OUTPUT = "/tmp/tokentracker/codex-usage.json"
# app-server 冷启动在负载下可能超过 15s，等太短会直接回退旧快照。
SERVER_TIMEOUT = 45.0
TAIL_BYTES = 262_144
MAX_FILES = 32
CODEX_CANDIDATES = ("/opt/homebrew/bin/codex", "/usr/local/bin/codex")


def iso_utc(moment):
    return moment.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(text):
    if not isinstance(text, str) or not text:
        return None
    value = text.strip()
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    try:
        moment = datetime.datetime.fromisoformat(value)
    except ValueError:
        return None
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=datetime.timezone.utc)
    return moment


def loadavg_text():
    try:
        return "%.2f" % os.getloadavg()[0]
    except OSError:
        return "unknown"


def find_codex():
    override = os.environ.get("TOKENTRACKER_CODEX_BIN")
    if override:
        return override if os.access(override, os.X_OK) else None
    found = shutil.which("codex")
    if found:
        return found
    for candidate in CODEX_CANDIDATES:
        if os.access(candidate, os.X_OK):
            return candidate
    return None


# MARK: - app-server


def rpc_rate_limits(codex):
    """Returns (id==2 result, failure text); result is None on any failure."""
    requests = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize",
         "params": {"clientInfo": {"name": "tokentracker", "version": "1.0"}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read", "params": {}},
    ]
    # Homebrew's codex wrapper execs node, so its own bin dir must stay on PATH.
    environment = os.environ.copy()
    environment["PATH"] = os.path.dirname(codex) + os.pathsep + environment.get("PATH", "/usr/bin:/bin")
    try:
        process = subprocess.Popen(
            [codex, "app-server"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, bufsize=1, env=environment,
        )
    except OSError as error:
        return None, "app-server 启动失败: %s" % error
    try:
        for request in requests:
            process.stdin.write(json.dumps(request) + "\n")
        process.stdin.flush()
        started = time.monotonic()
        deadline = started + SERVER_TIMEOUT
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None, "app-server 超时: 耗时 %.1fs, loadavg %s" % (time.monotonic() - started, loadavg_text())
            ready, _, _ = select.select([process.stdout], [], [], remaining)
            if not ready:
                continue
            line = process.stdout.readline()
            if not line:
                return None, "app-server 无响应"
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if message.get("id") != 2:
                continue
            if "error" in message:
                return None, "account/rateLimits/read 错误: %s" % message["error"]
            return message.get("result"), None
    finally:
        try:
            process.stdin.close()
        except OSError:
            pass
        process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()


def api_window(raw):
    if not isinstance(raw, dict):
        return None
    used = raw.get("usedPercent")
    reset = raw.get("resetsAt")
    if isinstance(used, bool) or not isinstance(used, (int, float)) or not 0 <= used <= 100:
        return None
    if isinstance(reset, bool) or not isinstance(reset, (int, float)) or not 0 < reset < 1e12:
        return None
    return {"usedPct": used, "resetsAt": int(reset)}


def read_api():
    codex = find_codex()
    if not codex:
        return None, "codex CLI 不存在"
    result, error = rpc_rate_limits(codex)
    if not isinstance(result, dict):
        return None, error or "app-server 无响应"

    limits = result.get("rateLimits")
    by_id = result.get("rateLimitsByLimitId") or {}
    if not isinstance(limits, dict) or limits.get("limitId") not in (None, "codex"):
        limits = by_id.get("codex") if isinstance(by_id, dict) else None
    if not isinstance(limits, dict):
        return None, "响应缺少 rateLimits"

    primary = api_window(limits.get("primary"))
    secondary = api_window(limits.get("secondary"))
    if primary is None or secondary is None:
        return None, "响应缺少 5h/7d 窗口"

    credits = limits.get("credits") if isinstance(limits.get("credits"), dict) else {}
    reset_credits = result.get("rateLimitResetCredits")
    available = reset_credits.get("availableCount") if isinstance(reset_credits, dict) else None
    balance = credits.get("balance")
    if isinstance(balance, bool) or not isinstance(balance, (str, int, float)):
        balance = None
    plan = limits.get("planType")
    return {
        "source": "api",
        "sampledAt": iso_utc(datetime.datetime.now(datetime.timezone.utc)),
        "fiveHour": primary,
        "weekly": secondary,
        "credits": {"balance": balance, "availableCount": available},
        "plan": plan if isinstance(plan, str) and plan else None,
    }, None


# MARK: - local snapshot fallback


def snapshot_window(raw):
    if not isinstance(raw, dict):
        return None
    used = raw.get("used_percent")
    if isinstance(used, bool) or not isinstance(used, (int, float)) or not 0 <= used <= 100:
        return None
    reset = raw.get("resets_at")
    if isinstance(reset, bool) or not isinstance(reset, (int, float)) or not 0 < reset < 1e12:
        return None
    return {"usedPct": used, "resetsAt": int(reset)}


def session_files(codex_home):
    now = datetime.datetime.now().astimezone()
    found = []
    for offset in range(-1, 14):
        day = now + datetime.timedelta(days=offset)
        directory = os.path.join(codex_home, "sessions", day.strftime("%Y"), day.strftime("%m"), day.strftime("%d"))
        try:
            entries = list(os.scandir(directory))
        except OSError:
            continue
        for entry in entries:
            if not entry.name.endswith(".jsonl") or entry.is_symlink():
                continue
            try:
                if not entry.is_file():
                    continue
                found.append((entry.stat().st_mtime, entry.path))
            except OSError:
                continue
    found.sort(reverse=True)
    return [path for _, path in found[:MAX_FILES]]


def newest_event(path, now):
    try:
        with open(path, "rb") as handle:
            handle.seek(0, os.SEEK_END)
            size = handle.tell()
            start = max(0, size - TAIL_BYTES)
            handle.seek(start)
            blob = handle.read(TAIL_BYTES)
    except OSError:
        return None
    lines = blob.split(b"\n")
    if start > 0 and lines:
        lines = lines[1:]
    if blob and not blob.endswith(b"\n") and lines:
        lines = lines[:-1]

    newest = None
    for raw in lines:
        if b'"rate_limits"' not in raw:
            continue
        try:
            event = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            continue
        if not isinstance(event, dict) or event.get("type") != "event_msg":
            continue
        payload = event.get("payload")
        if not isinstance(payload, dict) or payload.get("type") != "token_count":
            continue
        limits = payload.get("rate_limits")
        if not isinstance(limits, dict) or limits.get("limit_id") not in (None, "codex"):
            continue
        moment = parse_iso(event.get("timestamp"))
        if moment is None or moment > now + datetime.timedelta(seconds=60):
            continue
        primary = snapshot_window(limits.get("primary"))
        secondary = snapshot_window(limits.get("secondary"))
        if primary is None and secondary is None:
            continue
        if newest is None or moment > newest[0]:
            newest = (moment, primary, secondary)
    return newest


def read_snapshot():
    codex_home = os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")
    now = datetime.datetime.now(datetime.timezone.utc)
    newest = None
    for path in session_files(codex_home):
        event = newest_event(path, now)
        if event and (newest is None or event[0] > newest[0]):
            newest = event
    if newest is None:
        return None, "没有可用的本机会话快照"
    moment, primary, secondary = newest
    return {
        "source": "snapshot",
        "sampledAt": iso_utc(moment),
        "fiveHour": primary,
        "weekly": secondary,
        "credits": {"balance": None, "availableCount": None},
        "plan": None,
    }, None


# MARK: - entry point


def write_output(payload, path):
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    temporary = path + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.replace(temporary, path)


def main():
    path = os.environ.get("TOKENTRACKER_CODEX_USAGE_PATH") or DEFAULT_OUTPUT
    payload, api_error = read_api()
    if payload is None:
        payload, snapshot_error = read_snapshot()
        if payload is not None:
            print("在线取数失败（%s），已回退本机快照（source=%s sampledAt=%s）"
                  % (api_error, payload["source"], payload["sampledAt"]), file=sys.stderr)
        else:
            print("取数失败：%s；%s" % (api_error, snapshot_error), file=sys.stderr)
            return 1
    write_output(payload, path)
    print(json.dumps(payload, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
