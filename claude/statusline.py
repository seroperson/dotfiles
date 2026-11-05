#!/usr/bin/env python3
# Vendored from github.com/lbenothman/claude-code-statusline (MIT, (c) 2025 Ben
# Othman Lotfi) and heavily extended: per-provider usage (DeepSeek balance, z.ai
# quota windows), response caching and linked-worktree display
import hashlib
import json
import os
import platform
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

# ANSI colors
BLUE = "\033[34m"
GREEN = "\033[32m"
YELLOW = "\033[33m"
RED = "\033[31m"
CYAN = "\033[36m"
RESET = "\033[0m"

# The claudexds / claudexz aliases repoint Claude Code at another vendor, which
# makes Anthropic's subscription numbers meaningless - so ask whoever is actually
# serving the session (see zsh/alias.zsh in the dotfiles repo)
USAGE_APIS = {
    "anthropic": "https://api.anthropic.com/api/oauth/usage",
    "deepseek": "https://api.deepseek.com/user/balance",
    "zai": "https://api.z.ai/api/monitor/usage/quota/limit",
}
USAGE_THRESHOLD_HIGH = 80
USAGE_THRESHOLD_MEDIUM = 50
# absolute, not percent: on a 1M window 50% is already 500k re-read every turn
CONTEXT_TOKENS_HIGH = 400_000
CONTEXT_TOKENS_MEDIUM = 200_000
# DeepSeek is pay-as-you-go, so what matters is money left rather than a percentage
DEEPSEEK_BALANCE_LOW = 5.0
DEEPSEEK_BALANCE_MEDIUM = 20.0
# z.ai describes each quota window as a {unit, number} pair; 3 = hours, 6 = weeks
ZAI_UNITS = {3: "h", 6: "w"}
CREDENTIALS_PATH = Path.home() / ".claude" / ".credentials.json"
# The statusline refreshes far more often than the 5h/7d usage windows change,
# and hammering /oauth/usage returns HTTP 429. Cache the last good result (shared
# across sessions) and only refetch when it's older than the TTL.
USAGE_CACHE_PATH = Path.home() / ".claude" / ".statusline_usage_cache.json"
USAGE_CACHE_TTL = 60  # seconds


def main():
    try:
        raw = sys.stdin.read()
        data = json.loads(raw)
    except Exception:
        print("statusline: no data")
        return

    # Extract fields
    cwd = data.get("workspace", {}).get("current_dir") or data.get("cwd", "")
    model_data = data.get("model") or {}

    # Fetch usage from whichever provider is serving this session
    provider = detect_provider()
    model_id = model_data.get("id") or ""
    model = model_id if provider == "codex" and model_id.startswith("gpt-") else model_data.get("display_name")
    model = model or model_data.get("display_name") or model_data.get("id") or os.environ.get("ANTHROPIC_MODEL", "")
    rate_limits = data.get("rate_limits")
    # stdin only carries rate_limits after the first API response, so the
    # OAuth fetch stays as the fallback
    if provider == "anthropic" and rate_limits:
        usage_str = format_usage(provider, rate_limits_to_usage(rate_limits))
    elif provider == "codex":
        usage_str = get_usage_str(provider)
    else:
        token = get_token(provider)
        if token:
            usage_str = get_usage_str(provider, token)
        else:
            usage_str = f"{RED}No credentials{RESET}"

    parts = [f"{BLUE}{model}{RESET}", usage_str]

    ctx = get_context_str(data.get("context_window") or {})
    if ctx:
        parts.append(ctx)

    session = get_session_str(data, provider)
    if session:
        parts.append(session)

    # The claudish-to-english plugin bills DeepSeek on every session, whoever
    # serves it, so show that balance too unless it is already the line above
    ds_key = os.environ.get("DEEPSEEK_API_KEY")
    claudish_on = os.environ.get("CLAUDISH_ENABLED", "1") != "0"
    if claudish_on and provider != "deepseek" and ds_key:
        parts.append(get_usage_str("deepseek", ds_key))

    # Append the worktree name, but only when inside a linked git worktree
    worktree = get_worktree(cwd)
    if worktree:
        parts.append(f"{CYAN}⎇ {worktree}{RESET}")

    print(" | ".join(parts))


def get_context_str(context_window: dict) -> str | None:
    usage = context_window.get("current_usage")
    tokens = (sum(usage.get(key) or 0 for key in (
        "input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"
    )) if usage is not None else context_window.get("total_input_tokens") or 0)
    size = context_window.get("context_window_size") or 0
    percentage = context_window.get("used_percentage")
    if percentage is None and usage is not None and size:
        percentage = 100 * tokens / size
    if percentage is None:
        return None
    if tokens >= CONTEXT_TOKENS_HIGH:
        color = RED
    elif tokens >= CONTEXT_TOKENS_MEDIUM:
        color = YELLOW
    else:
        color = GREEN
    capacity = f"/{size / 1000:g}k" if size else ""
    return f"ctx: {color}{percentage:.0f}% ({tokens / 1000:.0f}k{capacity}){RESET}"


