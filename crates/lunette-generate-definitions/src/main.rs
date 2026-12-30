//! Generates and checks the Luau definitions used by the type checker.
//!
//! The driver runs lovr-docs' aggregator and Luau generator against pinned
//! metadata with the Luau embedded in LÖVR. It supplies the filesystem and
//! runtime globals those scripts require. Generated definitions include the
//! native API declarations and module aliases. A unit test compares generated
//! output with checked-in files and reports the first differing line.

use std::{
    env, fs,
    path::{Path, PathBuf},
    process::ExitCode,
};

use mlua::{Lua, Table};
use tracing::{error, info};

#[cfg(test)]
mod tests;

/// The aggregator script, and the directory the script and its documents are read from.
const AGGREGATOR: &str = "vendor/lovr-docs/api/main.lua";
const API_ROOT: &str = "vendor/lovr-docs/api";

/// The generator name `api/main.lua` reads from `arg[1]`.
const GENERATOR: &str = "luau";

/// What `io.popen` returns when the aggregator reads the branch. Any
/// name but `dev` keeps the unreleased-API checks off, and the fork's branch
/// is `lunette`.
const FORK_BRANCH: &str = "lunette";
/// What the checker loads: the generated definitions, plus what lovr-docs does
/// not describe.
const CHECKER_DEFINITIONS: &str = "etc/lunette/definitions.luau";
/// The exact metadata module for the callback with host-specific returns.
const DRAW_METADATA: &str = "lovr/callbacks/draw";
/// The exact metadata module for the configuration callback, whose table also
/// carries lunette's native settings.
const CONF_METADATA: &str = "lovr/callbacks/conf";
/// The input callbacks host input capture also calls, with a trailing source.
const INPUT_CALLBACK_METADATA: [&str; 7] = [
    "lovr/callbacks/keypressed",
    "lovr/callbacks/keyreleased",
    "lovr/callbacks/textinput",
    "lovr/callbacks/mousemoved",
    "lovr/callbacks/mousepressed",
    "lovr/callbacks/mousereleased",
    "lovr/callbacks/wheelmoved",
];
/// The exact metadata modules for canvas arguments with runtime-supported keys.
const CANVAS_METADATA: [&str; 2] = ["lovr/graphics/newPass", "lovr/graphics/Pass/setCanvas"];
/// The exact metadata modules with locally corrected graphics method variants.
const GRAPHICS_METHOD_METADATA: [&str; 2] =
    ["lovr/graphics/Pass/getCanvas", "lovr/graphics/Pass/mesh"];

/// The `lunette` module the checker loads, rendered from the Rust
/// registration surface. The lovr-docs metadata does not describe it.
const MODULE_DECLARATIONS: &str = "lua/lunette/init.luau";

type AliasFile = (&'static str, &'static str, fn(&str) -> String);

/// The generated alias files and their paths to the Lua roots.
///
/// Development aliases include the testing root. Installed aliases omit it.
const ALIAS_FILES: &[AliasFile] = &[
    ("lua/.luaurc", ".", lunette::aliases::luaurc),
    ("dev/.luaurc", "../lua", lunette::aliases::luaurc),
    (
        "etc/xdg/lunette/.luaurc",
        "../../../lua",
        lunette::aliases::installed_luaurc,
    ),
    (
        "etc/lunette/installed.luaurc",
        ".",
        lunette::aliases::installed_luaurc,
    ),
];

/// Every directory here is an example configuration, and each gets installed aliases.
const EXAMPLES: &str = "examples";

fn main() -> ExitCode {
    // Keep diagnostics on stderr so `--manifest` can write machine-readable stdout.
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .without_time()
        .with_target(false)
        .init();

    let arguments = env::args().collect::<Vec<_>>();
    if arguments.iter().any(|argument| argument == "--manifest") {
        for (source, destination) in lunette::aliases::install_manifest() {
            println!("{source}\t{destination}");
        }
        return ExitCode::SUCCESS;
    }
    if arguments
        .iter()
        .any(|argument| argument == "--portable-config-aliases")
    {
        print!("{}", lunette::aliases::installed_luaurc("../lua"));
        return ExitCode::SUCCESS;
    }

    let native_only = arguments.iter().any(|argument| argument == "--native-only");
    match run(native_only) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            error!("{error}");
            ExitCode::FAILURE
        }
    }
}

