//! Builds LÖVR as a shared library, links it dynamically, and
//! generates its FFI bindings.
//!
//! LÖVR exports no CMake interface, so the bindgen pass mirrors its private
//! definitions and include directories from `vendor/lovr/CMakeLists.txt`.

use std::{
    env,
    error::Error,
    ffi::{OsStr, OsString},
    fmt,
    fs::{self, File},
    io,
    path::{Path, PathBuf},
    process::{Command, ExitCode},
    time::SystemTime,
};

/// The LÖVR compile definitions that apply in the default configuration,
/// mirroring `vendor/lovr/CMakeLists.txt`.
const LOVR_DEFINES: [&str; 3] = ["-DLOVR_VK", "-DLOVR_USE_GLSLANG", "-DLOVR_USE_GLFW"];

/// The private include directories of the `lovr` target, relative to
/// `vendor/lovr`.
const LOVR_INCLUDE_DIRS: [&str; 4] = [
    "src",
    "src/modules",
    "etc",
    // Under `LOVR_USE_LUAU` the Luau headers are on no include path bindgen
    // uses, so the VM include directory is added here.
    "deps/luau/VM/include",
];

fn main() -> ExitCode {
    match build() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            // `cargo::error=` carries a single line, so the chain is flattened
            // onto one.
            let mut chain = vec![error.to_string()];
            let mut cause: Option<&dyn Error> = error.source();
            while let Some(current) = cause {
                chain.push(current.to_string());
                cause = current.source();
            }
            println!("cargo::error={}", chain.join(": ").replace('\n', "; "));
            ExitCode::FAILURE
        }
    }
}

fn build() -> Result<(), BuildError> {
    // A build script is the exception to the rule that a library never reads
    // the environment: Cargo and the devshell pass their inputs through no
    // other channel.
    let manifest_dir = PathBuf::from(required_var("CARGO_MANIFEST_DIR")?);
    let out_dir = PathBuf::from(required_var("OUT_DIR")?);
    let windows = env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows");
    let lovr_source = manifest_dir.join("../../vendor/lovr");
    // CMake does not accept the verbatim drive paths produced by canonicalize on Windows.
    let lovr_dir = if windows {
        lovr_source
    } else {
        canonicalize(&lovr_source)?
    };

    watch_lovr_sources(&lovr_dir)?;

    let shim = manifest_dir.join("src/analyze.cpp");
    println!("cargo::rerun-if-changed={}", shim.display());
    println!("cargo::rerun-if-changed=src/analyze_navigation.h");
    let glslang_flags = manifest_dir.join("cmake/glslang.cmake");
    println!("cargo::rerun-if-changed={}", glslang_flags.display());

    println!("cargo::rerun-if-env-changed=CMAKE_GENERATOR");
    let generator = generator();
    let build_dir = shared_build_dir(&out_dir, generator.as_deref())?;
    // Held until the build script exits, so a second build script waits for
    // the first to finish with the directory.
    let _lock = lock_build_dir(&build_dir)?;
    let lovr = Lovr {
        source: &lovr_dir,
        shim: &shim,
        glslang_flags: &glslang_flags,
        build_dir: &build_dir,
        generator: generator.as_deref(),
        windows,
    };
    let cmake_out = build_lovr(&lovr)?;
    let lovr_build = find_lovr_build(&cmake_out, windows)?;
    if !windows {
        // The shim's Luau references require its link directives before liblovr.so.
        build_analyze_shim(&lovr_dir, &shim);
    }
    emit_link_directives(&lovr_build, windows);
    stage_boot_lua(&lovr_dir, &out_dir)?;
    generate_bindings(&manifest_dir, &lovr_dir, &out_dir, windows)
}

