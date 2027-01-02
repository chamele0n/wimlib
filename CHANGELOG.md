# GPU fork changelog

This file tracks the Windows GPU experiments based on upstream wimlib 1.14.5
(cd5e231c). [NEWS.md](NEWS.md) remains the upstream release history.
V1 through V6 are reconstructed from the saved source snapshots and test
reports. These labels describe prototypes, not Git tags or upstream releases.
Add new fork changes at the top, including verification status.

## 8.5 - Windows filesystem pipeline preview

- Add opt-in per-file creation, write and metadata jobs for eligible verified
  streams on fresh staging trees. Preserve directory ordering, serialize
  special cases and drain every submitted task before returning errors.
- Fix zero scheduled jobs on short-name-heavy images. Resolve DOS aliases
  serially and pipeline verified writes and metadata for eligible files.
  Report the precreated subset in the pipeline summary.
- Allow capture to consume completed reads out of order, with bounded bypass,
  single-threaded deduplication and a separate optional completion-port reader.
- Add independent controls for apply, capture reads, compression and plain
  hard-link groups. Check sustained slowdowns against comparable file sizes.
- Add experimental GPU-assisted LZX apply with CPU retry, existing host digest
  checks, duty control and coverage reporting. Expand the optional CPU range
  reader from 256 KiB to a selectable ceiling of 4 MiB per reader.
- Record queue, file latency and GPU coverage in round-trip logs and CSV.
  Extend release checks for asynchronous reads, pipeline output, timestamps,
  alternate streams, hard links, GPU decode and direct export.
- V8.4 reference on Server 2019 index 2 with 16 readers and 64 MiB was
  233.319 s apply, 113.929 s capture and 375.375 s total. V8.3's best
  was 349.626 s total. These single runs do not isolate a version effect.
- PowerShell fixtures and isolated native queue checks passed locally.
  CLANG64, actual GPU decoding, full servicing and Windows Setup remain
  to be validated on the target machine.

## 8.4 - Experimental Windows WIM reads and adaptive filesystem queues

- Add opt-in range reads for small standalone resources with private file
  handles, private decompressors, ordered callbacks and existing digest checks.
  Test-DirectWim.ps1 measures single-index recompression without applying files.
- Allow up to 64 capture readers, 24 apply workers and eight OpenCL lanes.
  Adaptive capture adjusts queued bytes as well as reader count. Plain hard-link
  groups can run concurrently during file creation. Keep short names serialized.
- Resolve the target volume for filesystem capabilities and disable MinGW
  argument globbing for extended paths. Add E8 boundary and direct export cases.
- Add nine optional filesystem counters, scan timing and a read-only artifact
  inventory. Standalone tests can discard their verified output WIM.
- Windows PowerShell fixtures and isolated native queue tests passed locally.
  Full CLANG64 build, hardware timings and Windows Setup validation pending.

## 8.3 - Experimental Windows capture and apply queues

- Add opt-in concurrent file reads and hashing, ordered deduplication and
  reuse of buffered file data for CPU or OpenCL compression. Bound queued
  payloads at 64 MiB per capture. Adapt admission to sustained resource load.
- Add opt-in parallel Windows apply with dependency barriers, private worker
  contexts, parallel LZX decoding and asynchronous writes for large streams.
  Report file creation, metadata and data timings separately.
- Expose -CaptureReaders and -ApplyWorkers on round trips and applied-image
  ISO builds. Both default to zero. Keep verification and strict ACL checks.
- Avoid a scheduler/worker stage.txt sharing violation seen in the handoff
  fixture. Publish progress via a temporary file and replacement.
- Add -TestQueues to Test-WimRelease.ps1. Five PowerShell fixtures and an
  isolated Windows queue harness passed locally. Full CLANG64 build, real
  NTFS round trips, GPU timing, servicing and boot validation are pending.

## 8.2 servicing script hotfix

- Group mount tests, round trips and ISO servicing under the system drive WimTest folder. Explicit -WorkRoot paths still take precedence.

- Resolve the DISM list entry by source index and match its label against NAME
  or DISPLAYNAME on that same XML record. Preserve both fields on recapture.
- Add -MetadataOnly to Test-EditionRoundTrip.ps1 and include the compared
  values on failure. Standalone errors no longer recommend -ResumeFrom.

