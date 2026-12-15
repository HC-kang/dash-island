#!/usr/bin/env bash
# Build outside the installed app. No network, account selection or persisted report.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -j 6 -target arm64-apple-macos13.0 -parse-as-library -o "$d/ForecastReport" \
  $(find Sources/{Domain,Infra,Adapters,AppCore} -name '*.swift' | sort) scripts/ForecastReport.swift
"$d/ForecastReport"