/// Declares the LÖVR files whose contents govern the cmake build.
///
/// `vendor/lovr` is outside the package directory, so without these a patch to
/// LÖVR does not rerun the build. Files are named one by one because cmake
/// writes generated headers into `src`, and watching the directory would rerun
/// the build for ever.
fn watch_lovr_sources(lovr_dir: &Path) -> Result<(), BuildError> {
    println!(
        "cargo::rerun-if-changed={}",
        lovr_dir.join("CMakeLists.txt").display()
    );

    println!(
        "cargo::rerun-if-changed={}",
        lovr_dir.join("etc/boot.lua").display()
    );
    for directory in ["src", "etc/openvr", "etc/shaders"] {
        walk_files(&lovr_dir.join(directory), &mut |path| {
            if !is_generated_header(path) {
                println!("cargo::rerun-if-changed={}", path.display());
            }
        })?;
    }
    for file in [
        "deps/jolt/Build/CMakeLists.txt",
        "deps/joltc/CMakeLists.txt",
        "deps/luau/CMakeLists.txt",
        "deps/luau/Sources.cmake",
    ] {
        println!("cargo::rerun-if-changed={}", lovr_dir.join(file).display());
    }
    for directory in [
        "deps/openvr/src",
        "deps/openvr/headers",
        "deps/monado",
        "deps/luau/Analysis",
        "deps/luau/Ast",
        "deps/luau/Bytecode",
        "deps/luau/CodeGen",
        "deps/luau/Common",
        "deps/luau/Compiler",
        "deps/luau/Config",
        "deps/luau/Inliner",
        "deps/luau/Require",
        "deps/luau/VM",
        "deps/luau/extern",
    ] {
        let directory = lovr_dir.join(directory);
        if !directory
            .try_exists()
            .map_err(|cause| BuildError::ReadDirectory {
                path: directory.clone(),
                cause,
            })?
        {
            println!("cargo::rerun-if-changed={}", directory.display());
            continue;
        }
        walk_files(&directory, &mut |path| {
            println!("cargo::rerun-if-changed={}", path.display());
        })?;
    }
    Ok(())
}

/// Whether a path matches the `*.*.h` pattern cmake generates headers under.
fn is_generated_header(path: &Path) -> bool {
    path.extension().is_some_and(|extension| extension == "h")
        && Path::new(path.file_stem().unwrap_or_default())
            .extension()
            .is_some()
}

/// The directory LÖVR builds in, shared by every build script run with the
/// same target, profile, and CMake generator.
///
/// Clippy builds the workspace through `RUSTC_WORKSPACE_WRAPPER`, which gives
/// this build script a separate `OUT_DIR` from a test build's. A build in
/// `OUT_DIR` would therefore compile LÖVR once for each. The directory sits two
/// levels above `OUT_DIR`, beside the build script's other runs, in both of
/// Cargo's build directory layouts. Its name is a hash of the configuration,
/// because Windows limits the length of the object paths below it.
fn shared_build_dir(out_dir: &Path, generator: Option<&OsStr>) -> Result<PathBuf, BuildError> {
    let parent =
        out_dir
            .parent()
            .and_then(Path::parent)
            .ok_or_else(|| BuildError::BuildDirectory {
                path: out_dir.to_path_buf(),
                cause: io::Error::other("OUT_DIR has no directory two levels above it"),
            })?;
    let mut configuration = Vec::new();
    for variable in ["TARGET", "PROFILE", "OPT_LEVEL", "DEBUG"] {
        configuration.push(required_var(variable)?);
    }
    // CMake refuses a build directory another generator configured.
    configuration.push(generator.map_or_else(OsString::new, OsStr::to_os_string));
    let directory = parent.join(format!("lovr-{:016x}", fnv1a(&configuration)));
    fs::create_dir_all(&directory).map_err(|cause| BuildError::BuildDirectory {
        path: directory.clone(),
        cause,
    })?;
    watch_build_dir(&directory)?;
    Ok(directory)
}

/// Makes Cargo rerun this script when the shared build directory is removed,
/// because Cargo does not track a directory outside `OUT_DIR`.
///
/// The script watches a marker that dates from the epoch. Cargo reruns a script
/// when a watched file is newer than its last run, and every run relinks the
/// library, so a watch on the library or on a file this run wrote would rerun
/// the script on every build.
fn watch_build_dir(directory: &Path) -> Result<(), BuildError> {
    let marker = directory.join(".lunette-build");
    let error = |cause| BuildError::BuildDirectory {
        path: marker.clone(),
        cause,
    };
    if !marker.try_exists().map_err(error)? {
        File::create(&marker)
            .and_then(|file| file.set_modified(SystemTime::UNIX_EPOCH))
            .map_err(error)?;
    }
    println!("cargo::rerun-if-changed={}", marker.display());
    Ok(())
}

