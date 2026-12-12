#!/usr/bin/env bash
set -euo pipefail
"${PYTHON:-python3}" -m orbital_mission_compiler.eval_runner