## 8.2 - Experimental applied-image servicing

- Add ApplyCapture and VirtualDisk modes to the isolated worker pipeline.
  Keep Mount as default. Use ordered package application, strict ACL handling,
  setup metadata checks, ordered merging and final WIM verification.
- Allow pristine SHA256-checked base VHDX files, fresh differencing children and
  detached post-servicing checkpoints for trusted resume after capture failure.
- Schedule GPU and CPU captures separately. Record grants, observed coverage and
  elapsed costs. Skip a second compression pass by default for recaptured images.
- Add an update-free single-edition round trip and synthetic capture fixtures.
  The local fixture uses a stand-in executable. Real Hyper-V, DISM, OpenCL and
  boot validation are outstanding. No new native compression algorithm.

## 8.1.1 - Mount measurements and servicing diagnostics

- Compare fresh private mounts, optimized mounts, package enumeration and
  unchanged save or discard without applying updates. Alternate order on repeats.
- Record edition timings, first-window admission prediction errors, phase costs
  and demand above 100 percent. Include a summary and automatically package
  patch logs. Preserve the detailed scheduler and quiet CIM output.
- Keep Strict as default. Balanced with the fork defers the intermediate
  standalone worker verification to final verification while retaining hashes,
  inventory checks and DISM integrity checks. Experimental, use Strict for release.
- Update ISO report labels and package names. The native codec is unchanged.
  Local validation uses fixtures. Real servicing and boot tests remain pending.

## 8.1 - Experimental parallel ISO servicing

- Keep verbose scheduler output focused on edition stage changes, resource
  limits, admission decisions and 30-second summaries. Suppress repetitive
  CIM query traces and retain the full sampling cadence in Scheduler.csv.

- Add opt-in parallel servicing for retained editions with private WIMs, mounts,
  scratch space, logs and Windows PowerShell processes. Keep sequential builds
  as the default. Both paths share package and component cleanup logic.
- Predict admission from host CPU, physical RAM, disk and GPU samples, measured
  job costs and optional history. Limit concurrency and retry failures serially.
- Validate completed editions and package inventories, resume trusted checkpoints
  and consolidate in planned index order before final compression and ISO checks.
- Include the ISO scripts and [servicing guide](SERVICING.md) in Windows packages.
  The compressor and DISM servicing engine are unchanged.
- Local checks use simulated jobs and separate Windows PowerShell workers with
  mock servicing. Real concurrent DISM, VM boot and timing remain unverified.

## 8.0 RC1 — Windows x64 GPU fork

- Fix the MSYS2 CLANG64 build of the verification cache. Use bounded
  wide-character formatting for all three paths and skip the cache if
  a path cannot be formatted safely.
- Add a 24-hour local CLI hint cache for verify --gpu, separate from
  benchmark profiles. Cache only after successful verification. Support
  --no-gpu-cache, explicit CPU mode and strict GPU cross-checks.
- Retry unavailable OpenCL timestamps twice on the affected lane only.
  Separate recovered and missing readings in diagnostics and benchmark CSV.
- Respond to five consecutive high NVML readings in Balanced verification.
  Retain the longer rolling check and independent CPU and memory controls.
- Add CLI help, fork version identification, -WimlibPath and -WimVerify
  aliases, build-time packaging with SHA256 and Test-WimRelease.ps1.
  Test-WimReleaseIso.ps1 checks Windows setup media before VM testing.
- Extend tests for missing drivers, failed initialization, transient and
  persistent profiling errors, stale hints and pressure recovery.
- V7.9 reference on patched Server 2019, three exports per mode, one
  source verification per mode. Median workflow 123.088 s CPU and
  91.842 s hybrid. Size difference +55.915 MiB. RC1 results are pending.
- Local MSVC harnesses passed on Intel OpenCL and simulated PowerShell
  workflows passed. See RC1.md for pending build, GPU and VM checks.

## V7.9 — Experimental Windows preview

- Compare concurrent CPU and GPU verification against estimated CPU time
  over sampled windows. Rotate through size classes and keep independent
  resource checks out of order. Report selection and device timing failures.
- Keep CPU worker and GPU queue controls separate. Start cold at one lane,
  allow a guarded warm start, and detect persistent NVML saturation over
  rolling samples. Use four integrity pipeline workers by default on Windows.