/// A 64-bit FNV-1a hash, which stays the same across Rust releases.
fn fnv1a(parts: &[OsString]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for part in parts {
        for byte in part.as_encoded_bytes().iter().chain([&0]) {
            hash = (hash ^ u64::from(*byte)).wrapping_mul(0x0000_0100_0000_01b3);
        }
    }
    hash
}

/// Takes the shared build directory's lock, waiting while another build
/// script holds it. Two CMake builds in one directory would corrupt it, and
/// LÖVR's build also writes generated headers into its source tree.
fn lock_build_dir(directory: &Path) -> Result<File, BuildError> {
    let path = directory.join(".lunette-lock");
    let file = File::create(&path).map_err(|cause| BuildError::BuildDirectory {
        path: path.clone(),
        cause,
    })?;
    file.lock()
        .map_err(|cause| BuildError::BuildDirectory { path, cause })?;
    Ok(file)
}

/// The CMake generator: the caller's `CMAKE_GENERATOR`, or Ninja when it is on
/// the `PATH`.
///
/// Ninja compiles a library's sources before the libraries it links are built,
/// and the Makefile generator does not. Luau's analysis library holds the
/// slowest sources, and with Ninja they start about 17 s sooner.
fn generator() -> Option<OsString> {
    env::var_os("CMAKE_GENERATOR").or_else(|| {
        let ninja = if cfg!(windows) { "ninja.exe" } else { "ninja" };
        let paths = env::var_os("PATH")?;
        env::split_paths(&paths)
            .any(|directory| directory.join(ninja).is_file())
            .then(|| OsString::from("Ninja"))
    })
}

/// What the LÖVR build reads.
struct Lovr<'a> {
    source: &'a Path,
    shim: &'a Path,
    glslang_flags: &'a Path,
    build_dir: &'a Path,
    generator: Option<&'a OsStr>,
    windows: bool,
}

/// Configures and builds LÖVR in the shared build directory, returning the
/// cmake output directory.
///
/// The build targets `all`, not `install`, because phonon's install rule
/// expects a `.dbg` file that a shared build does not produce.
fn build_lovr(lovr: &Lovr<'_>) -> Result<PathBuf, BuildError> {
    let Lovr {
        source: lovr_dir,
        shim,
        glslang_flags,
        build_dir,
        generator,
        windows,
    } = *lovr;
    let configure = || {
        let mut config = cmake::Config::new(lovr_dir);
        config.out_dir(build_dir);
        if let Some(generator) = generator {
            config.generator(generator);
        }
        // mlua links the Lua C API from `liblovr.so`, and `lunette check` runs
        // the type checker from it.
        config
            .define("LOVR_USE_LUAU", "ON")
            .define("LOVR_USE_LUAJIT", "OFF")
            .define("LOVR_EXPORT_LUA_SYMBOLS", "ON")
            .define("LOVR_LUAU_ANALYSIS", "ON")
            .define("LOVR_LUAU_CODEGEN", "ON");
        config
            .define("LOVR_BUILD_SHARED", "ON")
            .define("LOVR_BUILD_WITH_SYMBOLS", "ON");
        if windows || env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
            config.define("LOVR_ENABLE_OPENVR", "ON");
        }
        if windows {
            config
                .define("LOVR_USE_STEAM_AUDIO", "OFF")
                .define("LOVR_ENABLE_PHYSICS", "OFF")
                // The AST's inline type IDs must share one instance with the parser on PE.
                .define("LOVR_EMBEDDED_ANALYSIS_SOURCE", shim);
        } else {
            // liblovr.so must resolve its dependencies from the staged bin/ directory itself.
            config.define("CMAKE_SHARED_LINKER_FLAGS", "-Wl,-rpath,\\$ORIGIN/bin");
        }
        config
            // LÖVR sets it only on the targets it links, and the define applies
            // it to every target.
            .define("CMAKE_POSITION_INDEPENDENT_CODE", "ON")
            // A CMake cache from before Jolt was a submodule names another copy, which
            // overrides the submodule. An empty value clears it.
            .define("FETCHCONTENT_SOURCE_DIR_JOLTPHYSICS", "")
            // Cargo's debug profile selects CMake's Debug configuration, which does
            // not optimise. The Nix devshell's compiler wrapper adds -O2 for
            // fortification, so elsewhere the Luau interpreter and type checker would
            // run several times slower than in the devshell. Assertions stay on.
            .define("CMAKE_C_FLAGS_DEBUG", "-g -O2")
            .define("CMAKE_CXX_FLAGS_DEBUG", "-g -O2")
            .define("CMAKE_PROJECT_glslang_INCLUDE", glslang_flags);
        config
    };

    let cmake_out = configure().build_target("all").build();

    // `move_files` declares no dependency on the libraries it copies, so a
    // parallel build can run it too early. A custom target is always out of
    // date, so building it again afterwards makes the staged tree
    // deterministic. The build is configured, so CMake builds the target
    // without configuring again.
    let cmake = env::var_os("CMAKE").unwrap_or_else(|| OsString::from("cmake"));
    let status = Command::new(cmake)
        .arg("--build")
        .arg(cmake_out.join("build"))
        .args(["--target", "move_files"])
        .status()
        .map_err(BuildError::StageFiles)?;
    if !status.success() {
        return Err(BuildError::StageFiles(io::Error::other(format!(
            "cmake exited with {status}"
        ))));
    }

    Ok(cmake_out)
}