def rate_limits_to_usage(rate_limits: dict) -> dict:
    return {
        window: {"utilization": (rate_limits.get(window) or {}).get("used_percentage")}
        for window in ("five_hour", "seven_day")
        if (rate_limits.get(window) or {}).get("used_percentage") is not None
    }


def get_session_str(data: dict, provider: str = "anthropic") -> str | None:
    parts = []
    cost = (data.get("cost") or {}).get("total_cost_usd")
    if cost is not None and provider != "codex":
        parts.append(f"${cost:.2f}")

    cache = data.get("prompt_cache") or {}
    hit_ratio = cache.get("hit_ratio")
    if hit_ratio is None:
        usage = (data.get("context_window") or {}).get("current_usage") or {}
        tokens = sum(usage.get(key) or 0 for key in (
            "input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"
        ))
        if tokens:
            hit_ratio = (usage.get("cache_read_input_tokens") or 0) / tokens
    if cache.get("warm") is False and provider != "codex":
        parts.append(f"cache: {YELLOW}cold{RESET}")
    elif hit_ratio is not None:
        percentage = hit_ratio * 100
        parts.append(f"cache: {get_usage_color(100 - percentage)}{percentage:.0f}%{RESET}")

    return " ".join(parts) or None


def get_worktree(cwd: str) -> str | None:
    """Return the worktree name when cwd is inside a LINKED git worktree, else None.

    A linked worktree's git-dir (`.git/worktrees/<name>`) differs from the shared
    git-common-dir (`.git`); the main checkout has them equal, so it returns None.
    """
    if not cwd:
        return None

    def git(*args: str) -> str:
        return subprocess.run(
            ["git", "-C", cwd, *args],
            capture_output=True,
            text=True,
            timeout=1,
            check=True,
        ).stdout.strip()

    try:
        git_dir = (Path(cwd) / git("rev-parse", "--git-dir")).resolve()
        common_dir = (Path(cwd) / git("rev-parse", "--git-common-dir")).resolve()
        if git_dir == common_dir:
            return None  # main checkout, not a linked worktree
        top = git("rev-parse", "--show-toplevel")
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError):
        return None

    return Path(top).name or None


def detect_provider() -> str:
    provider = os.environ.get("CLAUDE_CODE_USAGE_PROVIDER")
    if provider in {"codex", *USAGE_APIS}:
        return provider
    base = os.environ.get("ANTHROPIC_BASE_URL", "")
    if "deepseek" in base:
        return "deepseek"
    if "z.ai" in base:
        return "zai"
    return "anthropic"


def get_token(provider: str) -> str | None:
    """Anthropic authenticates by OAuth; the others reuse the alias's API key."""
    if provider == "anthropic":
        return get_access_token()
    return os.environ.get("ANTHROPIC_AUTH_TOKEN") or None


def get_access_token() -> str | None:
    """Retrieve the access token based on the platform."""
    system = platform.system()

    if system == "Darwin":  # macOS
        return get_access_token_macos()
    elif system == "Linux":
        return get_access_token_linux()
    else:
        return None  # Windows not supported


def get_access_token_macos() -> str | None:
    """Retrieve access token from macOS Keychain."""
    try:
        result = subprocess.run(
            [
                "security",
                "find-generic-password",
                "-s",
                "Claude Code-credentials",
                "-w",
            ],
            capture_output=True,
            text=True,
            timeout=2,
            check=True,
        )
        credentials = result.stdout.strip()
        if credentials:
            creds = json.loads(credentials)
            return creds.get("claudeAiOauth", {}).get("accessToken")
        return None
    except (
        subprocess.CalledProcessError,
        subprocess.TimeoutExpired,
        json.JSONDecodeError,
        KeyError,
    ):
        return None


def get_access_token_linux() -> str | None:
    """Read access token from credentials file on Linux."""
    try:
        with open(CREDENTIALS_PATH) as f:
            creds = json.load(f)
        return creds.get("claudeAiOauth", {}).get("accessToken")
    except (FileNotFoundError, json.JSONDecodeError, KeyError):
        return None


def get_usage_str(provider: str, token: str | None = None) -> str:
    """Usage string, cached to stay under the /oauth/usage rate limit.

    Serve a cached value within the TTL, only hit the API when it's stale, and on
    a failed refresh (HTTP 429 / timeout / offline) fall back to the last good
    value instead of flashing "N/A".
    """
    cached = read_usage_cache(provider)
    if cached and (time.time() - cached.get("checked_at", cached["ts"])) < USAGE_CACHE_TTL:
        stale = " (stale)" if cached["data"] and time.time() - cached["ts"] >= USAGE_CACHE_TTL else ""
        return format_usage(provider, cached["data"]) + stale

    usage_data = fetch_usage(provider, token)
    if usage_data:
        write_usage_cache(provider, usage_data)
        return format_usage(provider, usage_data)

    if cached:  # refresh failed - reuse the last known good value
        write_usage_cache(provider, cached["data"], ts=cached["ts"])
        return format_usage(provider, cached["data"]) + (" (stale)" if cached["data"] else "")
    write_usage_cache(provider, None)
    return format_usage(provider, None)