- Enable automatic verification with Windows verify --gpu and -GpuPreset.
  Measure source checks separately for CPU and GPU workflows. Cache qualified
  decisions for 24 hours in Test-RealWim with separate source and output keys.
- Add Test-WimCompatibility.ps1 and ISO script verification modes with CSV
  logs. DISM continues to service Windows packages.
- V7.8 reference on the patched Server 2019 image, three trials each.
  Median verification took 19.169 s at depth one and 18.900 s with adaptive
  settings. The full GPU workflow took 93.723 s versus 123.357 s on CPU.
  Both included the same CPU source check.
- Checked locally with scheduler, pressure, integrity, OpenCL and PowerShell
  harnesses including simulated WIM and ISO runs. V7.9 full Windows build,
  real WIM timings and boot tests remain pending.

## V7.8 — Experimental Windows preview

- Dispatch independent size-grouped resources to multiple OpenCL queues
  sharing one program. Check each result against its resource digest as
  soon as the caller retires it. Track sequence inversions, peak depth
  and CPU work taken from the unsubmitted queue.
- Adapt depth from one to a default ceiling of four, optionally eight.
  Pace the group together and release excess buffers after draining.
  Supplement PDH with sustained NVIDIA saturation readings via NVML.
- Keep CPU verification as the default. Cache strong verified CPU probe
  wins for up to a day in Test-RealWim. Use -NoProfileCache to recalibrate.
- Add optional -PipelineIntegrity for concurrent independent table jobs
  with ordered output, including cleanup on cancellation and read failure.
- Enable GPU ranking and parsing with Windows --gpu. Add -GpuPreset to
  the benchmark. Retain the separate advanced switches, CPU-only mode
  and V7.7 PerfMon registration.
- V7.7 patched-image reference medians were 77.950 s CPU export and
  51.610 s GPU export. All three automatic runs selected CPU verification.
  V7.8 real WIM and RTX measurements are pending.

## V7.7 — Experimental Windows preview

- Overlap one OpenCL verification batch with independent CPU streams.
  Adapt CPU group size to measured times and keep file access and progress
  on the caller. Preserve full CPU cross-checks and fail on digest mismatch.
- Add -AutoVerify and --gpu-verify-auto for matched CPU/GPU timing and
  automatic CPU selection. Keep GPU verification opt-in.
- Pace GPU verification independently of compression and CPU tuning.
  Sample PDH and memory pressure between batches. Require consecutive
  high readings before throttling and apply a bounded recovery ramp.
- Add seven-bit Huffman prefix tables and smaller private symbol arrays.
  Allow opt-in 512 KiB and 1 MiB streams with the same batch memory budget.
- Add OpenCL event timings, selection diagnostics, NVIDIA verification
  sampling, and a separate wimlib GPU Verification PerfMon category.
  Run WimPerfMon.ps1 -Install again to publish counters.
- Default Test-RealWim.ps1 to four integrity workers and correct warnings
  for CPU-only adaptive runs. Keep native library defaults unchanged.
- Local checks include an Intel OpenCL smoke test, Windows digest
  comparisons, synthetic scheduler and pressure tests, and mocked
  PowerShell routing. Full MSYS2 build and real RTX WIM timings pending.

## V7.6 — Experimental Windows preview

- Add an opt-in OpenCL verification pass for whole non-solid 32 KiB LZX
  resources up to 256 KiB. Keep decoded bytes on the GPU through E8
  translation and SHA-1 calculation. Return status and digests to the host.
  Preserve CPU handling of unsupported resources and fail on hash mismatch.
- Add a cross-check mode that also runs the original CPU stream verifier,
  requires GPU coverage and reports GPU bytes, transfers and retry counts.
- Optionally hash independent WIM integrity-table regions with 2–4 CPU
  workers for creation and verification. Retain single-thread defaults.
- Add Windows imagex flags --gpu, --cpu-only, --adaptive-workers,
  --gpu-verify and --gpu-crosscheck. Enable CPU-only worker adaptation
  without a GPU dispatch queue. Keep the V7.5 acceleration options.
- Report source verification, output verification, integrity timing and
  estimated full WIM workflow time in Test-RealWim.ps1. Existing PerfMon
  registration remains valid. CU installation and cleanup are unchanged.