fn run(native_only: bool) -> Result<(), Box<dyn std::error::Error>> {
    let root = repository()?;
    write(&root, &generate(&root, native_only)?)
}

/// The repository root that generated paths are relative to.
fn repository() -> std::io::Result<PathBuf> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
}

/// Generates every output file, or only the native module declarations, with
/// its path relative to `root`.
fn generate(
    root: &Path,
    native_only: bool,
) -> Result<Vec<(PathBuf, String)>, Box<dyn std::error::Error>> {
    let native = (
        PathBuf::from(MODULE_DECLARATIONS),
        lunette::lua::declarations::render(),
    );
    if native_only {
        return Ok(vec![native]);
    }

    let lua = Lua::new();

    let api_root = root.join(API_ROOT);
    install_generator_globals(&lua, &api_root)?;

    let aggregator = fs::read_to_string(root.join(AGGREGATOR))?;
    lua.load(&aggregator)
        .set_name("@lovr-docs/api/main.lua")
        .exec()?;

    let lovr: Table = lua.globals().get("lovr")?;
    let load: mlua::Function = lovr.get("load")?;
    load.call::<()>(())?;

    let filesystem: Table = lovr.get("filesystem")?;
    let get_source: mlua::Function = filesystem.get("getSource")?;
    let source_dir: String = get_source.call(())?;
    let generated = PathBuf::from(source_dir).join("luau").join("lovr.d.luau");
    let text = fs::read_to_string(&generated)?;

    let mut generated = vec![(PathBuf::from(CHECKER_DEFINITIONS), text), native];
    generated.extend(
        ALIAS_FILES
            .iter()
            .map(|(path, root, render)| (PathBuf::from(path), render(root))),
    );
    for example in examples(root)? {
        generated.push((
            example.join(".luaurc"),
            lunette::aliases::installed_luaurc("../../lua"),
        ));
    }

    Ok(generated)
}

fn write(root: &Path, generated: &[(PathBuf, String)]) -> Result<(), Box<dyn std::error::Error>> {
    for (path, contents) in generated {
        let path = root.join(path);
        if let Some(directory) = path.parent() {
            fs::create_dir_all(directory)?;
        }
        fs::write(&path, contents)?;
        info!(path = %path.display(), bytes = contents.len(), "wrote");
    }

    Ok(())
}

/// The example configuration directories, relative to the repository root, in name order.
fn examples(root: &Path) -> Result<Vec<PathBuf>, Box<dyn std::error::Error>> {
    let mut examples = Vec::new();
    for entry in fs::read_dir(root.join(EXAMPLES))? {
        let entry = entry?;
        if entry.file_type()?.is_dir() {
            examples.push(Path::new(EXAMPLES).join(entry.file_name()));
        }
    }
    examples.sort();
    Ok(examples)
}

