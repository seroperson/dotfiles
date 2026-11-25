#!/usr/bin/env python3
import base64
import json
import os
from pathlib import Path
import secrets
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import tomllib


def claims(token):
    payload = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))


def account_request(method, params=None, timeout=5):
    command = [str(Path.home() / ".nix-profile/bin/codex"), "app-server", "--stdio"]
    with subprocess.Popen(
        command,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=0,
    ) as server:

        def request(request_id, method, params):
            server.stdin.write(
                (
                    json.dumps({"id": request_id, "method": method, "params": params})
                    + "\n"
                ).encode()
            )
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if not select.select(
                    [server.stdout], [], [], max(0, deadline - time.monotonic())
                )[0]:
                    break
                line = server.stdout.readline()
                if not line:
                    break
                response = json.loads(line)
                if response.get("id") == request_id:
                    if "error" in response:
                        raise RuntimeError("Codex account request failed")
                    return response.get("result")
            raise RuntimeError("Codex account request timed out")

        try:
            request(
                1,
                "initialize",
                {"clientInfo": {"name": "claude_codex", "version": "1"}},
            )
            server.stdin.write(b'{"method":"initialized"}\n')
            return request(2, method, params or {})
        finally:
            server.terminate()


def launch_settings(arguments):
    settings = {}
    forwarded = []
    arguments = iter(arguments)
    for argument in arguments:
        if argument == "--":
            forwarded.extend([argument, *arguments])
            break
        if argument == "--settings" or argument.startswith("--settings="):
            value = (
                next(arguments)
                if argument == "--settings"
                else argument.split("=", 1)[1]
            )
            incoming = json.loads(
                value if value.lstrip().startswith("{") else Path(value).read_text()
            )
            environment = settings.get("env", {}) | incoming.get("env", {})
            settings.update(incoming)
            settings["env"] = environment
        else:
            forwarded.append(argument)
    return settings, forwarded


def write_json(path, value):
    path.write_text(json.dumps(value))
    path.chmod(0o600)