- Local checks included small Intel OpenCL decoder and independent Windows
  digest comparisons, malformed input, scheduler simulations, CPU controller
  startup and PowerShell mock routing. Full CLANG64 build, NVIDIA execution,
  real WIM compatibility and performance remain unvalidated.

## V7.5 — Experimental Windows preview

- Give each dispatcher one to four independent result slots. Keep the
  preprocessed data and matches alive until the last CPU borrower finishes.
  Allocate extra slots on demand, bound memory and retire unused slots under
  pressure. Keep one slot per lane as the comparison default.
- Add runtime-gated AVX2 LZX edge pricing with SSE2 and scalar tails.
  Vectorize packed offset unpacking on x64 and skip unnecessary extensions.
  Add opt-in OpenCL distance ranking and expose partial parsing in real-WIM
  tests. These heuristics may change compression ratio.
- Reuse decoder work within each eligible resource. Support up to 16 decoders
  and batches of 128 or 256 chunks. Optionally overlap read-ahead, decoding
  and ordered verification. Add a separate adaptive verification controller.
- Probe one more parser near the CPU threshold after sustained headroom.
  Detect external CPU load, defer rejected counts and track buffer depth
  separately. Version the verified tuning cache.
- Keep the original PerfMon category and add 14 counters under wimlib GPU
  Pipeline. Extend the synthetic probe and add Buffers and Adaptive views.
- Local checks covered controller decisions, simulated dispatch and fallback,
  decoder team reuse, ordered delivery and simulated failures, AVX2 arithmetic, small Intel OpenCL comparisons and
  Windows PowerShell 5.1 mock phase routing. The complete CLANG64 build,
  real-WIM integrity and timing, RTX tests and live PerfMon registration
  remain to be validated on the benchmark machine.

## V7.4 — Experimental Windows preview

- Fix Show-WimPerfMon.ps1 scaling on Windows PowerShell 5.1 using the
  native ICounterItem interface. Check the applied scale and keep the
  graph open if scaling fails. Tested all three views with built-in
  Windows counters. Target-machine wimlib counter display remains to test.
- Keep a single PerfMon instance across benchmark phases and iterations.
  The stable category "wimlib GPU" contains 37 counters and needs a one-time
  installation. V7.3 can coexist. Test-WimPerfMon.ps1 probes write and
  readback, and Show-WimPerfMon.ps1 provides three System Monitor views.
- Sample CPU, GPU, memory, process and disk activity independently of the
  adaptive controller during V7.4 source checks, CPU and GPU exports,
  verification and info. Use -LiveMetrics for Live.csv alone or
  -PublishCounters to publish as well. Count compression, decompression,
  verification, worker activity, transfers, queues and waits. Distinguish
  eligible CPU fallback from CPU-only chunks and GPU-assisted work.
- Restore verified worker and batch history in proportion to idle headroom,
  reuse measured CPU cost per worker and delay repeat probes after a full
  restore. Preserve sustained pressure checks. Version the cache separately.
- Skip unnecessary OpenCL Compact ranking. Optional -PackOffsets packs
  Short Compact results into 15 bits per offset. Add -PrefetchParser and
  -PrioritizeOutput, plus -PruneRuns in the real-image harness.
- Add -VerifyOnly, -DecodeBatch and -VerifyBatch. Parallel LZX groups can
  use 8 to 64 full chunks while retaining ordered consumption, serial tails
  and all existing verification checks. Report stream verification timings.
- Local checks include Windows policy, scheduler and decoder harnesses,
  Windows PowerShell 5.1 mock launches and a two-chunk Intel Iris Xe OpenCL
  comparison (identical offsets, 131072 vs 122880 download bytes). Full
  CLANG64 build, installed counter readback, GUI and real WIM performance
  on the target RTX system remain to be validated.

## V7.3 — Experimental Windows preview

- Start cold GPU dispatch at 64 chunks within the configured work and
  batch limits. The worker and dispatch controllers can ramp together
  during startup. Sustained pressure checks remain active every second.
- Measure baseline CPU from three short native samples for multi-worker
  pipelines. Account for ongoing waits across sampling boundaries, with
  parked workers excluded from idle time and active capacity.