/// Provides the small `lovr` surface the generator uses:
/// `filesystem.getSource` pointing at a temporary output directory, and
/// `system.getOS` returning Linux.
fn install_generator_globals(lua: &Lua, api_root: &Path) -> mlua::Result<()> {
    let out_dir = std::env::temp_dir().join("lovr-docs-generator");
    fs::create_dir_all(&out_dir).map_err(mlua::Error::external)?;

    let globals = lua.globals();
    let lovr = lua.create_table()?;

    let filesystem = lua.create_table()?;
    let get_source =
        lua.create_function(move |_, ()| Ok(out_dir.to_string_lossy().into_owned()))?;
    filesystem.set("getSource", get_source)?;

    // The aggregator's view of the documents. Every path it passes is relative
    // to `api/`. The listing is sorted so a run is reproducible; the sort order
    // is the order of the generated declarations.
    let listing_root = api_root.to_path_buf();
    let get_directory_items = lua.create_function(move |lua, path: String| {
        let mut names: Vec<String> = fs::read_dir(listing_root.join(&path))
            .map_err(mlua::Error::external)?
            .filter_map(Result::ok)
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        lua.create_sequence_from(names)
    })?;
    filesystem.set("getDirectoryItems", get_directory_items)?;

    let file_root = api_root.to_path_buf();
    let is_file =
        lua.create_function(move |_, path: String| Ok(file_root.join(&path).is_file()))?;
    filesystem.set("isFile", is_file)?;

    let directory_root = api_root.to_path_buf();
    let is_directory =
        lua.create_function(move |_, path: String| Ok(directory_root.join(&path).is_dir()))?;
    filesystem.set("isDirectory", is_directory)?;

    lovr.set("filesystem", filesystem)?;

    // The aggregator's last statement. Nothing here has a session to end.
    let event = lua.create_table()?;
    event.set("quit", lua.create_function(|_, ()| Ok(()))?)?;
    lovr.set("event", event)?;

    let system = lua.create_table()?;
    let get_os = lua.create_function(|_, ()| Ok("Linux".to_string()))?;
    system.set("getOS", get_os)?;
    lovr.set("system", system)?;

    globals.set("lovr", lovr)?;

    // The generator to run, read from `arg[1]`.
    globals.set("arg", lua.create_sequence_from([GENERATOR])?)?;

    install_require(lua, api_root)?;

    // The generator makes its output directory via `os.execute` and writes the
    // definitions through `io.open`. mlua's safe environment exposes neither,
    // so provide minimal versions of both. `os.execute` runs `mkdir -p` for
    // the given path. `io.open(path, 'w')` writes with Rust and returns a
    // handle whose `write` and `close` methods append to the file. The
    // generator calls `file:write(table.concat(out))` once and `file:close()`.
    let os_table = lua.create_table()?;
    let os_execute = lua.create_function(|_, command: String| {
        let status = std::process::Command::new("sh")
            .arg("-c")
            .arg(&command)
            .status()
            .map_err(mlua::Error::external)?;
        Ok(status.code().unwrap_or(1))
    })?;
    os_table.set("execute", os_execute)?;
    globals.set("os", os_table)?;

    let io_open = lua.create_function(|lua, (path, _mode): (String, String)| {
        if let Some(parent) = Path::new(&path).parent() {
            let _ = fs::create_dir_all(parent);
        }
        // The generator writes the whole output in one `write`. Buffer it and
        // flush on `close`.
        let buffer = std::rc::Rc::new(std::cell::RefCell::new(String::new()));
        let handle = lua.create_table()?;
        let write_buf = std::rc::Rc::clone(&buffer);
        // Colon-call: `file:write(x)` passes the handle as the first
        // argument, so the closure receives `(_self, text)`.
        let write = lua.create_function(move |_, (_self, text): (mlua::Table, String)| {
            write_buf.borrow_mut().push_str(&text);
            Ok(())
        })?;
        handle.set("write", write)?;
        let flush_buf = std::rc::Rc::clone(&buffer);
        let close_path = path.clone();
        let close = lua.create_function(move |_, (_self,): (mlua::Table,)| {
            std::fs::write(&close_path, flush_buf.borrow().as_bytes())
                .map_err(mlua::Error::external)?;
            Ok(())
        })?;
        handle.set("close", close)?;
        Ok(handle)
    })?;
    // The aggregator reaches a LÖVR type's metatable through
    // `debug.getregistry` and compares the documented methods with the
    // implementation. Luau has no such function and there is no live LÖVR
    // here. The function returns an empty table: the checks that use it are
    // already behind the `dev` flag.
    let debug_table: Table = globals.get("debug")?;
    let get_registry = lua.create_function(|lua, ()| lua.create_table())?;
    debug_table.set("getregistry", get_registry)?;

    // The aggregator's first three lines read which branch git has checked
    // out, and turn `dev` into a flag that enables checks against unreleased
    // API. The read function returns the fork's branch, so those checks stay
    // off.
    let io_popen = lua.create_function(|lua, _command: String| {
        let handle = lua.create_table()?;
        let read = lua.create_function(|_, (_self, _format): (mlua::Table, Option<String>)| {
            Ok(FORK_BRANCH.to_owned())
        })?;
        handle.set("read", read)?;
        handle.set(
            "close",
            lua.create_function(|_, (_self,): (mlua::Table,)| Ok(()))?,
        )?;
        Ok(handle)
    })?;

    let io_table = lua.create_table()?;
    io_table.set("open", io_open)?;
    io_table.set("popen", io_popen)?;
    globals.set("io", io_table)?;

    Ok(())
}