def cache_path(provider: str) -> Path:
    # Per-provider files, or switching alias would show the previous vendor's
    # numbers until the TTL expired. Anthropic keeps the original name.
    if provider == "anthropic":
        return USAGE_CACHE_PATH
    if provider == "codex":
        try:
            auth = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex")) / "auth.json"
            account = (json.loads(auth.read_text()).get("tokens") or {}).get("account_id", "")
            if account:
                provider += "_" + hashlib.sha256(account.encode()).hexdigest()[:12]
        except (OSError, ValueError):
            pass
    return USAGE_CACHE_PATH.with_name(f".statusline_usage_cache_{provider}.json")


def read_usage_cache(provider: str) -> dict | None:
    try:
        with open(cache_path(provider)) as f:
            cache = json.load(f)
        if isinstance(cache, dict) and "ts" in cache and "data" in cache:
            return cache
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        pass
    return None


def write_usage_cache(provider: str, data: dict | None, ts: float | None = None) -> None:
    temporary = None
    try:
        path = cache_path(provider)
        now = time.time()
        with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
            temporary = Path(f.name)
            json.dump({"ts": now if ts is None else ts, "checked_at": now, "data": data}, f)
        temporary.replace(path)
    except OSError:
        pass
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def fetch_usage(provider: str, token: str | None) -> dict | None:
    if provider == "codex":
        from codex import account_request
        try:
            return account_request("account/rateLimits/read")
        except (OSError, ValueError, RuntimeError):
            return None
    headers = {
        "Authorization": f"Bearer {token}",
        "Content-Type": "application/json",
    }
    if provider == "anthropic":
        headers["anthropic-beta"] = "oauth-2025-04-20"
    try:
        req = urllib.request.Request(USAGE_APIS[provider], headers=headers)
        with urllib.request.urlopen(req, timeout=5) as resp:
            return json.loads(resp.read().decode())
    except (urllib.error.URLError, json.JSONDecodeError, TimeoutError, KeyError):
        return None


def format_deepseek_usage(usage_data: dict) -> str:
    """Remaining credit - DeepSeek meters money, not rate-limit windows."""
    infos = usage_data.get("balance_infos") or []
    if not infos:
        return f"{RED}ds: N/A{RESET}"
    info = infos[0]
    try:
        total = float(info.get("total_balance"))
    except (TypeError, ValueError):
        return f"{RED}ds: N/A{RESET}"

    if total < DEEPSEEK_BALANCE_LOW:
        color = RED
    elif total < DEEPSEEK_BALANCE_MEDIUM:
        color = YELLOW
    else:
        color = GREEN
    return f"ds: {color}{total:.2f} {info.get('currency', '')}{RESET}"


def format_zai_usage(usage_data: dict) -> str:
    limits = (usage_data.get("data") or {}).get("limits") or []
    limits = sorted(limits, key=lambda limit: limit.get("nextResetTime") or 0)
    windows = []
    for limit in limits:
        percentage = limit.get("percentage")
        if percentage is None:
            allowance = limit.get("usage")
            remaining = limit.get("remaining")
            if allowance and remaining is not None:
                percentage = 100 * (allowance - remaining) / allowance
        label = f"{limit.get('number', '?')}{ZAI_UNITS.get(limit.get('unit'), '?')}"
        windows.append((label, percentage))
    return format_windows(windows)


def format_codex_usage(usage_data: dict) -> str:
    limits = (usage_data.get("rateLimitsByLimitId") or {}).get("codex") or usage_data.get("rateLimits") or {}
    windows = []
    for key in ("primary", "secondary"):
        window = limits.get(key) or {}
        minutes = window.get("windowDurationMins")
        if minutes and minutes % 1440 == 0:
            label = f"{minutes // 1440}d"
        elif minutes and minutes % 60 == 0:
            label = f"{minutes // 60}h"
        elif minutes:
            label = f"{minutes}m"
        else:
            label = key
        windows.append((label, window.get("usedPercent")))
    return format_windows(windows)


def format_windows(windows: list[tuple[str, float | None]]) -> str:
    parts = [f"{label}: {get_usage_color(percentage)}{percentage:.0f}%{RESET}"
             for label, percentage in windows if percentage is not None]
    return " | ".join(parts) if parts else f"{RED}Usage: N/A{RESET}"


def format_usage(provider: str, usage_data: dict | None) -> str:
    if not usage_data:
        return f"{RED}{'ds' if provider == 'deepseek' else 'Usage'}: N/A{RESET}"

    if provider == "deepseek":
        return format_deepseek_usage(usage_data)
    if provider == "zai":
        return format_zai_usage(usage_data)
    if provider == "codex":
        return format_codex_usage(usage_data)
    return format_windows([
        (label, (usage_data.get(key) or {}).get("utilization"))
        for key, label in (("five_hour", "5h"), ("seven_day", "7d"))
    ])


def get_usage_color(percentage: float) -> str:
    if percentage >= USAGE_THRESHOLD_HIGH:
        return RED
    elif percentage >= USAGE_THRESHOLD_MEDIUM:
        return YELLOW
    return GREEN


if __name__ == "__main__":
    main()
