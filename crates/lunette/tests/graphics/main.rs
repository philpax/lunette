//! Linux-only: renders offscreen fixtures through real LÖVR and software Vulkan.
//! LÖVR's modules are process-global, so the trials of one process run one at a time. cargo
//! nextest runs each trial in a process of its own, which lets the fixtures run in parallel.

mod owner;
#[path = "../lua/run.rs"]
mod run;
// The shared module also constructs logic-only states; graphics owns its interpreter instead.
#[expect(dead_code, reason = "state::new is for the ordinary Lua runner")]
#[path = "../lua/state.rs"]
mod state;

use std::{env, fs, path::Path, process::ExitCode};

use libtest_mimic::{Arguments, Failed, Trial};
use lunette_lovr::raw;

use crate::{owner::Owner, state::Roots};

/// The fixtures, each run as a trial on a fresh state. `pixels` runs after the failure fixtures
/// in the harness trial.
const FIXTURES: [&str; 22] = [
    "multiview-overlay-copy",
    "aurora-baseline",
    "aurora-bands",
    "aurora-onset-hue-bass",
    "aurora-onset-hue-mid",
    "aurora-onset-hue-treble",
    "aurora-transparency",
    "aurora-reload",
    "aurora-reduced",
    "shader-specialization",
    "ui-host",
    "ui-uploads",
    "buffer-data",
    "ui-gallery",
    "virtual-keyboard",
    "backdrop-views",
    "backdrop-layout",
    "handles-frame",
    "gizmo",
    "chords-readout",
    "cursor-image",
    "workspace-cube",
];

fn main() -> ExitCode {
    let mut arguments = Arguments::from_args();
    arguments.test_threads = Some(1);
    let roots = Roots::of_repository(
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .canonicalize()
            .unwrap_or_else(|_| Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")),
    );
    let driver = software_driver();
    let mut trials = vec![trial("harness-failure-propagation", &driver, {
        let roots = roots.clone();
        move || graphics_harness_failure_propagation(&roots)
    })];
    trials.extend(FIXTURES.into_iter().map(|module| {
        let roots = roots.clone();
        trial(module, &driver, move || fixture(&roots, module))
    }));
    libtest_mimic::run(&arguments, trials).exit_code()
}

/// A trial that fails without rendering when no software driver is selected.
fn trial(
    name: &str,
    driver: &Result<(), String>,
    run: impl FnOnce() -> Result<(), String> + Send + 'static,
) -> Trial {
    let driver = driver.clone();
    Trial::test(name, move || {
        driver.and_then(|()| run()).map_err(Failed::from)
    })
}

/// Whether the caller selected the Mesa lavapipe ICD, which the fixtures' pixels assume.
fn software_driver() -> Result<(), String> {
    let paths = env::var_os("VK_DRIVER_FILES")
        .or_else(|| env::var_os("VK_ICD_FILENAMES"))
        .ok_or_else(|| {
            "graphics: set VK_DRIVER_FILES to Mesa's lvp ICD JSON; no driver is selected".to_owned()
        })?;
    for path in env::split_paths(&paths) {
        let source = fs::read_to_string(&path)
            .map_err(|error| format!("graphics: ICD {}: {error}", path.display()))?;
        if !source.contains("libvulkan_lvp") {
            return Err(format!(
                "graphics: ICD {} is not the Mesa lavapipe software driver",
                path.display()
            ));
        }
    }
    if paths.is_empty() {
        return Err("graphics: the software ICD selection is empty".to_owned());
    }
    Ok(())
}

/// Runs one fixture on a fresh state, after checking that the state opened no window and loaded
/// no XR or host-device module.
fn fixture(roots: &Roots, module: &str) -> Result<(), String> {
    let owner = Owner::new()?;
    let outcome = owner
        .configure(roots)
        .and_then(|()| owner.initialize())
        .map_err(|error| format!("graphics: initializing {module}: {error}"))
        .and_then(|()| {
            has_no_xr_or_window(&owner).map_err(|error| format!("graphics: {module}: {error}"))
        })
        .and_then(|()| run::module(owner.lua(), module));
    owner.finish(outcome)
}

fn has_no_xr_or_window(owner: &Owner) -> Result<(), String> {
    owner
        .lua()
        .load(
            "assert(lovr.graphics.isInitialized(), 'graphics is not initialized') \
             assert(lovr.audio == nil and lovr.headset == nil and lovr.filesystem == nil \
             and lovr.system == nil, 'a host-device module is loaded') \
             assert(package.loaded['lovr.headset'] == nil, 'headset is cached') \
             local device = lovr.graphics.getDevice() \
             assert(device.name:lower():find('llvmpipe'), 'the GPU is not lavapipe')",
        )
        .exec()
        .map_err(|error| error.to_string())?;
    // SAFETY: the platform is initialized. LÖVR's session generation accessor returns zero until
    // an XR session has been created.
    if unsafe { raw::os_window_is_open() } {
        Err("a window is open".to_owned())
    } else if unsafe { raw::lovrHeadsetGetSessionGeneration() } != 0 {
        Err("an XR session exists".to_owned())
    } else {
        Ok(())
    }
}

fn graphics_harness_failure_propagation(roots: &Roots) -> Result<(), String> {
    // A setup error before graphics initialization must close the math finalizer too.
    let owner = Owner::new()?;
    let partial = owner
        .configure(roots)
        .and_then(|()| owner.lua().load("error('partial setup failure')").exec())
        .map_err(|error| error.to_string());
    require_failure(owner.finish(partial), "partial setup failure")?;

    // Each failure runs on the state the one before it left behind, so a failure that corrupted
    // the process-global state would change the next marker. The last one is followed by a fresh
    // state that must compile, submit, and read pixels.
    for (module, marker) in [
        ("failure-assertion", "deliberate pixel assertion failure"),
        ("failure-shader", "deliberate_invalid_shader"),
        ("failure-load", "deliberate module load failure"),
    ] {
        require_failure(fixture(roots, module), marker)?;
    }
    fixture(roots, "pixels")
}

fn require_failure(result: Result<(), String>, marker: &str) -> Result<(), String> {
    match result {
        Err(error) if error.contains(marker) && !error.contains("graphics: closing the state:") => {
            Ok(())
        }
        Err(error) => Err(format!(
            "graphics_harness_failure_propagation: missing '{marker}' in {error}"
        )),
        Ok(()) => Err(format!(
            "graphics_harness_failure_propagation: '{marker}' incorrectly passed"
        )),
    }
}