/// Extends the draw callback with the second result interpreted by Lunette's host.
///
/// LÖVR's metadata describes only the first result. The host also accepts an
/// optional array of preparation passes, so this local override adds it only
/// to the draw callback without changing the vendored metadata.
fn extend_draw_metadata(lua: &Lua, name: &str, value: mlua::Value) -> mlua::Result<mlua::Value> {
    if name != DRAW_METADATA {
        return Ok(value);
    }

    let mlua::Value::Table(metadata) = value else {
        return Err(mlua::Error::RuntimeError(
            "lovr/callbacks/draw metadata is not a table".to_owned(),
        ));
    };
    let returns: Table = metadata.get("returns")?;
    let preparations = lua.create_table()?;
    preparations.set("type", "{Pass}?")?;
    preparations.set(
        "description",
        "Optional preparation passes submitted before the main display pass.",
    )?;
    returns.set("preparations", preparations)?;

    let variants: Table = metadata.get("variants")?;
    for index in 1..=variants.raw_len() {
        let variant: Table = variants.raw_get(index)?;
        let variant_returns: Table = variant.get("returns")?;
        let count = variant_returns.raw_len();
        variant_returns.raw_set(count + 1, "preparations")?;
    }

    Ok(mlua::Value::Table(metadata))
}

/// Adds lunette's native settings to the configuration table.
///
/// `conf.luau` sets the fields of `t.lunette.capture`, which the native layer
/// reads at startup, so a plugin cannot rebind the capture chord. LÖVR ignores the field, and its
/// metadata does not describe it.
fn extend_conf_metadata(lua: &Lua, name: &str, value: mlua::Value) -> mlua::Result<mlua::Value> {
    if name != CONF_METADATA {
        return Ok(value);
    }

    let mlua::Value::Table(metadata) = value else {
        return Err(mlua::Error::RuntimeError(
            "lovr/callbacks/conf metadata is not a table".to_owned(),
        ));
    };
    let arguments: Table = metadata.get("arguments")?;
    let t: Table = arguments.get("t")?;
    let fields: Table = t.get("table")?;

    let chord = lua.create_table()?;
    chord.set("name", "chord")?;
    chord.set("type", "{ KeyCode }?")?;
    chord.set(
        "description",
        "The keys that, held together, end host input capture, as LÖVR key names. A modifier \
         names either side. Super+Shift+Escape when unset.",
    )?;
    let listen = lua.create_table()?;
    listen.set("name", "listen")?;
    listen.set("type", "boolean?")?;
    listen.set(
        "description",
        "Whether lunette reads the keyboard while capture is off, so that the chord also starts \
         capture. False when unset.",
    )?;
    let capture = lua.create_table()?;
    capture.set("name", "capture")?;
    capture.set("type", "table?")?;
    capture.set("description", "Host input capture.")?;
    capture.set("table", lua.create_sequence_from([chord, listen])?)?;
    let lunette = lua.create_table()?;
    lunette.set("name", "lunette")?;
    lunette.set("type", "table?")?;
    lunette.set(
        "description",
        "Native lunette settings, which the native layer reads at startup.",
    )?;
    lunette.set("table", lua.create_sequence_from([capture])?)?;
    fields.raw_set(fields.raw_len() + 1, lunette)?;

    Ok(mlua::Value::Table(metadata))
}

