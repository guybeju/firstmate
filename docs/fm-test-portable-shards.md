# Firstmate portable test shards

`bin/fm-test-run.sh` owns portable lane composition and execution.
`bin/fm-test-isolation-proof.sh` owns the proven-isolated candidate set.

## Verification inputs

Balance hints come from serial runs of the real lanes on `ubuntu-latest`.
The concurrent isolation proof in [fm-test-isolation-proof.md](fm-test-isolation-proof.md) establishes concurrency safety, not serial CI duration.
Local timings are not interchangeable with CI timings: platform and machine load can affect each script differently and change their relative weights.

The parallel hint table was refreshed on 2026-12-21 from the `FM_TEST_END` log markers of five `carry-hosted-tests.yml` runs on `ubuntu-24.04` runners: [49606008476](https://github.com/guybeju/firstmate/actions/runs/49606008476), [49606036918](https://github.com/guybeju/firstmate/actions/runs/49606036918), [49606074902](https://github.com/guybeju/firstmate/actions/runs/49606074902), [49606107065](https://github.com/guybeju/firstmate/actions/runs/49606107065), and [50664923094](https://github.com/guybeju/firstmate/actions/runs/50664923094).
Each parallel hint is the slowest passing `duration_ms` per script across those runs, including a second attempt of lane 2 in the first and third.
In those two runs the first attempt of lane 2 was cancelled at its 30-minute cap, so only the scripts that had already passed there count.
`tests/fm-captain-hold-lifecycle.test.sh` gained cases between the fourth run, which holds its slowest sample, and the fifth, so its 832738 ms hint can be low for a slow runner.
`tests/fm-backend-t3code.test.sh` and `tests/fm-t3-mcp.test.sh` run in the portable parallel lanes: every case id the backend suite spawns carries a per-run suffix and its cleanup removes only the `/tmp/fm-<id>` directories that run created, and both suites passed running concurrently with each other and beside another parallel suite (see [`fm-test-isolation-proof.md`](fm-test-isolation-proof.md)).

Two parallel hints are newer: `tests/fm-backend-t3code.test.sh` (245425 ms) and `tests/fm-brief.test.sh` (17111 ms) gained cases, and each hint is the slowest passing sample since then, from runs [52122458977](https://github.com/guybeju/firstmate/actions/runs/52122458977) and [52116548280](https://github.com/guybeju/firstmate/actions/runs/52116548280).

The serial hint table was refreshed on 2026-11-27 from the `FM_TEST_END` log markers of five `carry-hosted-tests.yml` runs on `ubuntu-24.04` runners: [45951146769](https://github.com/guybeju/firstmate/actions/runs/45951146769), [45947430950](https://github.com/guybeju/firstmate/actions/runs/45947430950), [45942599849](https://github.com/guybeju/firstmate/actions/runs/45942599849), [45942599831](https://github.com/guybeju/firstmate/actions/runs/45942599831), and [45240120207](https://github.com/guybeju/firstmate/actions/runs/45240120207).
That workflow uploads no timing artifact, so the job logs are the only source.
Each serial hint is the slowest passing `duration_ms` per script across those runs.
None of the five runs was green as a whole, and in three of them serial shard 4 was cancelled at its 30-minute cap, so its scripts after the cancellation point have samples only from the other two runs.
One file's passing duration varied by up to about 1.8x between these runs, which is why per-file maxima rather than medians are the packing weights.
Fourteen serial hints are exceptions.
`tests/fm-pr-merge-top-home.test.sh` (88934 ms) is newer than those runs, and its hint is the slowest of three passing samples, from run [51636675471](https://github.com/guybeju/firstmate/actions/runs/51636675471); runs [51564997281](https://github.com/guybeju/firstmate/actions/runs/51564997281) and [51581770722](https://github.com/guybeju/firstmate/actions/runs/51581770722) had 70301 and 74826 ms.
`tests/fm-watches.test.sh` (164946 ms) is newer than those runs, and its hint is its one passing sample since it gained the cases on files and commands, from run [52071820023](https://github.com/guybeju/firstmate/actions/runs/52071820023).
`tests/fm-pr-merge-watches.test.sh` (157792 ms) is newer than those runs, and its hint is the slower of two passing samples, from run [52060675323](https://github.com/guybeju/firstmate/actions/runs/52060675323); run [52071820023](https://github.com/guybeju/firstmate/actions/runs/52071820023), with two more cases, had 157674 ms.
`tests/fm-pr-merge-no-task.test.sh` (91788 ms) is newer than those runs, and its hint is its one passing sample, from run [52097467117](https://github.com/guybeju/firstmate/actions/runs/52097467117).
`tests/fm-test-run.test.sh` (437766 ms) moved here from the parallel lanes on 2026-12-21, and its hint comes from the five runs of the parallel refresh.
`tests/fm-harness-liveness-drift-live-e2e.test.sh` (1309 ms) and `tests/fm-secondmate-busy-contract-live-e2e.test.sh` (90000 ms) failed in every one of those runs, so they keep their earlier hints, which are above every failed sample.
`tests/fm-captain-hold-top-home.test.sh` (49038 ms) is newer than those runs, and its hint is its one passing sample, from run [51592129453](https://github.com/guybeju/firstmate/actions/runs/51592129453) of 2026-12-24.
`tests/fm-folder-programs.test.sh` (12563 ms) and `tests/fm-lavish.test.sh` (246 ms) are newer than those runs, and each hint is the slowest of three passing samples, from runs [52110886665](https://github.com/guybeju/firstmate/actions/runs/52110886665), [52116548280](https://github.com/guybeju/firstmate/actions/runs/52116548280), and [52122458977](https://github.com/guybeju/firstmate/actions/runs/52122458977).
The first of them gained five cases after its slowest sample.
`tests/fm-secondmate-safety.test.sh` (132412 ms), `tests/fm-spawn-herdr-lease.test.sh` (23614 ms), and `tests/fm-backend-orca.test.sh` (29662 ms) changed after those runs, and each hint is the slowest of the same three samples.
The native-Windows-only `tests/fm-pi-windows-shell-invocation.test.sh` retains its separate 5121 ms measurement from 2026-09-06T21:02Z instead of a portable capability skip.
An existing live-capability skip is a portable-runner measurement, not a timing claim for the unavailable live integration.
Observed maxima provide conservative packing weights, not an upper bound on future durations.

A cancelled job's wall time is only a lower bound, and its unfinished or never-started scripts have no completed sample.
A failed script's duration is excluded even when its lane uploaded an artifact.
Treating a lane that finished with an assertion failure as a healthy whole-lane sample would hide the failure.
Collect successful per-script measurements for every member before calculating a split.

The supervision-host suite is four serial members so no one file occupies a whole CI shard: `tests/fm-supervision-host-drain.test.sh` (report, dispatch, BRANCH OUTCOMES), `tests/fm-supervision-host-hook.test.sh` (Claude Stop-hook re-arm and hand-back), `tests/fm-supervision-host.test.sh` (host loop wakes, closes, mirror, return), and `tests/fm-supervision-host-park.test.sh` (latch, park boundary, compaction, lock ownership).
`test_portable_serial_packing_budget_boundary` pins every other fixture script to 1 ms, so packing exactly at the 1200000 ms budget is accepted and one millisecond above it is refused even when real serial members have no hint.
The coverage-guard test owns modeled real-hint headroom under that budget.
Do not discount a local speedup from CI packing weights.

## Parallel lanes

The two parallel lanes use longest-processing-time assignment over those hints.
[`tests/fm-pi-primary-types.test.sh`](../tests/fm-pi-primary-types.test.sh) owns its typecheck dependencies independently of the lane's installed Pi runtime.
[`bin/fm-test-run.sh`](../bin/fm-test-run.sh) holds the duration values in `portable_parallel_weight_hints` and the ordered memberships and lane-specific prerequisite constraints beside `list_portable_parallel_1` and `list_portable_parallel_2`.
Read the derived packing estimates with that runner's `--check-coverage`; its header and `--help` own the output fields and the selection-specific `--list-scheduled` weight rules.
The largest individual hint sets a lower bound on the estimated duration of any split, regardless of how evenly the remaining work is assigned.
The CI cap follows the three-tier timeout policy in [Timeouts](#timeouts) below.

[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_parallel_lanes_stay_duration_balanced`, requires every parallel member to have a hint and the lane sums to differ by no more than five percent of the larger sum.
Its scheduling regressions also check stored parallel lane order and preserve serial-weight scheduling for other selections.
These checks do not detect a script outgrowing an existing hint or establish measured job headroom.
Refresh `portable_parallel_weight_hints` with the slowest completed `duration_ms` per script from several green CI runs' `fm-test-timing-portable-parallel-*` artifacts whenever the parallel set gains scripts or a member grows materially.

The slowest serial member is `tests/fm-remote-secondmate-lifecycle-e2e.test.sh`, whose 1080396 ms hint alone fills most of a shard's modeled budget.
Known limit: run [49606107065](https://github.com/guybeju/firstmate/actions/runs/49606107065) recorded a passing 1545573 ms sample of that suite, against 938937 to 1002557 ms in the other four runs of the parallel refresh.
That sample is over the packing budget on its own, so no lane assignment fits it and the hint stays at 1080396 ms; a runner that slow brings its shard close to the 30-minute cap.
With `tests/fm-test-run.test.sh` added, the serial hints sum to about 281 minutes, which is more than the 280 that fourteen serial shards hold under the 20-minute packing target, so there are fifteen; read the current packing from `--check-coverage`.
As of 2026-12-24 the fifteen serial shards have about 74 seconds of modeled room each, about 18 minutes in all, which is about 24 more unmeasured suites at the default weight; after that the guard refuses and a sixteenth shard is due.
This is a packing estimate from per-file maxima, not a successful whole-shard timing or a guarantee of future headroom.

## Portable serial remainder

`portable-serial` includes every `tests/*.test.sh` that is neither proven-isolated nor `real-herdr-gated`.
It keeps watcher, lock, AFK, real tmux, daemon, secondmate lifecycle, bootstrap, the `live-harness-optin` family, GUI-backend, and other unproven work serial.
It also holds `tests/fm-test-run.test.sh`, which left the proven-isolated set to balance the parallel lanes (see [`fm-test-isolation-proof.md`](fm-test-isolation-proof.md)).
Membership is derived rather than enumerated, so a newly added test lands here by default.

## Portable serial CI shards

On green CI run [30725985757](https://github.com/kunchenguid/firstmate/actions/runs/30725985757), that remainder accumulated 19m04s of script time against a 20-minute job timeout.
On [PR 1495](https://github.com/kunchenguid/firstmate/pull/1495), its main step ran about 19m51s before the job was cancelled at that boundary.
`portable-serial-<k>of<n>` splits it across `n` separate CI runners.
Each shard is still strictly serial in itself, and separate runners mean no two of these stateful scripts ever share a machine, so the split needs no concurrency isolation proof.

`bin/fm-test-run.sh` owns `n` and refuses any lane whose `of<n>` disagrees with it.
`.github/workflows/ci.yml` derives the same `n` from `strategy.job-total` rather than a literal, so changing the shard count in either file without the other fails the lane loudly instead of leaving part of the required suite unrun.

Assignment is longest-processing-time bin packing over per-script duration hints embedded in `bin/fm-test-run.sh`.
[Verification inputs](#verification-inputs) owns the measurement provenance and exceptions.
A script with no hint gets the conservative `PORTABLE_SERIAL_DEFAULT_WEIGHT_MS` default.
Hints only affect balance: the coverage guard keeps the partition complete and disjoint whatever they say, so a stale hint costs a slower shard rather than lost coverage.
Balance is still worth keeping current, because enough unmeasured scripts let one shard carry more than twice another shard's real work and reach the job cap while another runner sits idle.
`bin/fm-test-run.sh --check-coverage` reports the unmeasured share as `serial_unhinted=` and refuses past `PORTABLE_SERIAL_MAX_UNHINTED_PERCENT`.
That catches missing hints, not stale existing hints: the host suite still had a 41512 ms hint after growing to over 1000 seconds in CI, so the old split placed it beside another 12 minutes of work while passing the guard.
Refresh the hints whenever a serial member grows materially or the lane gains scripts, rather than waiting for missing-hint coverage to trip.

`bin/fm-test-run.sh` owns the per-shard packing, so its `--check-coverage` output is the current account of lane size and coverage rather than a copied inventory.
Its header and `--help` own the modeled-budget check and output fields; read the current estimates from `--check-coverage` instead of retaining copied lane sums here.
[`tests/fm-test-run.test.sh`](../tests/fm-test-run.test.sh), in `test_portable_serial_packing_budget_boundary`, verifies acceptance exactly at the budget and refusal one millisecond above it through the executable runner.
The watch-triage suite is three serial members so no one file occupies a whole CI shard: `tests/fm-watch-triage.test.sh` (classifier, signal/turn-end absorb, wedge ladder, gone endpoints, TERM, busy-pane age, timer repair, procevent, heartbeat/afk hand-off, exit picker), `tests/fm-watch-triage-pause.test.sh` (declared waits, captain-call holds, ready-PR merge waits, pause transitions, away/quiet holds, paused-until and background-job waits), and `tests/fm-watch-triage-wedge-defer.test.sh` (wedge-threshold deferrals).
The estimates use per-file maxima from different runs, not measured rebalanced jobs or an end-to-end latency guarantee.
Even so, maxima from five runs do not establish a P95 or guarantee future headroom.
Job timeouts remain hang tripwires under the policy in [Timeouts](#timeouts) below; they are not the desired healthy duration.
`tests/fm-ci-workflow.test.sh` compares the parsed CI matrix to the executable runner lanes, and the runner rejects parallel `--jobs` on a serial lane even when that shard has only one member.

Refresh the CI-derived hints by downloading the per-shard timing artifacts from several green CI runs and replacing the `portable_serial_weight_hints` table in `bin/fm-test-run.sh` with the slowest measured `duration_ms` per `path`:

```sh
for run in <run-id> <run-id> <run-id>; do
  gh-axi run download "$run" -R kunchenguid/firstmate --dir "/tmp/fm-serial/$run"
done
jq -r '.scripts[] | select(.exit == 0) | [.path, .duration_ms] | @tsv' /tmp/fm-serial/*/fm-test-timing-portable-serial-*/*.json \
  | awk -F'\t' '$2 > m[$1] { m[$1] = $2 } END { for (p in m) print p, m[p] }' \
  | LC_ALL=C sort
bin/fm-test-run.sh --check-coverage
```

A timed-out shard may upload no artifact, so include a complete green run or the slowest scripts go unmeasured in exactly the shard that needs them most.
Completed shards from a partial run can supplement that complete baseline, but never treat missing tail scripts or the timeout duration as successful samples.
Measure native-Windows-only scripts through the focused Git Bash runner and retain that `duration_ms` separately, because the portable CI shards skip them.

## Coverage guard

`bin/fm-test-run.sh --check-coverage` verifies that both parallel lanes partition the proven-isolated set.
It also verifies that the parallel lanes, portable serial lane, and real-Herdr family are disjoint and cover every `tests/*.test.sh` script.
It separately verifies that the portable serial CI shards are non-empty, disjoint, and together equal the portable serial lane.
Its hint-coverage and modeled-budget checks are described in [Portable serial CI shards](#portable-serial-ci-shards); neither replaces inspection of actual CI timing artifacts.

## Timing artifacts

Portable shards, each portable serial shard, and the Herdr lane upload runner-generated timing JSON.
`bin/fm-test-run.sh --aggregate-json` creates the combined summary artifact.
`.github/workflows/ci.yml` owns the exact artifact names and aggregation wiring.

## Lint partitions and end-to-end latency

`bin/fm-lint.sh` owns two canonical CI partitions, each attempting full source-aware ShellCheck analysis and running workflow validation, backend-purity, and doctor-pin checks.
CI requires its per-root bounds, so an unenforceable deadline or address-space limit refuses lint rather than running uncapped; the script header owns the envelope, per-root execution contract, and memory fallback.
Its `--list-files` interface exposes partition membership; `tests/fm-lint.test.sh` verifies complete/disjoint executed roots, initial analysis flags, and fallback reporting.
The workflow uploads each partition's quiet telemetry plus its per-root lifecycle sidecar to distinguish analysis cost, memory use, and host contention.
No fast mode, path skips, or paid runner provisioning is part of this layout.

The longer-term performance objective remains a complete green run under fifteen minutes including start delay, but the three watch-triage members still sum to about 42 minutes of hosted test time.
The immediate packing target is the runner's modeled script budget, not a claim that more shards alone can make an indivisible script faster.
The layout uses twenty long-lived Linux jobs (fifteen serial, two parallel, Herdr, two lint), plus short checks and macOS; insufficient shared account capacity can erase the packing gain.
Compare complete before/after runs, preserve cancelled and partial-run evidence, and measure a representative normal-run sample before claiming a P95 improvement.
The workflow retains per-PR supersession and keeps only the newest of close main pushes' runs, without changing the compliance workflow's event semantics.

## Local entry points

[CONTRIBUTING.md](../CONTRIBUTING.md) owns the local test policy and common entry points.
`bin/fm-test-run.sh --help` owns exact lane names, selection flags, and bounded `--jobs` mechanics.

## Timeouts

CI job timeouts follow one three-tier policy, so the workflow reads as a policy rather than as a collection of per-job numbers.
Every tier is a hang tripwire with headroom above the healthy duration, never a packing estimate or a runtime target.
A lane that reaches its tier bound needs investigation and a distribution or runtime fix, not a larger timeout to fit the same work.

| Tier | Jobs | Bound | Rationale |
|---|---|---|---|
| Fast | coverage guard, repo invariants, timing aggregate, Full suite verdict | 5 minutes | Seconds-long local work, so the tripwire only catches a hung runner. |
| Normal | lint partitions, portable parallel shards, portable serial shards, macOS stock Bash | 30 minutes, one value shared by every job in the tier | One shared hang tripwire keeps every ordinary test and lint lane on the same policy instead of allowing per-lane packing estimates or one-off caps to set the bound. |
| Heavy | Herdr | family-run step 20 minutes under a 75-minute job-level last-resort backstop | Healthy runs finish in about 7-10 minutes, so the step tripwire fails a wedged suite while the `always()` cleanup and timing upload still run, and the job cap only catches a hang outside that step. |

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) holds the executable values and names each job's tier beside its `timeout-minutes`.
[`tests/fm-ci-workflow.test.sh`](../tests/fm-ci-workflow.test.sh) holds the policy against the parsed workflow: every job belongs to exactly one tier, the workflow carries exactly three distinct job-level values, the fast tier stays within 5-10 minutes, the normal jobs share one 30-minute budget, and the Herdr family-run step is the 20-minute tripwire below its job backstop with an `always()` teardown after it.
A passing coverage guard does not establish a healthy job duration; refresh the healthy figures above from the lanes' uploaded timing artifacts.
