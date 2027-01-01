//! The Luau static checks. The strict check and the import boundaries cover the shipped roots,
//! the configurations, and the development tree outside `tests` directories; the annotation
//! check covers every Luau file. The remaining tests run the checker over the fixtures in
//! `luau_check/`, which one `.luaurc` there gives every module root. A fixture either checks
//! cleanly or carries one type error on each marked line.
//!
//! A line ending in `-- reject.` carries one type error, and a line ending in
//! `-- reject: <text>.` carries one whose message contains the text. Each fixture module
//! answers where it is as a singleton type, so a require resolved to another file is a type
//! error. `exit_status.rs` runs the relative-require fixture in a session.
#![expect(clippy::expect_used, reason = "a test fails at the first broken step")]

use std::{
    collections::BTreeSet,
    error::Error,
    fs,
    path::{Path, PathBuf},
};

use lunette::aliases::{install_manifest, installed_luaurc};
use lunette_lovr::analyze::{self, Kind, Report, Request};
use tempfile::TempDir;

/// The strict check is `make check-luau`'s, and `lunette check` runs the same checker. One
/// check serves both assertions, because the import graph comes from it.
#[test]
fn the_source_tree_checks_strictly_and_respects_plugin_ownership() -> Result<(), Box<dyn Error>> {
    let root = repository().canonicalize()?;
    let mut directories: Vec<_> = [
        "lua/lunette",
        "lua/lunette-plugin",
        "lua/lunette-contracts",
        "lua/lunette-plugins",
        "lua/lunette-desktop",
        "etc/xdg/lunette",
        "examples",
        "dev",
    ]
    .into_iter()
    .map(|path| root.join(path))
    .collect();
    let mut sources = BTreeSet::new();
    while let Some(directory) = directories.pop() {
        for entry in fs::read_dir(directory)? {
            let entry = entry?;
            let path = entry.path();
            if entry.file_type()?.is_symlink() || entry.file_name() == "tests" {
                continue;
            }
            if path.is_dir() {
                directories.push(path);
            } else if path
                .extension()
                .is_some_and(|extension| extension == "luau")
            {
                sources.insert(path.canonicalize()?);
            }
        }
    }
    let request = Request::new(
        Some(root.join("etc/lunette/definitions.luau")),
        sources.iter().cloned().collect(),
    );
    let report = analyze::check(&request)?;
    assert!(report.is_clean(), "{}", listed(&report));
    assert!(
        report.skipped(&request).is_empty(),
        "skipped source roots: {:#?}",
        report.skipped(&request)
    );
    let mut leaves = BTreeSet::new();
    for source in &sources {
        let path = source.strip_prefix(&root)?;
        if path.starts_with("lua/lunette-plugins") && path.ends_with("init.luau") && !exported(path)
        {
            leaves.insert(path.with_file_name(""));
        }
    }
    for edge in report.dependencies {
        let source = edge.source.canonicalize()?;
        let target = edge.target.canonicalize()?;
        let source = source.strip_prefix(&root)?;
        let target = target.strip_prefix(&root)?;
        assert!(
            allowed(&leaves, source, target),
            "unsupported production import: {source:?} -> {target:?}"
        );
    }
    Ok(())
}

/// The category libraries and shared modules that any plugin may import.
const LIBRARIES: [&str; 27] = [
    "lua/lunette-plugins/diagnostics/protected-call.luau",
    "lua/lunette-plugins/diagnostics/desktop-logging.luau",
    "lua/lunette-plugins/graphics/pass-state.luau",
    "lua/lunette-plugins/graphics/readout.luau",
    "lua/lunette-plugins/graphics/client-pixels.luau",
    "lua/lunette-plugins/graphics/curved-surface.luau",
    "lua/lunette-plugins/graphics/rounded-geometry.luau",
    "lua/lunette-plugins/graphics/rounded-drawing.luau",
    "lua/lunette-plugins/graphics/panel-outline.luau",
    "lua/lunette-plugins/input/binding-registrations.luau",
    "lua/lunette-plugins/registration/listeners.luau",
    "lua/lunette-plugins/registration/registry.luau",
    "lua/lunette-plugins/lifecycle/cleanup.luau",
    "lua/lunette-plugins/interaction/picking.luau",
    "lua/lunette-plugins/manipulation/alignment/init.luau",
    "lua/lunette-plugins/manipulation/cursor-projection.luau",
    "lua/lunette-plugins/manipulation/density.luau",
    "lua/lunette-plugins/manipulation/facing.luau",
    "lua/lunette-plugins/manipulation/gain.luau",
    "lua/lunette-plugins/manipulation/gizmo-geometry/init.luau",
    "lua/lunette-plugins/menu/summoning.luau",
    "lua/lunette-plugins/menu/toggle.luau",
    "lua/lunette-plugins/session/head-view.luau",
    "lua/lunette-plugins/session/workspace-frame-follower.luau",
    "lua/lunette-plugins/session/workspace-frame-store.luau",
    "lua/lunette-plugins/storage/saved-settings.luau",
    "lua/lunette-plugins/storage/versioned-file.luau",
];

