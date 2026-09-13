#!/usr/bin/env bash
#
# benchmark.sh -- run the scanner benchmarks and print the numbers.
#
# Usage:
#   Scripts/benchmark.sh                  # synthetic tree, this disk
#   Scripts/benchmark.sh /Volumes/Studio  # a real volume
#
# Everything here is release mode, because the debug scanner is a different
# program. A figure from a warm run on an SSD says nothing about a cold run on
# a hard disk: record the hardware, the filesystem and the state of the cache
# beside any number that leaves this machine.
#
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

export DISKBOP_BENCHMARK=1
[[ $# -gt 0 ]] && export DISKBOP_BENCH_PATH="$1"

echo "==> $(sw_vers -productName) $(sw_vers -productVersion) · $(sysctl -n machdep.cpu.brand_string)"
echo "==> $(sysctl -n hw.ncpu) cores, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB memory"

# A figure without its conditions is not a measurement. Load is the one that
# moves these numbers most: the enumerator baseline is latency-bound and gets
# hurt worst by a busy machine, which flatters the comparison. Anything above
# about 2 is not worth publishing.
LOAD="$(sysctl -n vm.loadavg | awk '{print $2}')"
echo "==> load average $LOAD$(pmset -g therm 2>/dev/null | grep -q 'CPU_Speed_Limit' && echo ' · THERMALLY LIMITED')"
if (( $(echo "$LOAD > 2.0" | bc -l) )); then
	echo "    the machine is busy; these numbers are a floor, not a measurement" >&2
fi
[[ -n "${DISKBOP_BENCH_PATH:-}" ]] && df -h "$DISKBOP_BENCH_PATH" | tail -1 | sed 's/^/    /'

swift test -c release --filter ThroughputTests 2>&1 \
	| grep -vE '^(Building|Compiling|\[|◇|✔ Test|↳)' \
	| grep -v '^$'
