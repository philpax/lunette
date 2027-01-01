# Build and development

## Building

A recursive checkout is required for LÖVR and its nested dependencies. The development shell supplies Rust, nightly rustfmt, cargo-nextest, a C/C++ toolchain, CMake, Ninja, bindgen/libclang, StyLua, Python, patchelf, and native Vulkan, Wayland, PipeWire, D-Bus, XKB, and OpenXR libraries. [The Makefile](../../Makefile) owns build, installation, and check commands.

```sh
git submodule update --init --recursive
nix develop
make check-clippy
```

Iterate in debug; use release for packaging or measurements. Bare Cargo commands select the main crate, not every workspace member.

LÖVR builds as `liblovr.so` with Luau and checker support. mlua resolves the Lua API from that library rather than linking another interpreter. The binary and library need separate rpaths for transitive shared dependencies. Static LÖVR would still need shared third-party libraries and would not eliminate packaging work. `crates/lunette-lovr/build.rs` owns CMake options, build-input watches, and bindgen setup. LÖVR builds once per target and profile in a directory beside the build script's runs, which test and clippy builds share; clippy's wrapper would otherwise give it a second build. The build uses Ninja when it is on the `PATH`, and glslang builds at `-O1` in debug, because its generated parser is the slowest source in the build.

### Windows

The Windows development build uses Rust's `x86_64-pc-windows-gnullvm` target, LLVM-MinGW, CMake, Ninja, and libclang. The executable needs the built LÖVR and MSDFgen DLLs, the staged LÖVR runtime dependencies, and the LLVM-MinGW runtime DLLs. For SteamVR, keep `lovr-openvr` beside the LÖVR DLL under a directory writable only by the installing user or administrators. LÖVR validates that location before it hands action manifests to SteamVR.

The executable looks for `lua` beside it and loads `%LOCALAPPDATA%\Lunette\config` or the adjacent `config` directory. A source-tree run can set `LUNETTE_STDLIB_PATH` to the repository's `lua` directory and pass `--config-path etc/xdg/lunette`. For coexistence testing, set `t.headset.backend = 'openvr'` and `t.headset.overlay = true` in the test configuration, and use [the Windows window selector](../users/desktop-configuration.md#windows-monitors-and-workspaces).

To assemble a portable Windows x64 ZIP, build `lunette.exe`, `lunctl.exe`, and `lunette-generate-definitions.exe` in the same target profile. Run [the PowerShell packaging script](../../etc/windows/package.ps1) with PowerShell 7. `-BinaryDirectory` names the profile directory, `-LovrDirectory` names the corresponding CMake output with the staged DLLs and OpenVR actions, and `-LlvmMingwDirectory` names the toolchain root. `-OutputZip` selects the destination. The ZIP includes the shipped Lua runtime and configuration. The script prints its SHA-256. Extract under the current user's LocalAppData before testing OpenVR.

Windows CI builds the x64 host, runs the Windows capture and Lua tests, and attaches the portable ZIP to the workflow run after checking the extracted executable and configuration. VR compositor and interactive capture tests require a desktop and headset session.

Set `LOVR_OPENVR_INPUT_TRACE=1` for a test launch to record the active controller types, available pose and input actions, observed trigger presses and thumbstick travel, and missing head or eye frames. Leave SteamVR's dashboard closed while exercising Lunette input. Virtual Desktop's tracked-hand profile binds index pinch to trigger and hand grip to grab. Test thumbstick scrolling with a physical controller.

## Nix

The flake provides a development shell, not a package output. Flake sources need `submodules=1` to include vendored trees. direnv preserves the caller's `SHELL`; `nix develop` changes it, and spawned terminals inherit that value.

The shell's variables, such as `LD_LIBRARY_PATH` and `TMPDIR`, are for lunette and not for the applications that it starts. Under direnv, `make run` writes the environment from before the shell loaded to a file in `XDG_RUNTIME_DIR` and names it in `LUNETTE_APPLICATION_ENVIRONMENT`, and applications start from it. `nix develop` does not record that environment, so applications inherit the shell's there. A package that wraps lunette in variables of its own can use the same variable; the file holds the output of `env -0`. `xwayland-satellite` keeps lunette's environment, because the shell can be the only place that has it.