def main(arguments):
    proxy_binary = shutil.which("cliproxyapi")
    if not proxy_binary:
        raise RuntimeError(
            "cliproxyapi is missing; apply the Home Manager configuration"
        )
    codex_directory = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
    auth_path = codex_directory / "auth.json"
    if not auth_path.exists():
        raise RuntimeError("No Codex login found; run codex login")
    tokens = json.loads(auth_path.read_text()).get("tokens", {})
    if not tokens.get("access_token"):
        raise RuntimeError("A ChatGPT Codex login is required; run codex login")
    if claims(tokens["access_token"])["exp"] < time.time() + 86400:
        account_request("account/read", {"refreshToken": True}, timeout=30)
        tokens = json.loads(auth_path.read_text())["tokens"]
    codex_config = codex_directory / "config.toml"
    config = tomllib.loads(codex_config.read_text()) if codex_config.exists() else {}
    model = config.get("model", "gpt-6.2-sol")
    settings, arguments = launch_settings(arguments)
    settings.setdefault("effortLevel", config.get("model_reasoning_effort", "high"))
    selected_model = model
    options = iter(arguments)
    for option in options:
        if option == "--":
            break
        if option == "--model":
            selected_model = next(options)
        elif option.startswith("--model="):
            selected_model = option.split("=", 1)[1]
    allowed_models = ("gpt-6.2-sol", "gpt-6.2-astra")
    if model not in allowed_models or selected_model not in allowed_models:
        raise ValueError("Choose gpt-6.2-sol or gpt-6.2-astra")
    context_window = config.get("model_context_window", 500000)
    model_cache = codex_directory / "models_cache.json"
    models = (
        json.loads(model_cache.read_text()).get("models", [])
        if model_cache.exists()
        else []
    )
    if selected_model != model:
        for entry in models:
            if entry.get("slug") == selected_model:
                context_window = entry["context_window"]
                break
    options = {
        entry["slug"]: {
            "model": entry["slug"],
            "label": entry.get("display_name") or entry["slug"],
            "description": entry.get("description") or "",
        }
        for entry in models
        if entry.get("visibility") == "list" and entry["slug"] in allowed_models
    }
    for model_id in allowed_models:
        options.setdefault(model_id, {"model": model_id, "label": model_id})
    local_key = secrets.token_urlsafe(32)
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    base_url = f"http://127.0.0.1:{port}"
    with tempfile.TemporaryDirectory(prefix="claude-codex-") as temporary:
        directory = Path(temporary)
        auth_directory = directory / "auth"
        auth_directory.mkdir(mode=0o700)
        metadata = claims(tokens["access_token"]).get("https://api.openai.com/auth", {})
        # Codex owns refresh tokens so simultaneous clients cannot rotate the same login
        write_json(
            auth_directory / "codex.json",
            {
                "type": "codex",
                "access_token": tokens["access_token"],
                "account_id": tokens.get("account_id", ""),
                "plan_type": metadata.get("chatgpt_plan_type", ""),
            },
        )
        catalog_path = directory / "models.json"
        catalog_models = []
        for model_id in allowed_models:
            entry = next((item for item in models if item["slug"] == model_id), {})
            definition = {"id": model_id, "object": "model", "owned_by": "openai"}
            if levels := entry.get("supported_reasoning_levels"):
                definition["thinking"] = {"levels": [level["effort"] for level in levels]}
            catalog_models.append(definition)
        write_json(
            catalog_path,
            {f"codex-{tier}": catalog_models for tier in ("free", "team", "plus", "pro")},
        )
        write_json(
            directory / "config.json",
            {
                "config-version": 8,
                "models": {"catalog": str(catalog_path)},
                "server": {"host": "127.0.0.1", "port": port},
                "access": {"api-keys": [local_key]},
                "management": {"allow-remote": False, "disable-control-panel": True},
                "oauth": {
                    "auth-dir": str(auth_directory),
                    "model-alias": {
                        "codex": [
                            {"name": model, "alias": "claude-sonnet-5", "fork": True},
                        ]
                    },
                },
                "client": {"claude": {"show-codex-commentary": True}},
                "upstream": {"claude": {"disable-cloaking-model-list": True}},
                "multimedia": {"disable-image-generation": "passthrough"},
            },
        )
        environment = os.environ.copy()
        no_proxy = ",".join(
            filter(None, [environment.get("NO_PROXY", ""), "127.0.0.1", "localhost"])
        )
        overrides = {
            "ANTHROPIC_BASE_URL": base_url,
            "ANTHROPIC_AUTH_TOKEN": local_key,
            "ANTHROPIC_API_KEY": "",
            "ANTHROPIC_MODEL": model,
            "ANTHROPIC_DEFAULT_OPUS_MODEL": model,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": model,
            "ANTHROPIC_DEFAULT_FABLE_MODEL": model,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": "gpt-6.2-sol",
            "ANTHROPIC_SMALL_FAST_MODEL": "gpt-6.2-sol",
            "CLAUDE_CODE_SUBAGENT_MODEL": model,
            "ANTHROPIC_CUSTOM_MODEL_OPTION": selected_model,
            "ANTHROPIC_CUSTOM_MODEL_OPTION_SUPPORTED_CAPABILITIES": "effort,thinking,adaptive_thinking",
            "CLAUDE_CODE_MAX_CONTEXT_TOKENS": str(context_window),
            "CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY": "0",
            "CLAUDE_CODE_USAGE_PROVIDER": "codex",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "NO_PROXY": no_proxy,
            "no_proxy": no_proxy,
        }
        environment.update(overrides)
        settings["availableModels"] = list(allowed_models)
        settings["env"] = settings.get("env", {}) | overrides
        with (directory / "proxy.log").open("w") as log:
            proxy = subprocess.Popen(
                [
                    proxy_binary,
                    "-local-model",
                    "-config",
                    str(directory / "config.json"),
                ],
                cwd=directory,
                env=environment,
                stdout=log,
                stderr=log,
                start_new_session=True,
            )
            client = None
            try:
                ready = subprocess.run(
                    [
                        "curl",
                        "--noproxy",
                        "*",
                        "--retry-connrefused",
                        "--retry",
                        "10",
                        "--retry-delay",
                        "1",
                        "--retry-max-time",
                        "15",
                        "--max-time",
                        "2",
                        "-fs",
                        "-H",
                        f"Authorization: Bearer {local_key}",
                        base_url + "/v1/models",
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                )
                if ready.returncode or proxy.poll() is not None:
                    raise RuntimeError("The local Codex proxy failed to start")
                available = {
                    entry["id"] for entry in json.loads(ready.stdout).get("data", [])
                }
                if selected_model not in available:
                    raise RuntimeError(f"The local Codex proxy did not register {selected_model}")
                picker_options = [
                    option
                    for option in options.values()
                    if option["model"] in available
                ]
                settings.setdefault(
                    "modelPicker",
                    {
                        "replaceBuiltInOptions": True,
                        "options": picker_options,
                    },
                )
                write_json(directory / "settings.json", settings)
                command = [
                    str(Path.home() / ".nix-profile/bin/claude"),
                    "--settings",
                    str(directory / "settings.json"),
                    *arguments,
                ]
                client = subprocess.Popen(command, env=environment)
                previous = signal.signal(signal.SIGINT, signal.SIG_IGN)
                try:
                    return client.wait()
                finally:
                    signal.signal(signal.SIGINT, previous)
            finally:
                for process in (client, proxy):
                    if process is not None and process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, RuntimeError, StopIteration) as error:
        sys.exit(f"claude --codex: {error}")
