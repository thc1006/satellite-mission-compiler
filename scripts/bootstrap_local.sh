#!/usr/bin/env bash
set -euo pipefail

uv sync --locked --extra dev --extra mcp
uv run python scripts/verify.py