On NixOS, an XR runtime from the system profile loads into the lunette process and uses the shell's glibc. A shell whose glibc is older than the runtime's cannot load it, and the session falls back to the simulator with the dynamic linker's error in the log. Updating the flake's nixpkgs to a revision at least as new as the system's resolves this.

## Module roots

[Alias descriptors](../../crates/lunette/src/aliases.rs) own runtime roots, generated `.luaurc` files, and install artifacts. `@lunette` is native preload; other installed roots are mounted files. Installation copies every file in an installed root except its `tests` directories, so a plugin's assets, such as fonts, install beside its modules without a manifest entry; the explicit install artifacts are files from outside the roots. `@testing` and `dev/` are development-only and must not appear in installed modules. Session startup does not run the checker.

Relative requires follow Luau's file-relative rules. A directory's `init.luau` names the directory module: `./` starts beside that directory, while `@self` starts inside it. The session wrapper resolves names into `package.loaded`, so source reload clears the same cache. Replacing it with Luau's separate require cache would break that agreement.

The [plugin categories](../../lua/lunette-plugins/README.md) organise ownership inside the existing shipped-plugin root. They add no aliases or activation entries. Public imports target leaf entries, their configuration schemas, or declared extensions and libraries. The same boundary applies to relative imports. Entry ids in settings and patches remain unchanged when source paths move. Configurations that import moved modules use the migration mapping in the plugin guide; obsolete paths have no compatibility modules.

Declaration changes belong in native registration or LÖVR metadata/generation. Regenerate and check rather than edit outputs:

```sh
cargo run -p lunette-generate-definitions
make check-definitions check-luau
```

`lunette --dump-config DIR` writes the embedded configuration and a `.luaurc` naming the selected Lua roots by absolute path. Copying the repository `.luaurc` by hand gives aliases that resolve relative to the wrong directory.

## Where things live at runtime

Installation uses `PREFIX`, `SYSCONFDIR`, and `DESTDIR`. Lua roots live under `$PREFIX/share/lunette/lua`, libraries under `$PREFIX/lib/lunette`, and the default configuration under `$SYSCONFDIR/xdg/lunette`. Installation is not transactional; failure can leave a partial tree.