/// Adds the trailing source that host input capture passes to LÖVR's input
/// callbacks, and the modifier snapshot it passes to `lovr.textinput`.
///
/// The native layer delivers captured input through LÖVR's event queue to the
/// same callbacks as the desktop window's input, with `'capture'` after LÖVR's
/// own arguments. The window's events carry no source.
fn extend_input_callback_metadata(
    lua: &Lua,
    name: &str,
    value: mlua::Value,
) -> mlua::Result<mlua::Value> {
    if !INPUT_CALLBACK_METADATA.contains(&name) {
        return Ok(value);
    }

    let mlua::Value::Table(metadata) = value else {
        return Err(mlua::Error::RuntimeError(format!(
            "{name} metadata is not a table"
        )));
    };
    let arguments: Table = metadata.get("arguments")?;
    let mut added = Vec::new();
    if name == "lovr/callbacks/textinput" {
        arguments.set("modifiers", modifier_snapshot(lua)?)?;
        added.push("modifiers");
    }
    let source = lua.create_table()?;
    // A string rather than the singleton `"capture"`, because lovr-docs
    // validates every lowercase word of a type against Lua's primitive types.
    source.set("type", "string?")?;
    source.set(
        "description",
        "`'capture'` for input from host input capture, and nil for the desktop window's own input.",
    )?;
    arguments.set("source", source)?;
    added.push("source");

    let variants: Table = metadata.get("variants")?;
    for variant in variants.sequence_values::<Table>() {
        let variant_arguments: Table = variant?.get("arguments")?;
        for argument in &added {
            variant_arguments.raw_set(variant_arguments.raw_len() + 1, *argument)?;
        }
    }

    Ok(mlua::Value::Table(metadata))
}

/// The modifier snapshot argument `lovr.keypressed` documents, for the
/// callbacks that receive the same snapshot from host input capture.
fn modifier_snapshot(lua: &Lua) -> mlua::Result<Table> {
    let fields = lua.create_table()?;
    for (field, description) in [
        ("shift", "Whether Shift is active."),
        ("control", "Whether Control is active."),
        ("alt", "Whether Alt is active."),
        (
            "super",
            "Whether Super (the Windows or Command key) is active.",
        ),
        ("capsLock", "Whether Caps Lock is active."),
        ("numLock", "Whether Num Lock is active."),
    ] {
        let entry = lua.create_table()?;
        entry.set("name", field)?;
        entry.set("type", "boolean")?;
        entry.set("description", description)?;
        fields.raw_set(fields.raw_len() + 1, entry)?;
    }
    let snapshot = lua.create_table()?;
    snapshot.set("type", "table?")?;
    snapshot.set("mutable", false)?;
    snapshot.set(
        "description",
        "The modifier snapshot for captured text, or nil for the desktop window's text.",
    )?;
    snapshot.set("table", fields)?;
    Ok(snapshot)
}

/// Corrects the optional canvas result and adds the numeric vertex-count draw variant.
fn extend_graphics_method_metadata(
    lua: &Lua,
    name: &str,
    value: mlua::Value,
) -> mlua::Result<mlua::Value> {
    if !GRAPHICS_METHOD_METADATA.contains(&name) {
        return Ok(value);
    }

    let mlua::Value::Table(metadata) = value else {
        return Err(mlua::Error::RuntimeError(format!(
            "{name} metadata is not a table"
        )));
    };

    match name {
        "lovr/graphics/Pass/getCanvas" => {
            let returns: Table = metadata.get("returns")?;
            let canvas: Table = returns.get("canvas")?;
            canvas.set("type", "table?")?;

            let variants: Table = metadata.get("variants")?;
            let mut kept = Vec::new();
            for variant in variants.sequence_values::<Table>() {
                let variant = variant?;
                let variant_returns: Table = variant.get("returns")?;
                if variant_returns.raw_len() > 0 {
                    kept.push(variant);
                }
            }
            metadata.set("variants", lua.create_sequence_from(kept)?)?;
        }
        "lovr/graphics/Pass/mesh" => {
            let arguments: Table = metadata.get("arguments")?;
            let vertex_count = lua.create_table()?;
            vertex_count.set("name", "vertexCount")?;
            vertex_count.set("type", "number")?;
            arguments.set("vertexCount", vertex_count)?;
            let variant_arguments = [
                "vertexCount",
                "x",
                "y",
                "z",
                "scale",
                "angle",
                "ax",
                "ay",
                "az",
                "start",
                "count",
                "instances",
                "base",
            ];
            let variant = lua.create_table()?;
            variant.set(
                "description",
                "Draw a range of vertices using a count and numbers for the transform.",
            )?;
            variant.set("arguments", lua.create_sequence_from(variant_arguments)?)?;
            variant.set("returns", lua.create_table()?)?;
            let variants: Table = metadata.get("variants")?;
            variants.raw_set(variants.raw_len() + 1, variant)?;
        }
        _ => {
            return Err(mlua::Error::RuntimeError(format!(
                "unsupported graphics metadata override {name}"
            )));
        }
    }

    Ok(mlua::Value::Table(metadata))
}

