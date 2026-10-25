# Host freeze on 2026-10-02

The previous boot experienced severe memory pressure and I/O starvation before
the user hard-reset the machine. Uno work is paused pending safe resumption.
The host has approximately 27.6 GiB usable RAM, 8 GiB swap and 16 logical CPUs.

## Evidence

Times below are UTC, from the previous boot's persistent journal and
`/var/log/sysstat/sa02`. The restart is recorded at 20:06:14.

| Time | Observation |
| --- | --- |
| 18:29:34 | `systemd-oomd` killed `t3code.service` and its process group. Its cgroup used 9.6G; the monitored user-service pressure exceeded 50% for over 20 seconds. |
| 19:10:02 | Available RAM was about 12.5 GiB; about 5.7 GiB of swap was already occupied. |
| 19:20:00 | All 8 GiB of swap was occupied. |
| 19:30:54 | Available RAM fell to about 1.24 GiB; one-minute load reached 209.20 and 151 tasks were blocked. |
| 19:37:06 onward | Snap repeatedly missed its five-minute watchdog deadline. Journald and the DNS resolver reported memory pressure. |
| 20:01:32 | Swap remained full; available RAM was about 1.33 GiB. Interval CPU I/O wait was 69.83%; ten-second full I/O stall pressure was 90.14%. |
| 20:03–20:05 | Desktop input-lag warnings and service timeouts continued; previous boot's journal ends at 20:05:21. |

No late kernel OOM kill, kernel panic or GPU reset was found in the readable
journal. The absence of a recorded kernel failure does not establish that none
occurred immediately before power loss. The evidence directly establishes
reclaim/I/O stalls and userspace watchdog failures.

## Contribution and limits of attribution

The agent launched independent compiler builds and tests without an aggregate
memory, CPU or task limit. Uno's `llvmBackendUnitCount` caps compilation only
at online processor count; on this host a large self-build can start 16 Clang
jobs. Concurrent agent builds multiply that fanout. The 384 MiB Uno managed-heap
limit does not cap Clang, LLVM, worker stacks, other native allocations or the
whole descendant process tree.

Persistent execution records also show concurrent Chromium C++ compilation
outside the Uno workspace. They do not provide a continuous per-process memory
history. Therefore the final spike cannot be assigned precisely to one process,
and the evidence does not support blaming only Uno or only Chromium. Uno's
unguarded parallel work contributed, and continuing it after contention and
timeouts was a preventable orchestration error.

Earlier deliberate Uno regression crashes were isolated stack/allocator failures
and are not evidence of the cause of the later host freeze.

## Prevention applied

`tools/safe-build` runs engineering commands in a dedicated systemd user scope
under one `uno-build.slice`. The installed shared slice has:

- `MemoryHigh=4G`, `MemoryMax=6G`, `MemorySwapMax=0`;
- `CPUQuota=200%`, reduced CPU/I/O weights, `TasksMax=256`;
- one cross-agent build lock, a 30-minute scope deadline and five-second stop
  timeout;
- admission requiring the configured memory maximum plus 8 GiB available RAM,
  at most 1 GiB existing swap usage, and low memory/I/O stall pressure;
- a runtime monitor that stops only its own scope if the 8 GiB RAM reserve or
  pressure thresholds are breached;
- persistent JSONL telemetry, written during execution, including cgroup memory
  peak/events, CPU usage, task count and host pressure.

The kernel budget covers descendant processes together. It is separate from the
T3 application, so a failed build can be contained without intentionally killing
the editor. It cannot bound unrelated applications that do not use the slice.
The guard fails explicitly if systemd or required controls are unavailable; it
does not silently run the command without limits.

Install the policy on this workstation:

```sh
install -m 0644 tools/uno-build.slice ~/.config/systemd/user/uno-build.slice
systemctl --user daemon-reload
```

Use it for every heavy command:

```sh
tools/safe-build -- node tests/native-tail-control.mjs /path/to/uno /path/to/llvm /path/to/lib
```

Resource failures require investigation; retries and increased limits are not
the response. Read-only agents may continue in parallel, but heavy execution is
serialized. Compiler worker scheduling still needs a separate source change to
respect explicit execution budgets rather than online CPU count alone.

Selected incident evidence is preserved at
`~/.local/state/uno/incidents/2026-10-02/`. Earlier bootstrap artifacts under
`/tmp` were removed by the reboot, so their executable evidence must be rebuilt
under the guard before further acceptance claims.

## Budget revision (2026-10-22)

With the user's approval the budget was resized from measured demand. One clang
`-O2` unit of 15 MB IR peaks at about 0.5 GiB and takes 35 s; builds were
CPU-bound at two lanes. The `tilda-ci` container, which had peaked at its
16 GiB limit, was reduced to 8 GiB and six CPUs (`limits.memory`,
`limits.cpu.allowance=600ms/100ms`). Uno work now has a parent `uno.slice`
ceiling of 12 GiB and ten CPU equivalents, containing `uno-build.slice`
(8 GiB high, 10 GiB max, eight CPUs, 1024 tasks) and a new `uno-dev.slice`
(3 GiB high, 4 GiB max, four CPUs) for servers/browsers that agents previously
ran unguarded inside the agent host's cgroup. All keep zero swap. Admission now
requires the slice maximum plus a 3 GiB host reserve, and running scopes stop
below that reserve; the previous 8 GiB reserve would have made the larger budget
unusable whenever the container was busy. A probe showed children and `setsid`
grandchildren stay in the scope, and a grandchild touching 5 GiB under the dev
slice was throttled at its 3 GiB high mark and its scope stopped by the guard,
with host available memory unchanged.

Later the same day the guard's I/O stall threshold (admission and running-scope
stop) was raised from 20% to 40% host-wide `full avg10`. The `tilda-ci`
container's runners hold host-wide I/O stall at 10-20% at a few MiB/s while
`uno.slice` itself shows none, so the 20% threshold refused or stopped Uno work
that was not contributing; the freeze itself ran at 70-90%. A `--wait-lock`
caller now waits for admission instead of failing, and each guarded command gets
an on-disk `TMPDIR` (removed on success), after leaked test directories refilled
the 4 GiB tmpfs `/tmp` and were charged to the build slice as shared memory.

The memory stall threshold was likewise raised from 2% to 10% host-wide
`full avg10`. A guarded run was stopped at 2.1% while the host had about 20 GB
available, flat swap and a 1.3 GiB scope: routine page-cache reclaim with little
free memory. The 3 GiB available-RAM reserve remains the primary memory guard.
