import contextlib
import io
import json
import os
from pathlib import Path
import re
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch

import statusline


def plain(text):
    return re.sub(r"\x1b\[[0-9;]*m", "", text)


class StatuslineTests(unittest.TestCase):
    def test_launcher_marker_overrides_other_provider_aliases(self):
        with patch.dict(os.environ, {"CLAUDE_CODE_USAGE_PROVIDER": "codex",
                                     "ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic"}):
            self.assertEqual(statusline.detect_provider(), "codex")

    def test_existing_providers(self):
        for base, provider in [("", "anthropic"), ("https://api.deepseek.com/anthropic", "deepseek"),
                               ("https://api.z.ai/api/anthropic", "zai")]:
            with self.subTest(provider=provider), patch.dict(os.environ, {
                "CLAUDE_CODE_USAGE_PROVIDER": "", "ANTHROPIC_BASE_URL": base
            }):
                self.assertEqual(statusline.detect_provider(), provider)

    def test_codex_weekly_only_quota_is_not_labelled_five_hour(self):
        usage = {"rateLimits": {"primary": {"usedPercent": 90, "windowDurationMins": 10080}}}
        self.assertEqual(plain(statusline.format_usage("codex", usage)), "7d: 90%")

    def test_codex_bucket_and_window_lengths(self):
        usage = {"rateLimits": {"primary": {"usedPercent": 99, "windowDurationMins": 15}},
                 "rateLimitsByLimitId": {"codex": {
                     "primary": {"usedPercent": 0, "windowDurationMins": 300},
                     "secondary": {"usedPercent": 40, "windowDurationMins": 10080}}}}
        self.assertEqual(plain(statusline.format_usage("codex", usage)), "5h: 0% | 7d: 40%")

    def test_missing_quota_is_not_zero(self):
        for provider in ["anthropic", "codex", "zai"]:
            with self.subTest(provider=provider):
                self.assertEqual(plain(statusline.format_usage(provider, {})), "Usage: N/A")
                self.assertNotIn("0%", plain(statusline.format_usage(provider, {"unrelated": True})))
        usage = statusline.rate_limits_to_usage({"five_hour": {"used_percentage": 0}})
        self.assertEqual(plain(statusline.format_usage("anthropic", usage)), "5h: 0%")

    def test_context_counts_cached_input_and_ignores_cumulative_totals_and_output(self):
        context = {"total_input_tokens": 9000000, "context_window_size": 1050000,
                   "current_usage": {"input_tokens": 555, "output_tokens": 200000,
                                     "cache_creation_input_tokens": 0, "cache_read_input_tokens": 13440}}
        result = statusline.get_context_str(context)
        self.assertEqual(plain(result), "ctx: 1% (14k/1050k)")
        self.assertIn(statusline.GREEN, result)

    def test_context_zero_and_missing_snapshots(self):
        self.assertIsNone(statusline.get_context_str({"current_usage": None}))
        self.assertEqual(plain(statusline.get_context_str({"used_percentage": 0})), "ctx: 0% (0k)")
        self.assertIn(statusline.RED, statusline.get_context_str({"total_input_tokens": 450000,
                                                                "used_percentage": 45}))

    def test_codex_cache_uses_reported_hits_without_invented_expiry_or_cost(self):
        data = {"cost": {"total_cost_usd": 99}, "prompt_cache": {"warm": False, "hit_ratio": 0.8}}
        self.assertEqual(plain(statusline.get_session_str(data, "codex")), "cache: 80%")
        self.assertEqual(plain(statusline.get_session_str(data, "anthropic")), "$99.00 cache: cold")

    def test_cache_fallback_uses_input_only_and_preserves_zero(self):
        data = {"context_window": {"current_usage": {"input_tokens": 100,
                "cache_creation_input_tokens": 100, "cache_read_input_tokens": 800, "output_tokens": 4000}}}
        self.assertEqual(plain(statusline.get_session_str(data, "codex")), "cache: 80%")
        data["context_window"]["current_usage"]["cache_read_input_tokens"] = 0
        self.assertEqual(plain(statusline.get_session_str(data, "codex")), "cache: 0%")

    def test_existing_balance_and_zai_percentages(self):
        self.assertEqual(plain(statusline.format_usage("deepseek", {
            "balance_infos": [{"total_balance": "12.34", "currency": "USD"}]})), "ds: 12.34 USD")
        self.assertEqual(plain(statusline.format_usage("zai", {"data": {"limits": [
            {"unit": 3, "number": 5, "percentage": 0, "usage": 100, "remaining": 0},
            {"unit": 6, "number": 1, "usage": 100, "remaining": 25}]}})), "5h: 0% | 1w: 75%")

    def test_codex_main_uses_current_model_and_own_quota(self):
        data = {"model": {"id": "gpt-6-luna", "display_name": "Custom Sonnet"},
                "rate_limits": {"five_hour": {"used_percentage": 99}},
                "context_window": {"used_percentage": 0}, "cost": {"total_cost_usd": 55}}
        output = io.StringIO()
        with patch.dict(os.environ, {"CLAUDE_CODE_USAGE_PROVIDER": "codex", "CLAUDISH_ENABLED": "0"}), \
                patch.object(statusline.sys, "stdin", io.StringIO(json.dumps(data))), \
                patch.object(statusline, "get_usage_str", return_value="7d: 90%") as quota, \
                patch.object(statusline, "get_worktree", return_value=None), contextlib.redirect_stdout(output):
            statusline.main()
        quota.assert_called_once_with("codex")
        self.assertEqual(plain(output.getvalue()).strip(), "gpt-6-luna | 7d: 90% | ctx: 0% (0k)")

    def test_gateway_picker_uses_display_name_instead_of_encoded_model_id(self):
        data = {"model": {"id": "claude-fable-5-dd-los-1.6-tpg", "display_name": "GPT 6.1 Sol"}}
        output = io.StringIO()
        with patch.dict(os.environ, {"CLAUDE_CODE_USAGE_PROVIDER": "codex", "CLAUDISH_ENABLED": "0"}), \
                patch.object(statusline.sys, "stdin", io.StringIO(json.dumps(data))), \
                patch.object(statusline, "get_usage_str", return_value="7d: 90%"), \
                patch.object(statusline, "get_worktree", return_value=None), contextlib.redirect_stdout(output):
            statusline.main()
        self.assertEqual(plain(output.getvalue()).strip(), "GPT 6.1 Sol | 7d: 90%")


class CacheTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "usage.json"
        patcher = patch.object(statusline, "USAGE_CACHE_PATH", self.path)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.usage = {"five_hour": {"utilization": 35}}

    def test_success_is_reused_without_another_request(self):
        with patch.object(statusline, "fetch_usage", return_value=self.usage) as fetch:
            self.assertEqual(plain(statusline.get_usage_str("anthropic", "token")), "5h: 35%")
            self.assertEqual(plain(statusline.get_usage_str("anthropic", "token")), "5h: 35%")
            fetch.assert_called_once()

    def test_failure_marks_old_data_and_backs_off(self):
        with patch.object(statusline.time, "time", return_value=1000):
            statusline.write_usage_cache("anthropic", self.usage)
        with patch.object(statusline.time, "time", return_value=1100), \
                patch.object(statusline, "fetch_usage", return_value=None) as fetch:
            for _ in range(2):
                self.assertEqual(plain(statusline.get_usage_str("anthropic", "token")), "5h: 35% (stale)")
            fetch.assert_called_once()
        self.assertEqual(statusline.read_usage_cache("anthropic")["ts"], 1000)

    def test_empty_failure_is_not_retried_on_every_redraw(self):
        with patch.object(statusline, "fetch_usage", return_value=None) as fetch:
            for _ in range(2):
                self.assertEqual(plain(statusline.get_usage_str("anthropic", "token")), "Usage: N/A")
            fetch.assert_called_once()

    def test_concurrent_writers_leave_complete_cache_and_no_temporary_files(self):
        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(lambda _: statusline.write_usage_cache("anthropic", self.usage), range(40)))
        self.assertEqual(statusline.read_usage_cache("anthropic")["data"], self.usage)
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])


if __name__ == "__main__":
    unittest.main()
