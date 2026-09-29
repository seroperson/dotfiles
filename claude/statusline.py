#!/usr/bin/env python3
# Vendored from github.com/lbenothman/claude-code-statusline (MIT, (c) 2025 Ben
# Othman Lotfi) and heavily extended: per-provider usage (DeepSeek balance, z.ai
# quota windows), response caching and linked-worktree display
import json
import os
import platform
import subprocess
import sys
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
    model = data.get("model", {}).get("display_name", "")

    # Fetch usage from whichever provider is serving this session
    provider = detect_provider()
    rate_limits = data.get("rate_limits")
    # stdin only carries rate_limits after the first API response, so the
    # OAuth fetch stays as the fallback
    if provider == "anthropic" and rate_limits:
        usage_str = format_usage(provider, rate_limits_to_usage(rate_limits))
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

    session = get_session_str(data)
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
    percentage = context_window.get("used_percentage")
    if percentage is None:
        return None
    tokens = context_window.get("total_input_tokens") or 0
    if tokens >= CONTEXT_TOKENS_HIGH:
        color = RED
    elif tokens >= CONTEXT_TOKENS_MEDIUM:
        color = YELLOW
    else:
        color = GREEN
    return f"ctx: {color}{percentage:.0f}% ({tokens / 1000:.0f}k){RESET}"


def rate_limits_to_usage(rate_limits: dict) -> dict:
    return {
        window: {"utilization": (rate_limits.get(window) or {}).get("used_percentage")}
        for window in ("five_hour", "seven_day")
    }


def get_session_str(data: dict) -> str | None:
    parts = []
    cost = (data.get("cost") or {}).get("total_cost_usd")
    if cost is not None:
        parts.append(f"${cost:.2f}")

    cache = data.get("prompt_cache") or {}
    hit_ratio = cache.get("hit_ratio")
    if cache.get("warm") is False:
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
    """Which vendor is serving this session, inferred from the alias's env override.

    An unrecognised base URL falls back to "anthropic" - that keeps behaviour
    unchanged for any override this script hasn't been taught about.
    """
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


def get_usage_str(provider: str, token: str) -> str:
    """Usage string, cached to stay under the /oauth/usage rate limit.

    Serve a cached value within the TTL, only hit the API when it's stale, and on
    a failed refresh (HTTP 429 / timeout / offline) fall back to the last good
    value instead of flashing "N/A".
    """
    cached = read_usage_cache(provider)
    if cached and (time.time() - cached["ts"]) < USAGE_CACHE_TTL:
        return format_usage(provider, cached["data"])

    usage_data = fetch_usage(provider, token)
    if usage_data:
        write_usage_cache(provider, usage_data)
        return format_usage(provider, usage_data)

    if cached:  # refresh failed - reuse the last known good value
        return format_usage(provider, cached["data"])
    return f"{RED}{'ds' if provider == 'deepseek' else 'Usage'}: N/A{RESET}"


def cache_path(provider: str) -> Path:
    # Per-provider files, or switching alias would show the previous vendor's
    # numbers until the TTL expired. Anthropic keeps the original name.
    if provider == "anthropic":
        return USAGE_CACHE_PATH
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


def write_usage_cache(provider: str, data: dict) -> None:
    # Atomic write so a concurrent statusline never reads a half-written file.
    try:
        path = cache_path(provider)
        tmp = path.with_suffix(".tmp")
        with open(tmp, "w") as f:
            json.dump({"ts": time.time(), "data": data}, f)
        tmp.replace(path)
    except OSError:
        pass


def fetch_usage(provider: str, token: str) -> dict | None:
    """Fetch usage data from the provider's own API."""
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
    """Coding Plan quota windows, soonest reset first (5h before the weekly one)."""
    limits = (usage_data.get("data") or {}).get("limits") or []
    limits = sorted(limits, key=lambda limit: limit.get("nextResetTime") or 0)
    if not limits:
        return f"{RED}Quota: N/A{RESET}"

    parts = []
    for limit in limits:
        allowance = limit.get("usage") or 0
        remaining = limit.get("remaining") or 0
        percentage = 100 * (allowance - remaining) / allowance if allowance else 0
        label = f"{limit.get('number', '?')}{ZAI_UNITS.get(limit.get('unit'), '?')}"
        parts.append(
            f"{label}: {get_usage_color(percentage)}{percentage:.0f}%{RESET}"
        )
    return " | ".join(parts)


def format_usage(provider: str, usage_data: dict) -> str:
    """Format usage data for statusline display."""
    if not usage_data:
        return f"{RED}Usage: N/A{RESET}"

    if provider == "deepseek":
        return format_deepseek_usage(usage_data)
    if provider == "zai":
        return format_zai_usage(usage_data)

    # Extract 5-hour and 7-day limits
    five_hour_usage = usage_data.get("five_hour", {})
    weekly_usage = usage_data.get("seven_day", {})

    five_hour_percentage = five_hour_usage.get("utilization", 0) or 0
    weekly_percentage = weekly_usage.get("utilization", 0) or 0

    five_hour_str = (
        f"{get_usage_color(five_hour_percentage)}{five_hour_percentage:.0f}%{RESET}"
    )
    weekly_str = f"{get_usage_color(weekly_percentage)}{weekly_percentage:.0f}%{RESET}"

    return f"5h: {five_hour_str} | 7d: {weekly_str}"


def get_usage_color(percentage: float) -> str:
    if percentage >= USAGE_THRESHOLD_HIGH:
        return RED
    elif percentage >= USAGE_THRESHOLD_MEDIUM:
        return YELLOW
    return GREEN


if __name__ == "__main__":
    main()