/// Emits the search paths, the libraries, and the rpath entries LÖVR needs.
///
/// Only `liblovr.so` is named, because it contains Luau and exports the Lua C
/// API mlua declares.
fn emit_link_directives(build: &LovrBuild, windows: bool) {
    let library_dir = build.library_dir.display();
    let staged_dir = build.staged_dir.display();

    println!("cargo::rustc-link-search=native={library_dir}");
    println!("cargo::rustc-link-search=native={staged_dir}");
    if let Some(msdf_import) = &build.msdf_import {
        println!("cargo::rustc-link-search=native={}", msdf_import.display());
    }
    println!("cargo::rustc-link-lib=dylib=lovr");

    // `rustc-link-arg`, not `rustc-link-arg-bins`, so test binaries resolve the
    // library too. The directories are also emitted as `cargo::metadata`,
    // because the rpath arguments do not reach dependents.
    if !windows {
        println!("cargo::rustc-link-arg=-Wl,-rpath,{library_dir}");
        println!("cargo::rustc-link-arg=-Wl,-rpath,{staged_dir}");
        println!("cargo::rustc-link-arg=-Wl,-rpath,$ORIGIN");
    }

    println!("cargo::metadata=library_dir={library_dir}");
    println!("cargo::metadata=staged_dir={staged_dir}");
}

/// Compiles the C surface over Luau's frontend.
///
/// Nothing beyond `liblovr.so` is linked, because a second copy of Luau hangs
/// static initialisation on its FFlag statics.
fn build_analyze_shim(lovr_dir: &Path, shim: &Path) {
    let luau = lovr_dir.join("deps").join("luau");
    let mut build = cc::Build::new();
    build.cpp(true).std("c++17").file(shim);

    // Fortify requires optimisation, even when Cargo's debug profile requests none.
    if env::var("OPT_LEVEL").as_deref() == Ok("0") {
        build.opt_level(1);
    }

    // System includes suppress third-party header warnings without hiding shim warnings.
    for directory in [
        "Analysis/include",
        "Ast/include",
        "Config/include",
        "Common/include",
        "Require/include",
    ] {
        build.flag("-isystem").flag(luau.join(directory));
    }
    build.compile("lunette_analyze");
}