- After startup, isolate probes, skip one settling sample, and compare
  five-sample medians. Require two losing windows for a 60-second retry
  restriction on a rejected worker or batch target. Inconclusive results
  restore the incumbent without that restriction.
- Keep up to eight verified worker and batch combinations per profile.
  Warm runs with headroom start at 90% of the preferred worker count.
  Added warmRequest, history, trial, settling and priorBatch telemetry.
- Require repeats in at least three quarters of a chunk for automatic
  Tile selection. This experimental rule only affects the Adaptive layout.
- Added optional Test-RealWim -PublishCounters and separate registration
  and removal through WimPerfMon.ps1. No automatic registration.
- Local policy, wait accounting, queue, host validation, monitor, reporting
  and mocked launch tests passed. Full CLANG64 build, live counter
  publication and GPU benchmark validation remain outstanding.

## V7.2 — Windows OpenCL measurements

On the patched Server 2019 image, 20 workers and Short Compact took
64.858, 58.453 and 58.492 s with fixed batches of 32, 64 and 128 respectively
(one run each). Fixed 18 workers at 64 had a median of 60.078 s. Three
cache-enabled Balanced runs had a median of 61.266 s. All of those exports
verified with a 27.57 MiB gap to CPU. PDH GPU telemetry was observed.

## V7.2 — Experimental Windows preview

- Added predictive CPU worker scaling using baseline load, observed cost
  per worker and available headroom. Added MaxWorkerStep, RampPercent
  and a Throughput profile that keeps Short Compact.
- Separate CPU, dispatch, decoder and memory decisions, cooldowns and
  targeted rollback. Sample pressure every second and space performance
  probes at 2, 10 and 15 seconds as the export progresses.
- Track idle, ordered wait, transfer and decoder time. Adapt active GPU
  batch size below the requested ceiling and reclaim idle resources.
- Improved PerfMon wildcard sizing, adapter matching and error diagnostics.
  Added optional NVIDIA driver telemetry fallback when a unique device
  matches. OpenCL remains the default. CUDA work and custom PerfMon
  publication are deferred.
- Separate main and secondary pipeline samples in summaries and tuning
  history. Added Adaptive-Pipelines.csv and per-controller decisions.
  Verified hardware profiles include batch and worker settings and expire
  after 30 days. Both ISO entry points share the new controls.
- Stop sampling chunks once the layout decision is certain. Limit alternate
  match searches to longer hits with materially shorter offsets.
- Added synthetic counter, scheduling and PowerShell regression checks.
  Replayed V7.1 telemetry. Real GPU speed and output size remain untested.

## V7.1 — Windows OpenCL preview

- The patched WIM Cold Compact export took 63.743 s and Adaptive took
  64.532 s in single runs. Both main pipelines finished with 18 workers.
  The old Compact summary included two secondary single-worker jobs.
  NVIDIA recorded 18.02% and 20.78% average utilization while native
  GPU readings were unavailable.

- Fixed the MSYS2 static-only build by defining DXGI interface IDs from
  the SDK headers. Refresh stale linker settings on rebuild and report a
  missing libwim DLL before packaging.
- Fixed the MSYS2 CLANG64 build error in the PerfMon adapter lookup.
  Use the explicitly sized Windows formatter for the GPU LUID token.

- Added an opt-in Windows controller with Balanced, Background, Speed and
  Quality profiles. Manual runs retain fixed settings. Sample existing
  PerfMon counters through PDH and supplement them with DXGI memory budgets.
  Custom PerfMon counter publication is deferred until scaling is validated.
- Ramp up over an eight-second trial period. Require consecutive high readings
  from the same resource for throttling. Include memory reserves, emergency
  thresholds, recovery hysteresis, cooldown and throughput rollback.
- Adjust active parser workers, GPU dispatch lanes, batch target, host buffer
  pool and decoder concurrency. Retire buffers only after borrowers finish.
  Retry smaller initial host pools on allocation failure in adaptive mode.
- Add optional mixed Compact and Tile chunks with selective alternative
  matches, 64/128/256-byte tiles, and separate decode and verify lane counts.
  Rebuild the optional CUDA plugin for the changed kernel interface.
- Share tuning controls across the benchmark and ISO scripts, save sample and
  decision CSVs, and cache worker counts from verified runs by configuration.
