#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
output=${1:-.local/cmux-monitor}
mkdir -p "$(dirname "$output")"
exec xcrun swiftc -Osize -module-name CMuxMonitor monitor/monitor.swift -o "$output"