The configuration search starts with `--config-path`, then `LUNETTE_CONFIG_PATH`, XDG user configuration, and the system default. `LUNETTE_STDLIB_PATH` overrides the Lua root. [The local control socket](native/lua-api.md#lunctl) lives under `XDG_RUNTIME_DIR`; saved desktop state uses LÖVR's save directory.

The OpenVR action bundle must be beside the real `liblovr.so` in `lovr-openvr/`. Its ancestry and contents require trusted ownership, no untrusted write permission, and no symlinks. A path under `/tmp` does not qualify. Deleting a staged asset alone does not trigger CMake restaging; installation rejects incomplete bundles.

## The development loop

```sh
make run
make run ARGS="--config-path etc/xdg/lunette"
```

`make run` selects the source Lua roots and `dev/` configuration; the second command selects the shipped configuration. Plain `cargo run` uses installed defaults. The shipped desktop launches no application; development launch behavior stays in `dev/`.

The desktop simulator runs real compositor, client, and input paths without an XR runtime. The [simulator plugin](../../lua/lunette-plugins/input/simulator/README.md) describes its mouse and keyboard controls. The desktop window is a mouse and keyboard source alongside [host input capture](native/host-desktop.md#input-capture), and the frame dispatch tags its events with their source, so the [mouse pointer](../../lua/lunette-plugins/input/mouse-pointer/README.md) and the mouse and keyboard manipulation mechanisms run in the simulator without capture. lunette logs its first free socket from `wayland-20`; `WAYLAND_DISPLAY=<logged-name> <app>` connects an adopted client. [Source reload](native/lua-api.md#reload) is the headset iteration path; hard restart replaces graphics.

Logs use stderr. `lunctl` inspects the running state between frames. Imported-image diagnosis can set `LUNETTE_IMPORT_QUEUE_FAMILY` to `foreign` or `ignored` and `LUNETTE_IMPORT_LAYOUT` to `general` or `undefined`. These override barriers for experiments, not portability guarantees; [validation](native/rendering-validation.md#imported-image-ownership-barriers) records limits.

### Frame traces

The development wrist menu starts, stops, exports, and cancels bounded CPU frame captures without a panel. The [frame tracer](../../dev/plugins/frame-trace/README.md) describes the CSV analyzer, timing alignment, observer overhead, and repeated A/B workflow. It is idle until started and is not installed with the shipped desktop.

### Proactive Luau collection

The host runs proactive Luau GC steps after a completed frame, before promotion and control chunks. Automatic allocation-assisted collection remains enabled with its existing tuning. Explicit steps can start a cycle below the automatic heap threshold, so proactive collection can increase total CPU work and collection frequency while reducing heap residency. The host does not force a full collection or require an unfinished cycle to finish within one frame. [`boot/gc.rs`](../../crates/lunette/src/boot/gc.rs) owns the provisional budget and step cap; the budget is a conservative starting point, not a measured optimum.

`--luau-gc-budget-us 0` disables only proactive steps for an independent comparison. A positive integer sets their elapsed-time budget in microseconds, independently of `--luau-execution`. These are host developer controls, not desktop settings. A step can contain an indivisible atomic phase and exceed the budget. The elapsed cap prevents starting more steps; it cannot cap one step or all automatic GC work.

`RUST_LOG=lunette::gc=trace` reports proactive elapsed time, steps, cycle completion, budget overruns, and per-state cumulative counters. Trace logging adds overhead and is for diagnosis, not uninstrumented timing comparisons. The counters exclude allocation assists and cycles completed elsewhere in the VM.

This boundary precedes the next headset sync and is not guaranteed idle time. Headset work timing ends before it. Comparisons keep the build, scene, execution mode, and allocation fixes constant, change only the GC budget, and measure total frame cadence and missed refresh intervals as well as GC time. A lower headset work metric alone does not establish a frame-time improvement.

## Testing

`make check` is the standing check for a change to lunette. It runs its checks in parallel and prints each one's output when that check finishes. `make check-all` adds `make check-native`, the LÖVR and Luau forks' own tests, for a change to `vendor/` or the Makefile; CI runs those only then, and runs the rest on every change. A change confined to Lua, its documentation, or the examples runs `make check-lua` instead; a change that also touches a graphics fixture or drawing code adds `make check-graphics`. Focused commands support iteration:

| Command | Purpose and prerequisites |
|---|---|
| `make check-format` | Nightly rustfmt and StyLua |
| `make check-lua` | StyLua, the Lua tests, `make check-luau`, and `make check-bindings` |
| `make check-bindings` | The generated [bindings reference](#bindings-reference); runs lunette headless; Python |
| `make check-rust` | Clippy over the test and shipped feature sets, and the workspace tests, which include the two checks below |
| `make check-definitions` | Generated artifacts |
| `make check-luau` | Strict source checks, import boundaries, annotation syntax, and the checker tests |
| `make check-graphics` | Real LÖVR rendering; Vulkan loader and explicit Mesa lavapipe ICD |
| `make check-install` | Actual installation rules; Python, C compiler, and patchelf |
| `make check-benchmarks` | Benchmark smoke runs; the offscreen run needs the same ICD as `make check-graphics` |
| `make check-headset` | Hardware-free native runtime/GPU seams; CMake and vendored glslang |
| `make check-codegen` | Four-component Luau native conformance and focused assembler/allocator/compiler tests; CMake and a C++ compiler |

The test targets run through cargo-nextest, which runs the tests of every test binary in one pool.

Logic tests preserve the separation from LÖVR graphics. Compositor clients use an in-process socket pair rather than binding a host socket. Missing prerequisites fail their selected check rather than silently skipping. Hardware-free checks do not establish live capture, controller bindings, or presentation.

### Lua tests

The Lua integration target runs files directly under module-local `tests/` directories in fresh states. Shared local helpers belong in `tests/support/`; cross-module scaffolding lives in `lua/testing`. The harness uses the real plugin runtime and LÖVR math with a fake native API. Unconsumed plugin failures and teardown failures fail a suite. Test discovery and harness implementation live in `crates/lunette/tests/lua/`. Each file is one test, so the suite takes as long as its slowest file.

```sh
cargo nextest run -p lunette --test lua
```

### Bindings reference

The [bindings reference](../users/bindings/README.md) is generated from the bindings that plugins register with the bindings service. [Bindings](../../lua/lunette-contracts/docs/manipulation.md#bindings) owns the registration guarantees. A change to a binding regenerates the reference in the same change.

```sh
make bindings
make check-bindings
```

`make bindings` runs lunette headless, with no audio, graphics, headset, or window, on the shipped desktop and the shipped `conf.luau` plus the development plugin `dev/plugins/bindings-reference`. The shipped `conf.luau` sets the capture chord, so the reference lists the shipped chord. The plugin reads the registered bindings through the bindings service's inspection and writes one Markdown file per plugin entry and an index into its save directory. It writes the index's list of contexts from the context descriptions that inspection reports, so the list follows the bindings contract. The native bindings, the capture chord and the safe mode bindings, reach the same inspection through the native API under the pseudo-entry ids `native/capture` and `native/safe-mode`, so the reference lists them beside the plugin bindings, each in its own file. The run includes no other development plugin, so the reference lists only shipped bindings. The run has no input devices, so it sees a binding only because every plugin registers its bindings at activation, independent of runtime state such as the first mouse movement, as [Bindings](../../lua/lunette-contracts/docs/manipulation.md#bindings) requires.

The run inherits only `PATH` and `LD_LIBRARY_PATH` from the caller's environment and points `XDG_DATA_HOME` and the other XDG directories at a temporary directory, so it writes nothing to the user's directories, and the reference does not depend on the caller's keyboard layout, locale, or configuration. `make bindings` copies the output beside `docs/users/bindings/` and renames it into place once the copy is complete, so a failed run or copy leaves the checked-in reference unchanged. `make check-bindings` regenerates into a temporary directory and fails on any difference from the checked-in reference, naming the first differing file and line; `make check-lua` and `make check` include it. A reference file written by hand uses the generator's exact format, because any difference fails the check. [`dev/tools/bindings_reference.py`](../../dev/tools/bindings_reference.py) assembles the run's configuration and compares the output, so both targets need Python, and the [plugin's README](../../dev/plugins/bindings-reference/README.md) describes the configuration and the format.

The run fails, naming each plugin instance and its diagnostic, when any plugin instance other than the generator has not activated, so the reference never silently omits a plugin's bindings. A run whose generator never activates, because a plugin it requires failed, fails at the deadline that the [plugin's README](../../dev/plugins/bindings-reference/README.md) describes rather than running until the tool's timeout, and its log names the failed plugin. A shipped plugin therefore activates without the audio, graphics, and headset modules: it reads a module that a headless session lacks only when it draws or updates, or treats the missing module as absent.

### Desktop benchmarks

`make bench-desktop` compares O1 interpretation, O2 interpretation, all-module O2 native compilation, marker-only O2 native compilation, and [tiered compilation](native/tiered-compilation.md#measuring) in release mode. Unsupported builds and CPUs report the reason and run only the interpreter modes. `BENCH_ARGS` passes options to the harness; `make bench-desktop BENCH_ARGS='--help'` lists them. Standard output contains JSON results, and progress uses stderr, so a retained result uses `make --silent bench-desktop > target/desktop-benchmark.json`. `--mode` restricts the run to one execution mode and produces no paired comparisons; `--modes` compares a chosen list.

The workload in `crates/lunette/benches/scene.luau` opens the desktop panels and adopts deterministic client windows. Production plugins run through `lovr.update` and `lovr.draw` with LÖVR math and the native layout engine; windows and tracking use the existing test facilities. A separate geometry workload calls production picking and panel hit testing.

The default renderer records graphics calls in Lua, so draw time includes recording overhead under the selected compiler. `--renderer offscreen` uses real LÖVR textures, passes, and command submission, and requires an explicitly selected Mesa lavapipe ICD, as [the offscreen graphics tests](#offscreen-graphics-tests) do: `nix develop .#graphics -c env -u DISPLAY -u WAYLAND_DISPLAY make --silent bench-desktop BENCH_ARGS='--renderer offscreen'`. `--renderer hardware` renders the same way on the system's own Vulkan driver, which measures a device such as a headset rather than providing a reproducible comparison. Each offscreen sample runs in a fresh child process, because the shared graphics owner retains Rust-side atlas workers that only process exit reclaims. The benchmark opens no window, headset, audio device, or compositor.

The harness reports elapsed time and thread CPU time separately. Update and draw timings exclude input preparation, submission, and graphics waits, which have their own fields. Thread CPU excludes driver worker threads and GPU execution. Neither renderer measures client rendering, compositor texture import, XR waits, or presentation, so the results do not predict headset FPS. Comparisons require the same machine, build, arguments, and system load. Execution order rotates and reverses between rounds.

Scene checks reject missing panels, inactive plugins, and missing client-content draws, and the offscreen renderer validates rendered content through readbacks. The geometry checksum must match across samples. Untimed caller-frame probes check that all-native mode stays native after the first assertion and that the other modes' unmarked benchmark wrappers stay interpreted. An untimed callback checks that production picking runs natively in both native modes. Each sample then reloads source in the same VM through the production shutdown and restart sequence; `--reloads`, `--reload-frames`, and `--reload-warmup` control those samples. Weak-value checks require the retired frame and geometry functions to be collected after each reload.

Marker-only mode prepends `--!native` to the source paths in the harness's `MARKED_MODULES` list without changing the production files. Source-load counts verify that each marked module compiles again exactly once per reload. The output includes the opt-in compiler metrics that [`execution.rs`](../../crates/lunette/src/execution.rs) documents. [LÖVR integration](native/lovr-integration.md#luau-performance) records the measured compile cost and native compilation limits.

`make check-benchmarks` takes one natively compiled sample on the recorded renderer and one profiled, interpreted sample offscreen, and runs the graph snapshot and layout compute benchmarks, with short runs and no performance threshold. `make check-all` and CI sample every supported mode and compare their results; `BENCHMARK_MODES` selects others, and a CPU without native code generation needs `BENCHMARK_MODES=o2-interpreter`. A smoke sample reloads once.

#### Callback profiling

`--profile-output PATH --mode MODE --rounds 1` collects update and draw stacks after warmup, excluding setup, submission, waits, the geometry workload, and reloads. Profile output is instrumented and is not a timing comparison. The default profiler samples the owning thread's CPU clock and reads Luau stacks at VM safepoints, so long C calls and native code without safepoints can defer or prevent capture; stack percentages describe delivered samples, not all callback CPU.

For native stacks, `perf record -e cpu-clock:u --no-inherit --delay=-1 --control=fifo:CONTROL,ACK` starts disabled, and `--profile-perf-control CONTROL --profile-perf-ack ACK --profile-native-only` makes the benchmark enable sampling around each update and draw callback without installing the Luau sampler. Native modes retain `/tmp/perf-PID.map` for JIT symbol names; the map does not supply JIT unwind information. `CARGO_PROFILE_BENCH_DEBUG=1 cargo bench -p lunette --bench desktop --no-run` retains Rust debug information.

### Graph snapshot benchmark

`cargo bench -p lunette --bench graph_snapshot` measures complete native graph snapshots, including their allocation and destruction, on deterministic fixtures from empty graphs to 768 instances. The 48-instance point matches the static desktop entry count. It reports elapsed and thread CPU time as JSON and does not measure Lua conversion or desktop frame time.

### Layout compute benchmark

`cargo bench -p lunette-ui --bench layout_compute` measures complete public `Tree::compute` calls on chain, broad, and balanced trees with fixed leaves and no system fonts. The cached case reuses warmed layouts; the dirty cases apply one root position or size change before each computation. `--nodes`, `--shape`, `--case`, `--iterations`, and `--warmup` select workloads. The JSON report includes elapsed and thread CPU time and a validated geometry checksum. The benchmark measures native layout computation, not desktop frame time.

### Plugin dependency checks

`make check-luau` checks resolved production imports, including examples and development plugins, against public module boundaries. It reads the strict check's dependency graph, using the vendored Luau parser and Navigator. The Lua and graphics suites exercise test imports; the installed-root trial loads every installed module without development roots.

Workspace tests run the boundary check through `make check-test` and CI. Dynamic loader use, test resolution contexts, import cycles, and Markdown validation are outside its scope; it is not a sandbox.

### Offscreen graphics tests

The graphics target uses production LÖVR graphics without a window, headset, audio, filesystem, or compositor. Fixtures live under `crates/lunette/tests/graphics/fixtures/`. LÖVR modules are process-global, so a process runs its fixtures one at a time; `make check-graphics` runs them through cargo-nextest, which gives each fixture a process. Teardown must close Lua and release reachable GPU userdata before destroying native graphics.

The caller selects lavapipe explicitly; absent or hardware ICDs fail. The Nix software-driver shell sets the selection:

```sh
nix develop .#graphics -c env -u DISPLAY -u WAYLAND_DISPLAY make check-graphics
nix develop .#graphics -c env -u DISPLAY -u WAYLAND_DISPLAY make check
```

On Debian or Ubuntu, `mesa-vulkan-drivers` supplies lavapipe. `VK_DRIVER_FILES` names its ICD JSON; older loaders accept `VK_ICD_FILENAMES`.

Readbacks need submission and polling. A headset image read in update precedes that frame's draw and can be empty. Capture submitted output rather than treating an early read as presentation evidence.

The UI fixtures write PNG snapshots of the host's rendering and of every widget gallery page, in both theme modes, to `target/tmp/ui-snapshots/`. The snapshots are for review; the fixtures assert only that each page draws without a reported error and that sampled pixels have the expected colours.

### Native headset tests

`make check-headset` injects runtime and GPU operations. It validates native failure handling and ownership without SteamVR or hardware. It cannot establish bindings or visual correctness.

`make check-headset-runtime OPENVR_SCENE_PID=<pid>` is opt-in and requires SteamVR, a headset, and an already-running scene application. It checks overlay coexistence without launching or killing that application or changing runtime settings.

The manual diagnostic selects OpenVR explicitly and rejects simulator fallback:

```sh
cargo build -p lunette --bin lunette
timeout --signal=TERM --kill-after=5s 75s ./target/debug/lunette --config-path crates/lunette/tests/fixtures/openvr-diagnostic/lunette
```

Use a trusted build path. The fixture owns its phases; the operator checks stereo registration, orientation, alpha, text, motion, game visibility, and cleanup. A completed diagnostic does not close controller, coexistence, or visual acceptance. For OpenXR fixtures that change `XDG_CONFIG_HOME`, set `XR_RUNTIME_JSON` explicitly or the loader may lose the active-runtime file. Validation layers are an additional prerequisite.

## Known gaps

Live acceptance requirements remain in [audio](native/audio.md#acceptance), [input](native/input.md#known-gaps), [host desktop](native/host-desktop.md#known-gaps), and [rendering validation](native/rendering-validation.md). WebXR builds are unvalidated. Graphics-only fixtures do not run a compositor session with connected clients.