/// Copies `etc/boot.lua` into `OUT_DIR` for the crate to embed.
///
/// Letting cmake generate `etc/boot.lua.h` would write into the source tree and
/// dirty the submodule.
fn stage_boot_lua(lovr_dir: &Path, out_dir: &Path) -> Result<(), BuildError> {
    let source = lovr_dir.join("etc/boot.lua");
    let destination = out_dir.join("boot.lua");

    println!("cargo::rerun-if-changed={}", source.display());

    std::fs::copy(&source, &destination).map_err(|error| BuildError::CopyBootScript {
        source_path: source,
        destination,
        cause: error,
    })?;

    Ok(())
}

fn generate_bindings(
    manifest_dir: &Path,
    lovr_dir: &Path,
    out_dir: &Path,
    windows: bool,
) -> Result<(), BuildError> {
    let wrapper = manifest_dir.join("wrapper.h");
    println!("cargo::rerun-if-changed={}", wrapper.display());

    let include_dirs = LOVR_INCLUDE_DIRS.as_slice();
    let includes = include_dirs
        .iter()
        .map(|relative| format!("-I{}", lovr_dir.join(relative).display()));

    let mut builder = bindgen::Builder::default()
        .header(wrapper.to_string_lossy())
        // The `lovr` target sets `C_STANDARD 11`, and bindgen parses the same
        // dialect.
        .clang_args(["-x", "c", "-std=c11"])
        // Explicit clang arguments already provide headers; probing adds
        // duplicate paths.
        .detect_include_paths(env::var_os("BINDGEN_EXTRA_CLANG_ARGS").is_none())
        .clang_args(includes)
        .clang_args(LOVR_DEFINES);
    if !windows {
        builder = builder.clang_arg("-DLOVR_USE_PHONON");
    }
    let bindings = builder
        .allowlist_function("luax_.*")
        // The `luax_.*` pattern does not match `_luax_pushtype`, so it is named
        // separately. It retains the object, so a caller keeps its own
        // reference.
        .allowlist_function("_luax_pushtype")
        .allowlist_function("os_init")
        .allowlist_function("os_destroy")
        .allowlist_function("os_sleep")
        // False when GLFW never initialised or the window was never created.
        .allowlist_function("os_window_is_open")
        .allowlist_function("lovrSetLogCallback")
        // Calling a `lovr*Destroy` directly bypasses the reference count.
        .allowlist_function("lovrRelease")
        .allowlist_function("lovrGraphicsIsInitialized")
        .allowlist_function("lovrGraphicsWait")
        .allowlist_function("lovrGraphicsGetFeatures")
        // The layer swapchain is RGBA8 sRGB and a window is usually BGRA8, so
        // the copy needs `GPU_FEATURE_BLIT` on both.
        .allowlist_function("lovrGraphicsGetFormatSupport")
        .allowlist_function("lovrTextureCreate")
        .allowlist_function("lovrTextureDestroy")
        .allowlist_function("lovrTextureGetInfo")
        .allowlist_function("lovrTextureSetPixels")
        .allowlist_function("lovrTextureImportAcquire")
        .allowlist_function("lovrTextureImportRelease")
        .allowlist_function("lovrImageCreateRaw")
        .allowlist_function("lovrImageDestroy")
        .allowlist_function("lovrImageGetLayerData")
        // `window:stabilize()` and the layer blits both copy through this, so
        // the `syncStream` barriers come from one place.
        .allowlist_function("lovrTextureCopy")
        // The size ladder rounds up, so a copy usually leaves part of the
        // swapchain image unwritten.
        .allowlist_function("lovrTextureClear")
        // The runtime's layer bound per `xrEndFrame`, which is distinct from
        // LÖVR's compile-time `MAX_LAYERS`.
        .allowlist_function("lovrHeadsetGetLayerLimit")
        // Identifies the current session, which is zero when none exists. The
        // system and its layer limit survive `lovr.headset.stop()` while the
        // swapchains do not, and `lovrHeadsetIsActive` misses a stop and start
        // inside one callback.
        .allowlist_function("lovrHeadsetGetSessionGeneration")
        // Host input capture releases when the session stops being visible,
        // which focus alone does not report.
        .allowlist_function("lovrHeadsetIsVisible")
        .allowlist_function("lovrHeadsetWillExit")
        .allowlist_function("lovrHeadsetSetRuntimePaths")
        .allowlist_function("lovrHeadsetSetRuntimeManifestSnapshot")
        .allowlist_function("lovrHeadsetSetMonadoStageUnmapped")
        // `lovrLayerDestroy` is the destructor `lovrRelease` calls, and
        // `LayerInfo` is the signature.
        .allowlist_function("lovrLayerCreate")
        .allowlist_function("lovrLayerDestroy")
        // The release at the end of every submit resets the index, so the image
        // returned is that frame's.
        .allowlist_function("lovrLayerGetTexture")
        // The list persists across frames, so the pool holds its own reference
        // to everything in it.
        .allowlist_function("lovrHeadsetSetLayers")
        // `CustomEvent`, `Event`, and `EventType` make up the signature.
        .allowlist_function("lovrEventPush")
        // Declared in `wrapper.h` because no LÖVR header declares them.
        .allowlist_function("gpu_vk_get_.*")
        .allowlist_type("Variant")
        .allowlist_type("TextureFormat")
        .allowlist_type("TextureType")
        .allowlist_item("TEXTURE_.*")
        .blocklist_function("luax_vthrow")
        .blocklist_function("luax_vlog")
        .blocklist_function("lovrSetLogCallback")
        .blocklist_type("fn_log")
        .generate()
        .map_err(BuildError::GenerateBindings)?;

    let destination = out_dir.join("bindings.rs");
    bindings
        .write_to_file(&destination)
        .map_err(|error| BuildError::WriteBindings {
            destination,
            cause: error,
        })
}

