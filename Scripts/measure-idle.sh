#!/usr/bin/env bash
#
# measure-idle.sh -- what the running app costs while nothing is happening.
#
#     Scripts/measure-idle.sh [seconds] [process]   (default 60, DiskBop)
#
# The second argument is which process to charge. "DiskBop" is the app;
# "DiskBopAgent" is the background helper that keeps indexes current while the
# app is closed. Both have to be measured, because between them they are what
# the owner's Mac is paying for.
#
# Reads the kernel's per-process accounting through proc_pid_rusage, the same
# source Activity Monitor's Energy tab draws on. Every figure is charged to
# this one process, so the numbers hold on a busy development Mac -- unlike
# top's IDLEW, which counts wakeups *from package idle* and reads zero for
# everything the moment anything else keeps the CPU awake.
#
# DiskBop does not poll. While it is watching a disk it waits on FSEvents,
# which wakes it only when something actually changes, plus one capacity check
# every five minutes per watched *internal* disk -- and no timer at all when
# nothing is watched. Over a quiet minute the wakeup count should therefore be
# in the single digits, not the hundreds.
#
# CPU time, cycles and instructions are the work those wakeups did. Billed
# energy is accounted in coarse quanta; a zero over a short window means
# "below one quantum", not zero.
#
set -euo pipefail

SECONDS_TO_SAMPLE="${1:-60}"
PROCESS="${2:-DiskBop}"
PID="${DISKBOP_PID:-$(pgrep -x "$PROCESS" | head -1 || true)}"
[[ "$SECONDS_TO_SAMPLE" =~ ^[1-9][0-9]*$ ]] || { echo "expected a positive duration" >&2; exit 2; }
[[ -n "$PID" ]] || { echo "$PROCESS is not running" >&2; exit 1; }

TOOL_DIR="$(mktemp -d)"
TOOL="$TOOL_DIR/diskbop-rusage"
trap 'rm -f "$TOOL"; rmdir "$TOOL_DIR"' EXIT
clang -O2 -o "$TOOL" -x c - <<'C'
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

int main(int argc, char **argv) {
	if (argc != 3) { fprintf(stderr, "usage: %s pid seconds\n", argv[0]); return 2; }
	pid_t pid = (pid_t)atoi(argv[1]);
	unsigned seconds = (unsigned)atoi(argv[2]);
	mach_timebase_info_data_t clock;
	if (mach_timebase_info(&clock) != KERN_SUCCESS || !clock.denom) return 1;
	struct rusage_info_v4 before, after;
	if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&before) != 0) { perror("proc_pid_rusage"); return 1; }
	uint64_t start = mach_absolute_time();
	while ((seconds = sleep(seconds)) != 0) {}
	if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&after) != 0) { perror("proc_pid_rusage"); return 1; }
	if (after.ri_proc_start_abstime != before.ri_proc_start_abstime) return 1;
	/* Both times use Mach ticks. On M1 the ratio is 125/3 ns per tick. */
	uint64_t elapsed = mach_absolute_time() - start;
	uint64_t cpu = (after.ri_user_time - before.ri_user_time)
	             + (after.ri_system_time - before.ri_system_time);
	double ns_per_tick = (double)clock.numer / clock.denom;
	printf("%.0f %.0f %llu %llu %llu %llu %llu\n", cpu * ns_per_tick, elapsed * ns_per_tick,
	       (unsigned long long)(after.ri_interrupt_wkups - before.ri_interrupt_wkups),
	       (unsigned long long)(after.ri_pkg_idle_wkups - before.ri_pkg_idle_wkups),
	       (unsigned long long)(after.ri_cycles - before.ri_cycles),
	       (unsigned long long)(after.ri_instructions - before.ri_instructions),
	       (unsigned long long)(after.ri_billed_energy - before.ri_billed_energy));
	return 0;
}
C

read -r CPU_NS WALL_NS INTERRUPT_WAKEUPS IDLE_WAKEUPS CYCLES INSTRUCTIONS ENERGY_NJ \
	< <("$TOOL" "$PID" "$SECONDS_TO_SAMPLE")

per_second() { echo "$1 * 1000000000 / $WALL_NS" | bc -l; }

printf '%s (pid %s), %.2fs sample:\n' "$PROCESS" "$PID" "$(echo "$WALL_NS / 1000000000" | bc -l)"
printf '  interrupts     %8d      %6.1f/s  (interrupt wakeups)\n' \
	"$INTERRUPT_WAKEUPS" "$(per_second "$INTERRUPT_WAKEUPS")"
printf '  cpu time       %8.2f ms   %6.4f%% of one core\n' \
	"$(echo "$CPU_NS / 1000000" | bc -l)" "$(echo "$CPU_NS * 100 / $WALL_NS" | bc -l)"
printf '  cycles         %8.2f M    %6.2f M/s\n' \
	"$(echo "$CYCLES / 1000000" | bc -l)" "$(per_second "$(echo "$CYCLES / 1000000" | bc -l)")"
printf '  instructions   %8.2f M    %6.2f M/s\n' \
	"$(echo "$INSTRUCTIONS / 1000000" | bc -l)" "$(per_second "$(echo "$INSTRUCTIONS / 1000000" | bc -l)")"
printf '  billed energy  %8.2f mJ   %6.3f mW\n' \
	"$(echo "$ENERGY_NJ / 1000000" | bc -l)" "$(per_second "$(echo "$ENERGY_NJ / 1000000" | bc -l)")"
printf '  idle wakeups   %8d      (package-idle only; 0 on a busy machine)\n' "$IDLE_WAKEUPS"