- Added policy, live monitor and host-side layout tests. Real export speed,
  compression ratio, GPU-specific readings and Windows Setup remain unverified.

## V7 — OpenCL preview

On the patched WIM at 16 threads with parallel decode, three-run medians
were 89.197 s CPU, 70.642 s V6 Short, 63.027 s V7 Short Compact and
66.611 s V7 Paired Compact. The V7 outputs were 27.570 and 19.754 MiB
larger than CPU respectively. The 20-thread Short Compact result of 59.016 s
was a single run. Native CUDA performance remains unmeasured.

- Replaced the fixed 5070 Ti device filter with OpenCL capability checks
  and automatic ranking. Added a measured device comparison, explicit
  device selection and an optional Windows CUDA plugin built from shared kernels.
- Added Compact offset-only transfer for Short, Legacy and Paired. Recover
  match lengths on the host from validated data. Added Tile for Short,
  with GPU selection and up to 42 nonoverlapping starts per 128 bytes.
  The host still decides LZX repeat offsets and emits the bitstream.
- Added optional bounded CPU parser search and four-lane Windows decoding
  of full groups of 16 independent 32 KiB LZX chunks.
- Added a V6 Short reference, per-backend export and verification timings,
  transfer counters, ISO integration and an isolated single-index recapture test.
- These results cover one OpenCL machine and image. Windows deployment remains unverified.

## V6 — Compression quality and real media

- Added Short two-byte CPU matches, Paired alternate offsets and the Legacy
  option. Added a SIMD parser experiment, scalar comparison, optional
  asynchronous read-ahead, export I/O timing and NVIDIA telemetry.
- Fixed the real-WIM runner's executable selection on Windows PowerShell.
  Added optional wimlib index export, recompression and verification to
  the companion ISO scripts. DISM continued to handle package servicing.
- Patched Server 2019 WIM, i9-12900K and RTX 5070 Ti, 12 threads, batch 64,
  three buffers, queue depth 8, work size 4. All nine exports verified.
  These are medians from the supplied three-run comparison.

| Mode | Seconds | MiB | Extra MiB over CPU |
| --- | ---: | ---: | ---: |
| CPU | 104.3784 | 7606.84 | 0 |
| Short | 75.5573 | 7634.41 | 27.570 |
| Paired | 81.5215 | 7626.59 | 19.754 |

## V5 — Shared dispatcher pipeline

- Decoupled GPU submission from CPU parsing using shared dispatch queues,
  reference-counted batches and ordered completion. Added queue, idle,
  parse, cache, encoding and transfer statistics.
- Added synthetic in-memory round trips, experimental tile parsing and
  run pruning, and verified exports of real WIMs with rotating test order.
- Original unpatched WIM median fell from 58.690 to 37.054 seconds with
  approximately 41.13 MiB additional output.

## V4 — Match selection and profiling

- Introduced selective validation, optional exhaustive checking, mapped
  host staging and sparse result transfers with dense overflow handling.
- Compared scored candidates and longest matches. Expanded repeated
  synthetic comparisons and CPU-relative size and throughput reports.

## V3 — GPU link construction

- Moved predecessor construction to OpenCL and added a CPU reference check.
  Instrumented upload, predecessor generation, search, download, preparation,
  validation and waiting. Distinguished GPU chunk coverage from utilization.

## V2.1 — Diagnostics

- Added per-worker CPU fallback reporting, OpenCL operation names and error
  codes. Continued comparisons after hybrid runs. No dedicated hardware
  benchmark was reported for this interim version.

## V2 — Batching

- Batched 32 KiB chunks, overlapped transfers using asynchronous queues
  and added comparison against the original GPU executable. Made the
  benchmark child process interruptible from PowerShell.
- The 4 GiB eight-thread synthetic run reached 304.74 MiB/s at batch 64.
  CPU results varied substantially between runs.

## V1 — First Windows prototype

- Added opt-in GPU-assisted LZX match search with CPU parsing and encoding,
  a Windows MSYS2 build launcher, GPU diagnostics and synthetic captures
  checked with verify, apply and SHA-256.
- Added thread sweeps and reusable deterministic input with a cached digest.
  A 4 GiB four-thread run measured 136.68 MiB/s GPU versus 294.09 MiB/s CPU.
  At 48 threads some workers failed initialization, motivating hybrid reporting.
