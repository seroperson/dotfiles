#!/bin/sh
hooks=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 0
python3 "$hooks/herdr-codex.py" scan
sh "$hooks/herdr-tab-name.sh" --auto >/dev/null 2>&1