fn exported(path: &Path) -> bool {
    LIBRARIES.iter().any(|export| path == Path::new(export))
}

fn allowed(leaves: &BTreeSet<PathBuf>, source: &Path, target: &Path) -> bool {
    let source_owner = leaves.iter().find(|owner| source.starts_with(owner));
    let target_owner = leaves.iter().find(|owner| target.starts_with(owner));
    let shipped = source.starts_with("lua") || source.starts_with("etc/xdg/lunette");
    if target.components().any(|part| part.as_os_str() == "tests")
        || shipped && (target.starts_with("dev") || target.starts_with("lua/testing"))
    {
        return false;
    }
    let neutral = ["lua/lunette", "lua/lunette-plugin", "lua/lunette-contracts"]
        .iter()
        .any(|root| source.starts_with(root));
    let plugin_source = source.starts_with("lua/lunette-plugins");
    let library = plugin_source && source_owner.is_none();
    if neutral && target.starts_with("lua/lunette-plugins")
        || (neutral || plugin_source) && target.starts_with("lua/lunette-desktop")
        || library && target_owner.is_some()
    {
        return false;
    }
    let Some(owner) = target_owner else {
        if !target.starts_with("lua/lunette-plugins") || exported(target) {
            return true;
        }
        // A library in a directory keeps its private parts beside its `init.luau`, and only the library imports them.
        return LIBRARIES.iter().map(Path::new).any(|library| {
            library.ends_with("init.luau")
                && library
                    .parent()
                    .is_some_and(|root| target.starts_with(root) && source.starts_with(root))
        });
    };
    if source_owner == Some(owner) {
        return true;
    }
    matches!(
        target.strip_prefix(owner).ok().and_then(Path::to_str),
        Some("init.luau" | "config.luau")
    ) || target == Path::new("lua/lunette-plugins/layout/arc/geometry.luau")
}

#[test]
fn ownership_rejects_unknown_exports_and_shared_implementation_imports() {
    let keyboard = Path::new("lua/lunette-plugins/input/keyboard");
    let other = Path::new("lua/lunette-plugins/input/display/init.luau");
    let arc = Path::new("lua/lunette-plugins/layout/arc");
    let leaves = BTreeSet::from([
        keyboard.to_path_buf(),
        arc.to_path_buf(),
        other.with_file_name(""),
    ]);
    let permits = |source: &Path, module: &str| allowed(&leaves, source, &keyboard.join(module));
    assert!(allowed(&leaves, other, &arc.join("geometry.luau")));
    assert!(permits(&keyboard.join("init.luau"), "private/rows.luau"));
    assert!(!permits(other, "private/rows.luau"));
    assert!(!permits(other, "undocumented.luau"));
    let contract = Path::new("lua/lunette-contracts/keyboard.luau");
    let library = Path::new("lua/lunette-plugins/input/library.luau");
    assert!(!permits(contract, "init.luau"));
    assert!(!permits(library, "init.luau"));
    assert!(!allowed(&leaves, other, Path::new("lua/testing/init.luau")));
    assert!(allowed(
        &leaves,
        other,
        Path::new("lua/lunette-plugins/graphics/pass-state.luau")
    ));
    assert!(!allowed(
        &leaves,
        other,
        Path::new("lua/lunette-plugins/graphics/undocumented.luau")
    ));
    assert!(allowed(
        &leaves,
        other,
        Path::new("lua/lunette-plugins/graphics/curved-surface.luau")
    ));
    assert!(!permits(
        Path::new("lua/lunette-plugin/adapter.luau"),
        "init.luau"
    ));
    assert!(!permits(Path::new("lua/lunette/init.luau"), "init.luau"));
    assert!(!allowed(
        &leaves,
        &keyboard.join("init.luau"),
        Path::new("lua/lunette-desktop/init.luau")
    ));
    let alignment = Path::new("lua/lunette-plugins/manipulation/alignment/init.luau");
    let part = Path::new("lua/lunette-plugins/manipulation/alignment/private/spacing.luau");
    let sibling = Path::new("lua/lunette-plugins/manipulation/alignment/private/shape.luau");
    assert!(allowed(&leaves, other, alignment));
    assert!(allowed(&leaves, alignment, part));
    assert!(allowed(&leaves, sibling, part));
    assert!(!allowed(&leaves, other, part));
    assert!(!allowed(
        &leaves,
        Path::new("lua/lunette-plugins/manipulation/facing.luau"),
        part
    ));
    assert!(!allowed(
        &leaves,
        Path::new("lua/lunette-plugins/graphics/undocumented/part.luau"),
        Path::new("lua/lunette-plugins/graphics/undocumented/other.luau")
    ));
}

