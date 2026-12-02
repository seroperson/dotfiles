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

DIRECTORY = Path(__file__).resolve().parent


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
                {"clientInfo": {"name": "codex_subscription", "version": "1"}},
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


def launch_options(agent, arguments, default_model):
    settings, arguments = launch_settings(arguments) if agent == "claude" else ({}, arguments)
    selected = default_model
    suffix = ""
    forwarded = []
    options = iter(arguments)
    for option in options:
        if option == "--":
            forwarded.extend([option, *options])
            break
        if option == "--codex":
            continue
        if option == "--model" or option.startswith("--model="):
            value = next(options) if option == "--model" else option.split("=", 1)[1]
            selected, _, suffix = value.removeprefix("codex-subscription/").partition(":")
            if agent == "claude":
                forwarded.extend(("--model", selected))
        else:
            forwarded.append(option)
    return settings, selected, suffix, forwarded


def claude_command(binary, directory, arguments, settings, models, options, selected, fast, base_url, key):
    overrides = {
        "ANTHROPIC_BASE_URL": base_url,
        "ANTHROPIC_AUTH_TOKEN": key,
        "ANTHROPIC_API_KEY": "",
        "ANTHROPIC_MODEL": selected,
        "ANTHROPIC_DEFAULT_OPUS_MODEL": selected,
        "ANTHROPIC_DEFAULT_SONNET_MODEL": selected,
        "ANTHROPIC_DEFAULT_FABLE_MODEL": selected,
        "ANTHROPIC_DEFAULT_HAIKU_MODEL": fast,
        "ANTHROPIC_SMALL_FAST_MODEL": fast,
        "CLAUDE_CODE_SUBAGENT_MODEL": selected,
        "ANTHROPIC_CUSTOM_MODEL_OPTION": selected,
        "ANTHROPIC_CUSTOM_MODEL_OPTION_SUPPORTED_CAPABILITIES": "effort,thinking,adaptive_thinking",
        "CLAUDE_CODE_MAX_CONTEXT_TOKENS": str(models[selected]["contextWindow"]),
        "CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY": "0",
        "CLAUDE_CODE_USAGE_PROVIDER": "codex",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    }
    settings["availableModels"] = list(models)
    settings["env"] = settings.get("env", {}) | overrides
    settings.setdefault("modelPicker", {"replaceBuiltInOptions": True, "options": options})
    path = directory / "settings.json"
    write_json(path, settings)
    return [binary, "--settings", str(path), *arguments], overrides


def pi_command(agent, binary, arguments, models, selected, effort, base_url, key):
    overrides = {
        "CODEX_SUBSCRIPTION_URL": base_url,
        "CODEX_SUBSCRIPTION_API_KEY": key,
        "CODEX_SUBSCRIPTION_MODELS": json.dumps(list(models.values())),
    }
    provider = "pi-provider.ts" if agent == "pi" else "provider.ts"
    extension = ["--extension", str(DIRECTORY / provider)]
    if agent == "omp" and arguments[:1] == ["models"]:
        return [binary, *arguments, *extension], overrides
    return [
        binary, *extension, "--model", f"codex-subscription/{selected}",
        "--models", "codex-subscription/*", "--thinking", effort, *arguments,
    ], overrides


def main(agent, arguments):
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
    definitions = json.loads((DIRECTORY / "models.json").read_text())
    allowed = {entry["id"]: entry for entry in definitions}
    fast_model = definitions[0]["id"]
    model = config.get("model", fast_model)
    settings, selected_model, thinking, arguments = launch_options(agent, arguments, model)
    settings.setdefault("effortLevel", config.get("model_reasoning_effort", "high"))
    if selected_model not in allowed:
        raise ValueError(f"Choose a Codex model from {', '.join(allowed)}")
    model_cache = codex_directory / "models_cache.json"
    cached_models = (
        {entry["slug"]: entry for entry in json.loads(model_cache.read_text()).get("models", [])}
        if model_cache.exists()
        else {}
    )
    models = {}
    options = []
    catalog_models = []
    for model_id in allowed:
        cached = cached_models.get(model_id, {})
        context_window = config.get("model_context_window") if model_id == model else None
        label = cached.get("display_name") or model_id
        efforts = [entry["effort"] for entry in (cached.get("supported_reasoning_levels") or [])]
        thinking_levels = efforts or ["low", "medium", "high", allowed[model_id]["effort"]]
        models[model_id] = {
            "id": model_id,
            "name": label,
            "reasoning": True,
            "thinkingLevelMap": {
                level: level if level in thinking_levels else None
                for level in ("minimal", "low", "medium", "high", "xhigh", "max")
            },
            "input": cached.get("input_modalities") or ["text", "image"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": context_window or cached.get("context_window") or 272000,
            "maxTokens": 32768,
            "compat": {"supportsMaxOutputTokens": False},
        }
        options.append({
            "model": model_id,
            "label": label,
            "description": cached.get("description") or "",
        })
        catalog_model = {"id": model_id, "object": "model", "owned_by": "openai"}
        if efforts:
            catalog_model["thinking"] = {"levels": efforts}
        catalog_models.append(catalog_model)
    settings["modelSettings"] = settings.get("modelSettings", {}) | {
        model_id: {"effortLevel": entry["effort"], **settings.get("modelSettings", {}).get(model_id, {})}
        for model_id, entry in allowed.items()
    }
    local_key = secrets.token_urlsafe(32)
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    base_url = f"http://127.0.0.1:{port}"
    with tempfile.TemporaryDirectory(prefix="codex-subscription-") as temporary:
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
                            {"name": selected_model, "alias": "claude-sonnet-5", "fork": True},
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
        environment.update(NO_PROXY=no_proxy, no_proxy=no_proxy)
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
                binary = str(Path.home() / ".nix-profile/bin" / agent)
                registered = {name: spec for name, spec in models.items() if name in available}
                if agent == "claude":
                    command, overrides = claude_command(
                        binary, directory, arguments, settings, registered,
                        [option for option in options if option["model"] in registered],
                        selected_model, fast_model if fast_model in registered else selected_model,
                        base_url, local_key,
                    )
                else:
                    command, overrides = pi_command(
                        agent, binary, arguments, registered, selected_model,
                        thinking or allowed[selected_model]["effort"], base_url, local_key,
                    )
                environment.update(overrides)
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
    agent = sys.argv[1]
    try:
        sys.exit(main(agent, sys.argv[2:]))
    except (OSError, ValueError, RuntimeError, StopIteration) as error:
        sys.exit(f"{agent} --codex: {error}")