/// The two directories a LÖVR build leaves its libraries in.
struct LovrBuild {
    /// The directory that holds `liblovr.so`.
    library_dir: PathBuf,
    /// The `bin/` tree LÖVR copies its shared dependencies into.
    staged_dir: PathBuf,
    msdf_import: Option<PathBuf>,
}

/// Locates `liblovr.so` and the staged runtime tree beside it.
///
/// The build does not follow the `cmake` crate's install-prefix layout, and a
/// guessed path produces a link error far from its cause, so the library is
/// searched for.
fn find_lovr_build(cmake_out: &Path, windows: bool) -> Result<LovrBuild, BuildError> {
    let mut found = Vec::new();
    let library_names: &[&str] = if windows {
        &["lovr.dll", "liblovr.dll"]
    } else {
        &["liblovr.so"]
    };
    for name in library_names {
        collect_matches(cmake_out, name, &mut found)?;
    }

    let [library] = found.as_slice() else {
        return Err(BuildError::LocateLibrary {
            searched: cmake_out.to_path_buf(),
            name: library_names[0],
            found,
        });
    };

    let library_dir = library.parent().ok_or(BuildError::LibraryAtRoot)?;
    let (staged_dir, msdf_import) = if windows {
        let import_names = ["msdfgen.lib", "libmsdfgen.dll.a"];
        let mut found = Vec::new();
        for name in import_names {
            collect_matches(cmake_out, name, &mut found)?;
        }
        let [import] = found.as_slice() else {
            return Err(BuildError::LocateLibrary {
                searched: cmake_out.to_path_buf(),
                name: import_names[0],
                found,
            });
        };
        (
            library_dir.to_path_buf(),
            Some(
                import
                    .parent()
                    .ok_or(BuildError::LibraryAtRoot)?
                    .to_path_buf(),
            ),
        )
    } else {
        (library_dir.join("bin"), None)
    };

    Ok(LovrBuild {
        library_dir: library_dir.to_path_buf(),
        staged_dir,
        msdf_import,
    })
}

fn collect_matches(dir: &Path, name: &str, found: &mut Vec<PathBuf>) -> Result<(), BuildError> {
    walk_files(dir, &mut |path| {
        if path.file_name().is_some_and(|entry| entry == name) {
            found.push(path.to_path_buf());
        }
    })
}