/// Every Luau file, tests and fixtures included, annotates its parameters and value returns.
#[test]
fn every_luau_file_annotates_its_functions() -> Result<(), Box<dyn Error>> {
    let root = repository().canonicalize()?;
    // This fixture holds invalid syntax on purpose, to exercise startup recovery.
    let invalid = root.join("crates/lunette/tests/fixtures/safe-mode/lunette/main.luau");
    let mut files = Vec::new();
    for directory in ["lua", "etc/xdg/lunette", "examples", "dev", "crates"] {
        luau_files(&root.join(directory), &mut files)?;
    }
    files.retain(|file| *file != invalid);
    files.sort();
    let request = Request::new(None, files);
    let report = analyze::check_annotations(&request.roots)?;
    assert!(!report.checked.is_empty(), "no Luau files were found");
    assert!(report.is_clean(), "{}", listed(&report));
    assert!(
        report.skipped(&request).is_empty(),
        "files not parsed: {:#?}",
        report.skipped(&request)
    );
    Ok(())
}

/// Collects the `.luau` files under `directory`, without following symbolic links.
fn luau_files(directory: &Path, files: &mut Vec<PathBuf>) -> Result<(), Box<dyn Error>> {
    for entry in fs::read_dir(directory)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        let path = entry.path();
        if kind.is_dir() {
            luau_files(&path, files)?;
        } else if kind.is_file()
            && path
                .extension()
                .is_some_and(|extension| extension == "luau")
        {
            files.push(path);
        }
    }
    Ok(())
}

/// One diagnostic per line, as the checker reports them.
fn listed(report: &Report) -> String {
    report
        .diagnostics
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join("\n")
}

#[test]
fn clean_fixtures_check_without_diagnostics() {
    let report = check(
        [
            "luau_check/authoring/positive.luau",
            "luau_check/authoring/contracts_positive.luau",
            "luau_check/schema/positive.luau",
            "luau_check/native/positive.luau",
            "luau_check/native/audio_positive.luau",
            "fixtures/require-relative/lunette/main.luau",
        ]
        .into_iter()
        .map(fixture)
        .collect(),
    );
    assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
}

/// Configuration types through `runtime:use`, `reload`, and `context:child`, owners and
/// effects, declaration shapes, opaque native handles, and the unknown-service lint.
#[test]
fn facade_misuse_is_rejected() {
    assert_rejections("luau_check/authoring/negative.luau");
}

/// Real contracts reject wrong services, results, and receivers, and their data properties
/// are read-only.
#[test]
fn contract_misuse_is_rejected() {
    assert_rejections("luau_check/authoring/contracts_negative.luau");
}

/// The native declarations refuse modifier names outside the closed set.
#[test]
fn native_api_misuse_is_rejected() {
    assert_rejections("luau_check/native/negative.luau");
}

/// Native audio declarations satisfy the neutral contract and keep their read-only shapes.
#[test]
fn audio_api_misuse_is_rejected() {
    assert_rejections("luau_check/native/audio_negative.luau");
}

#[test]
fn schema_types_reject_wrong_inputs() {
    assert_rejections("luau_check/schema/negative.luau");
}

#[test]
fn desktop_configuration_is_typed() {
    assert_rejections("luau_check/desktop/configure.luau");
}

#[test]
fn invalid_lovr_configuration_is_rejected() {
    assert_rejections("luau_check/conf/invalid.luau");
}

