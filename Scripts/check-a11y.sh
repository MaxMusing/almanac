#!/bin/bash
# Accessibility rules that swift-format can't check (run by `make lint`): icon-only buttons and
# menus need an .accessibilityLabel. See Scripts/check_a11y.py.
set -uo pipefail
cd "$(dirname "$0")/.."
python3 Scripts/check_a11y.py