/// Calls `visit` for every non-directory entry below `dir`, depth first.
///
/// `visit` is a trait object because a generic would instantiate the recursion
/// at `&mut F` without end.
fn walk_files(dir: &Path, visit: &mut dyn FnMut(&Path)) -> Result<(), BuildError> {
    let entries = std::fs::read_dir(dir).map_err(|error| BuildError::ReadDirectory {
        path: dir.to_path_buf(),
        cause: error,
    })?;

    for entry in entries {
        let entry = entry.map_err(|error| BuildError::ReadDirectory {
            path: dir.to_path_buf(),
            cause: error,
        })?;
        let path = entry.path();

        // `file_type` does not follow symlinks, so a self-referential link
        // cannot send the walk into a loop.
        let file_type = entry
            .file_type()
            .map_err(|error| BuildError::ReadDirectory {
                path: path.clone(),
                cause: error,
            })?;

        if file_type.is_dir() {
            walk_files(&path, visit)?;
        } else {
            visit(&path);
        }
    }

    Ok(())
}

fn required_var(name: &'static str) -> Result<OsString, BuildError> {
    env::var_os(name).ok_or(BuildError::MissingVariable(name))
}

fn canonicalize(path: &Path) -> Result<PathBuf, BuildError> {
    std::fs::canonicalize(path).map_err(|error| BuildError::Canonicalize {
        path: path.to_path_buf(),
        cause: error,
    })
}

#[derive(Debug)]
enum BuildError {
    MissingVariable(&'static str),
    Canonicalize {
        path: PathBuf,
        cause: io::Error,
    },
    LocateLibrary {
        searched: PathBuf,
        name: &'static str,
        found: Vec<PathBuf>,
    },
    LibraryAtRoot,
    CopyBootScript {
        source_path: PathBuf,
        destination: PathBuf,
        cause: io::Error,
    },
    ReadDirectory {
        path: PathBuf,
        cause: io::Error,
    },
    GenerateBindings(bindgen::BindgenError),
    WriteBindings {
        destination: PathBuf,
        cause: io::Error,
    },
    BuildDirectory {
        path: PathBuf,
        cause: io::Error,
    },
    StageFiles(io::Error),
}

impl fmt::Display for BuildError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "lovr build: ")?;
        match self {
            Self::MissingVariable(name) => {
                write!(f, "{name} is unset, and Cargo is what provides it")
            }
            Self::Canonicalize { path, cause: _ } => {
                write!(f, "could not resolve {}", path.display())
            }
            Self::LocateLibrary {
                searched,
                name,
                found,
            } => {
                write!(
                    f,
                    "expected exactly one {name} under {}, found {}",
                    searched.display(),
                    found.len()
                )?;
                for path in found {
                    write!(f, "\n  {}", path.display())?;
                }
                Ok(())
            }
            Self::LibraryAtRoot => {
                write!(f, "the library has no parent directory to link against")
            }
            Self::CopyBootScript {
                source_path,
                destination,
                cause: _,
            } => write!(
                f,
                "could not copy {} to {}",
                source_path.display(),
                destination.display()
            ),
            Self::ReadDirectory { path, cause: _ } => {
                write!(f, "could not read {}", path.display())
            }
            Self::GenerateBindings(_) => write!(f, "bindgen could not parse wrapper.h"),
            Self::WriteBindings {
                destination,
                cause: _,
            } => write!(f, "could not write {}", destination.display()),
            Self::BuildDirectory { path, cause: _ } => {
                write!(
                    f,
                    "could not prepare the shared build at {}",
                    path.display()
                )
            }
            Self::StageFiles(_) => write!(f, "could not stage the libraries LÖVR loads"),
        }
    }
}

impl Error for BuildError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Canonicalize { cause, .. }
            | Self::CopyBootScript { cause, .. }
            | Self::ReadDirectory { cause, .. }
            | Self::WriteBindings { cause, .. }
            | Self::BuildDirectory { cause, .. }
            | Self::StageFiles(cause) => Some(cause),
            Self::GenerateBindings(cause) => Some(cause),
            Self::MissingVariable(_) | Self::LocateLibrary { .. } | Self::LibraryAtRoot => None,
        }
    }
}