fn extend_canvas_metadata(lua: &Lua, name: &str, value: mlua::Value) -> mlua::Result<mlua::Value> {
    if !CANVAS_METADATA.contains(&name) {
        return Ok(value);
    }

    let mlua::Value::Table(metadata) = value else {
        return Err(mlua::Error::RuntimeError(format!(
            "{name} metadata is not a table"
        )));
    };
    let arguments: Table = metadata.get("arguments")?;
    let canvas: Table = arguments.get("canvas")?;
    canvas.set("type", "table")?;

    let table: Table = canvas.get("table")?;
    let texture = lua.create_table()?;
    texture.set("name", "texture?")?;
    texture.set("type", "Texture")?;
    table.raw_set(table.raw_len() + 1, texture)?;

    let depth: Table = table.raw_get(1)?;
    depth.set("type", "Texture | TextureFormat | boolean | table")?;
    let depth_table = lua.create_table()?;
    let depth_texture = lua.create_table()?;
    depth_texture.set("name", "texture")?;
    depth_texture.set("type", "Texture")?;
    let resolve = lua.create_table()?;
    resolve.set("name", "resolve?")?;
    resolve.set("type", "Texture")?;
    depth_table.raw_set(1, depth_texture)?;
    depth_table.raw_set(2, resolve)?;
    depth.set("table", depth_table)?;

    Ok(mlua::Value::Table(metadata))
}

/// Installs the `require` the aggregator loads each document with.
///
/// LÖVR's loader copies the module name into a path, substituting `.` for
/// `/`, and the aggregator relies on that rule: it builds slash-separated
/// paths and appends `.init` for a directory's own document, so
/// `lovr/math.init` names `lovr/math/init.lua`. The rule is rooted at `api/`.
///
/// Results are cached. The aggregator loads a document once per reference,
/// and there are several thousand references.
fn install_require(lua: &Lua, api_root: &Path) -> mlua::Result<()> {
    let root = api_root.to_path_buf();
    let loaded = lua.create_table()?;

    let require = lua.create_function(move |lua, name: String| {
        let loaded: Table = lua.named_registry_value("lovr-docs-loaded")?;
        if let Ok(value) = loaded.get::<mlua::Value>(name.clone())
            && !value.is_nil()
        {
            return Ok(value);
        }

        let path = root.join(format!("{}.lua", name.replace('.', "/")));
        let source = fs::read_to_string(&path)
            .map_err(|cause| mlua::Error::external(format!("{}: {cause}", path.display())))?;
        let value: mlua::Value = lua
            .load(&source)
            .set_name(format!("@lovr-docs/api/{}.lua", name.replace('.', "/")))
            .eval()?;
        let value = extend_draw_metadata(lua, &name, value)?;
        let value = extend_conf_metadata(lua, &name, value)?;
        let value = extend_input_callback_metadata(lua, &name, value)?;
        let value = extend_canvas_metadata(lua, &name, value)?;
        let value = extend_graphics_method_metadata(lua, &name, value)?;
        loaded.set(name, value.clone())?;
        Ok(value)
    })?;

    lua.set_named_registry_value("lovr-docs-loaded", loaded)?;
    lua.globals().set("require", require)?;
    Ok(())
}