/// Relative, `@self`, and aliased requires resolve as Luau resolves them, through a linked
/// directory too, and ambiguous, missing, and malformed paths are rejected.
#[test]
fn require_navigation() {
    let report = check(vec![fixture("luau_check/navigation/main.luau")]);
    assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
    for (source, target) in [
        ("main.luau", "tools/init.luau"),
        ("target/module.luau", "dependencies/dependency.luau"),
        ("tools/init.luau", "tools/helper.luau"),
    ] {
        let source = fixture(&format!("luau_check/navigation/{source}"));
        let target = fixture(&format!("luau_check/navigation/{target}"));
        assert!(
            report.dependencies.iter().any(|edge| {
                edge.source.canonicalize().expect("source path")
                    == source.canonicalize().expect("fixture source")
                    && edge.target.canonicalize().expect("target path")
                        == target.canonicalize().expect("fixture target")
            }),
            "missing {source:?} -> {target:?}: {:?}",
            report.dependencies
        );
    }
    assert_rejections("luau_check/navigation/ambiguous.luau");
    assert_rejections("luau_check/navigation/target/invalid.luau");
}

/// A configuration beside the `.luaurc` that `--dump-config` writes checks against an
/// installation copied from the install manifest.
#[test]
fn installed_configuration_checks() {
    let installation =
        TempDir::with_prefix("lunette-installed-check-").expect("temporary directory");
    for (source, destination) in install_manifest() {
        copy(
            &repository().join(source),
            &installation.path().join(destination),
        );
    }
    let configuration = installation.path().join("configuration");
    fs::create_dir_all(&configuration).expect("configuration directory");
    fs::write(configuration.join(".luaurc"), installed_luaurc("../lua")).expect(".luaurc");
    let source = configuration.join("main.luau");
    fs::write(
        &source,
        "local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local keyboard = require '@lunette-contracts/keyboard'
local laser = require '@lunette-plugins/input/laser'
local desktop = require '@lunette-desktop'
return { lunette, plugin, keyboard, laser, desktop }
",
    )
    .expect("main.luau");
    let request = Request::new(
        Some(installation.path().join("definitions.luau")),
        vec![source],
    );
    let report = analyze::check(&request).unwrap_or_else(|error| panic!("checker: {error}"));
    assert!(
        report.skipped(&request).is_empty(),
        "skipped: {:#?}",
        report.skipped(&request)
    );
    assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
}

/// Checks that a fixture's diagnostics are exactly its rejection markers.
fn assert_rejections(path: &str) {
    let source = fs::read_to_string(fixture(path))
        .unwrap_or_else(|error| panic!("{path} could not be read: {error}"));
    let markers: Vec<(u32, Option<&str>)> = source
        .lines()
        .zip(1..)
        .filter_map(|(text, line)| {
            let (_, marker) = text.split_once("-- reject")?;
            let message = marker
                .strip_prefix(": ")
                .map(|message| message.trim_end_matches('.'));
            Some((line, message))
        })
        .collect();
    assert!(!markers.is_empty(), "{path} has no rejection markers");

    let report = check(vec![fixture(path)]);
    let mut lines: Vec<u32> = report
        .diagnostics
        .iter()
        .map(|diagnostic| {
            assert_eq!(diagnostic.kind, Kind::TypeError, "{diagnostic:#?}");
            assert!(diagnostic.module.ends_with(path), "{diagnostic:#?}");
            assert!(
                !diagnostic.message.contains("too complex"),
                "{diagnostic:#?}"
            );
            diagnostic.line
        })
        .collect();
    lines.sort_unstable();
    let expected: Vec<u32> = markers.iter().map(|(line, _)| *line).collect();
    assert_eq!(lines, expected, "{path}: {:#?}", report.diagnostics);

    for (line, message) in markers {
        let Some(message) = message else { continue };
        assert!(
            report
                .diagnostics
                .iter()
                .any(|diagnostic| diagnostic.line == line && diagnostic.message.contains(message)),
            "{path}:{line} should report {message}: {:#?}",
            report.diagnostics
        );
    }
}

fn check(paths: Vec<PathBuf>) -> Report {
    let request = Request::new(
        Some(repository().join("etc/lunette/definitions.luau")),
        paths,
    );
    let report = analyze::check(&request).unwrap_or_else(|error| panic!("checker: {error}"));
    assert!(
        report.skipped(&request).is_empty(),
        "requested modules skipped: {:#?}",
        report.skipped(&request)
    );
    report
}

/// Copies a manifest source, leaving out `tests` directories as `make install` does.
fn copy(source: &Path, destination: &Path) {
    if source.is_dir() {
        for entry in fs::read_dir(source).expect("manifest directory") {
            let entry = entry.expect("manifest entry");
            if entry.file_name() != "tests" {
                copy(&entry.path(), &destination.join(entry.file_name()));
            }
        }
    } else {
        fs::create_dir_all(destination.parent().expect("parent")).expect("parent directory");
        fs::copy(source, destination).expect("manifest file");
    }
}

fn fixture(path: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join(path)
}

fn repository() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}
