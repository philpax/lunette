//! Linux-only: implements window handles for Lua.
//!
//! Handles refresh their cached values from each frame snapshot. Rust stores no Lua references, so
//! a Lua state reload leaves no stale handles in native code.

use std::{cell::RefCell, collections::HashMap, rc::Rc};

use lunette_protocol::{
    ChildSurface as SnapshotChild, Command, ContentType, FramePacing, FrameRate, OutputId,
    PixelSize, ProcessId, ResizeRequest, SinkId, SourceCrop, Stacking, SurfaceId, ToplevelStates,
    WindowId, WindowSnapshot,
};
use mlua::{LuaString, Value};

use crate::{
    control::wire::HandleKind,
    lua::{
        LuaTexture, Output, Process, Session,
        declarations::{Textured, handle, record},
        pixel_size,
        sink::Sink,
        values::{
            ChildKindName, ContentTypeName, MaybeTexture, PresentTexture, PropertyArgument,
            StoredProperty,
        },
    },
    properties::{PropertyError, PropertyKey, PropertyValue},
    texture::{Alpha, TextureRef, TextureUnavailable},
};

/// A mapped toplevel, as Lua holds it.
#[derive(Debug)]
pub struct Window<T> {
    id: WindowId,
    session: Rc<Session<T>>,
    known: RefCell<Known>,
}

/// Two handles are equal when they name the same window.
impl<T> PartialEq for Window<T> {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
    }
}

impl<T> Window<T> {
    /// Builds a handle from a snapshot entry.
    pub(crate) fn new(session: Rc<Session<T>>, window: &WindowSnapshot) -> Self {
        Self {
            id: window.window,
            session,
            known: RefCell::new(Known::from(window)),
        }
    }

    /// Builds a handle for an event-named window, including a closed window.
    ///
    /// A closed window's handle takes its last-known values from the previous snapshot.
    pub(crate) fn for_id(session: Rc<Session<T>>, id: WindowId) -> Self {
        let known = session
            .window(id)
            .as_ref()
            .map_or_else(Known::default, Known::from);
        Self {
            id,
            session,
            known: RefCell::new(known),
        }
    }

    pub(crate) const fn id(&self) -> WindowId {
        self.id
    }

    /// Brings the cache up to date, reporting whether the window still exists.
    ///
    /// A window absent from the snapshot is dead: its handle answers from the
    /// cached values and refuses every mutation.
    fn refresh(&self) -> bool {
        let snapshot = self.session.snapshot();
        let Some(window) = snapshot
            .windows
            .iter()
            .find(|window| window.window == self.id)
        else {
            return false;
        };

        *self.known.borrow_mut() = Known::from(window);
        true
    }
}

/// Cached values for a window. Resource identifiers are absent when no available snapshot describes
/// the window.
#[derive(Clone, Debug, Default)]
struct Known {
    surface: Option<SurfaceId>,
    sink: Option<SinkId>,
    output: Option<OutputId>,
    process: Option<ProcessId>,
    title: Option<String>,
    app_id: Option<String>,
    size: PixelSize,
    min_size: Option<PixelSize>,
    max_size: Option<PixelSize>,
    acknowledged: Option<ResizeRequest>,
    content_type: ContentType,
    source_crop: SourceCrop,
    server_side_decorations: bool,
    /// Carried so a resize can restate them, because a configure replaces the
    /// whole state set.
    states: ToplevelStates,
    children: Vec<SnapshotChild>,
}

impl From<&WindowSnapshot> for Known {
    fn from(window: &WindowSnapshot) -> Self {
        Self {
            surface: Some(window.surface),
            sink: Some(window.sink),
            output: Some(window.output),
            process: window.process,
            title: window.title.clone(),
            app_id: window.app_id.clone(),
            size: window.size,
            min_size: window.min_size,
            max_size: window.max_size,
            acknowledged: window.acknowledged,
            content_type: window.content_type,
            source_crop: window.source_crop,
            server_side_decorations: window.server_side_decorations,
            states: window.states.clone(),
            children: window.children.clone(),
        }
    }
}

handle! {
    /// A mapped toplevel. A dead handle answers with cached values and refuses
    /// every mutation.
    Window<T: LuaTexture> = HandleKind::Window;

    /// Stable across frames and soft reloads. Per-window properties use this identifier.
    field id(_lua, this) -> u64 { Ok(this.id.get()) }

    field dead(_lua, this) -> bool { Ok(!this.refresh()) }

    field title(_lua, this) -> Option<String> {
        this.refresh();
        Ok(this.known.borrow().title.clone())
    }

    field appId(_lua, this) -> Option<String> {
        this.refresh();
        Ok(this.known.borrow().app_id.clone())
    }

    /// The registered process associated with this window, including adopted clients. Nil when
    /// attribution is unavailable. A closed window retains its last-known association.
    field process(_lua, this) -> Option<Process<T>> {
        this.refresh();
        Ok(this.known.borrow().process.map(|id| Process::new(Rc::clone(&this.session), id)))
    }

    /// The size of the window that the client last committed in surface coordinates, which pointer
    /// positions use, not the size last asked of it. The texture can be larger when the client scales
    /// it down or draws a shadow around the window, which `getSourceCrop` leaves out.
    field width(_lua, this) -> u32 {
        this.refresh();
        Ok(this.known.borrow().size.width)
    }

    field height(_lua, this) -> u32 {
        this.refresh();
        Ok(this.known.borrow().size.height)
    }

    /// The least size a resize request asks of the client, in surface coordinates: its minimum
    /// size hint, or one pixel when it sets none, within its output's bounds. A request is raised
    /// to it. Nil when the source reports no limits.
    field minWidth(_lua, this) -> Option<u32> {
        this.refresh();
        Ok(this.known.borrow().min_size.map(|size| size.width))
    }

    field minHeight(_lua, this) -> Option<u32> {
        this.refresh();
        Ok(this.known.borrow().min_size.map(|size| size.height))
    }

    /// The greatest size a resize request asks of the client, in surface coordinates: its maximum
    /// size hint, or its output's bounds when it sets none, never below the minimum or 160 pixels
    /// and never beyond the bounds. A request is lowered to it. Nil when the source reports no
    /// limits.
    field maxWidth(_lua, this) -> Option<u32> {
        this.refresh();
        Ok(this.known.borrow().max_size.map(|size| size.width))
    }

    field maxHeight(_lua, this) -> Option<u32> {
        this.refresh();
        Ok(this.known.borrow().max_size.map(|size| size.height))
    }

    /// Whether the client has yet to answer the last size requested of it with a commit. The
    /// commit that answers can carry another size than the one requested, such as a terminal's
    /// whole cells. False before any request and for a dead window.
    field configuring(_lua, this) -> bool { Ok(configuring(this)) }

    /// Whether the fourth pixel component is padding, so a consumer treats it as opaque. False
    /// until a texture exists.
    field opaque(_lua, this) -> bool { Ok(is_opaque(this)) }

    /// The content type reported by `wp_content_type_v1`. It is a hint, and clients may report
    /// `none` while playing video.
    field contentType(_lua, this) -> ContentTypeName {
        this.refresh();
        let content_type = this.known.borrow().content_type;
        Ok(ContentTypeName(content_type))
    }

    /// Whether the client leaves its decorations to the compositor. False when the client asked to
    /// draw its own, so its pixels already carry a titlebar.
    field serverSideDecorations(_lua, this) -> bool {
        this.refresh();
        Ok(this.known.borrow().server_side_decorations)
    }

    /// Where input for this window goes. Nil only for a handle that has never
    /// seen its window in a snapshot.
    field sink(_lua, this) -> Option<Sink<T>> {
        this.refresh();
        let sink = this.known.borrow().sink;
        Ok(sink.map(|sink| Sink::window(Rc::clone(&this.session), sink)))
    }

    /// The output assigned to the window. Returns `nil` if no snapshot has described the window or
    /// its output.
    field output(_lua, this) -> Option<Output<T>> { Ok(output(this)) }

    /// A counter that changes when the client commits a buffer. Returns zero before the first
    /// commit or after the window closes.
    field commit(_lua, this) -> u64 { Ok(commit(this)) }

    /// This frame's pixels, or `false` when the client is gone or has committed no buffer. The
    /// texture rotates with the client's buffers, so do not cache it across frames.
    method getTexture(lua, this: Textured) -> MaybeTexture { get_texture(lua, this) }

    /// The part of the texture the window shows, as `x, y, width, height` fractions of the
    /// texture's size. A client crops with `wp_viewport`, and a shadow that it draws around the window
    /// is left out; a window that fills its texture answers `0, 0, 1, 1`.
    method getSourceCrop(_lua, this) -> (f64, f64, f64, f64) { Ok(source_crop(this)) }

    /// Returns a persistent texture copy, updated whenever the surface is damaged.
    method stabilize(lua, this) -> MaybeTexture { stabilize(lua, this) }

    /// The window's popups and subsurfaces that have a texture this frame, bottom first. Each is
    /// placed where the pointer reaches it, so drawing it there draws what input goes to. The
    /// textures rotate as the window's does, so call this again each frame. Empty for a dead
    /// window.
    method getChildSurfaces(lua, this) -> Vec<ChildSurface> { child_surfaces(lua, this) }

    /// Requests that the client close the window. The client controls whether it unmaps.
    method close(_lua, this) -> bool { Ok(close(this)) }

    /// Requests a pixel size. The client may commit a different size.
    method resize(_lua, this, width: f64, height: f64) -> bool { resize(this, width, height) }

    /// Sets the client's frame-rate ceiling in hertz. `nil` restores unthrottled pacing.
    method setFrameRate(_lua, this, hertz: Option<f64>) -> bool { set_frame_rate(this, hertz) }

    /// Keeps a value for this window across a soft reload. Nil removes the key.
    method setProperty(_lua, this, key: LuaString, value: PropertyArgument) -> bool {
        set_property(this, &key, &value.0)
    }

    /// What was kept under a key, or nil. Readable on a dead handle.
    method getProperty(lua, this, key: LuaString) -> StoredProperty {
        get_property(lua, this, &key)
    }
}

/// Returns the output assigned to the window in the current snapshot.
fn output<T>(window: &Window<T>) -> Option<Output<T>> {
    window.refresh();
    let id = window.known.borrow().output?;
    let snapshot = window.session.snapshot();
    snapshot
        .outputs
        .iter()
        .find(|output| output.output == id)
        .map(|output| Output::new(Rc::clone(&window.session), output))
}

/// Returns the window's source crop as a rectangle, from cached values on a dead handle.
fn source_crop<T>(window: &Window<T>) -> (f64, f64, f64, f64) {
    window.refresh();
    let crop = window.known.borrow().source_crop;
    (
        crop.left(),
        crop.top(),
        crop.right() - crop.left(),
        crop.bottom() - crop.top(),
    )
}

/// Returns the texture ledger's buffer commit counter for this window.
fn commit<T>(window: &Window<T>) -> u64 {
    if !window.refresh() {
        return 0;
    }
    let Some(surface) = window.known.borrow().surface else {
        return 0;
    };
    window.session.with_textures(|textures| {
        textures
            .source(surface)
            .map_or(0, |(_, commit)| commit.get())
    })
}

/// Returns the current buffer texture, or `false` when the window is gone or has no committed
/// buffer.
///
/// The texture is valid for the current frame only. Use `window:stabilize()` to retain a copy
/// across frames.
fn get_texture<T: LuaTexture>(lua: &mlua::Lua, window: &Window<T>) -> mlua::Result<MaybeTexture> {
    let Some(reference) = texture_ref(window) else {
        return Ok(MaybeTexture(Value::Boolean(false)));
    };

    let generation = window.session.generation();
    window
        .session
        .with_textures(|textures| answer(lua, textures.lookup(reference, generation)))
}

/// Returns a persistent copy of the window texture, updated when the surface is damaged.
///
/// The copy keeps its identity across buffer rotations but not resizes, because LÖVR fixes texture
/// dimensions at creation. Only damaged surfaces are copied. Returns `false` when the window is
/// gone or has no committed buffer.
fn stabilize<T: LuaTexture>(lua: &mlua::Lua, window: &Window<T>) -> mlua::Result<MaybeTexture> {
    let Some(reference) = texture_ref(window) else {
        return Ok(MaybeTexture(Value::Boolean(false)));
    };

    let generation = window.session.generation();
    window
        .session
        .with_textures(|textures| answer(lua, textures.stabilize(reference, generation)))
}

/// Lists the window's children that have a texture this frame.
fn child_surfaces<T: LuaTexture>(
    lua: &mlua::Lua,
    window: &Window<T>,
) -> mlua::Result<Vec<ChildSurface>> {
    if !window.refresh() {
        return Ok(Vec::new());
    }
    let generation = window.session.generation();
    let children = window.known.borrow().children.clone();
    window.session.with_textures(|textures| {
        let mut listed = Vec::with_capacity(children.len());
        for child in &children {
            let reference = TextureRef::new(child.surface, generation);
            let MaybeTexture(texture) = answer(lua, textures.lookup(reference, generation))?;
            if matches!(texture, Value::Boolean(false)) {
                continue;
            }
            let opaque = textures
                .describe(child.surface)
                .is_some_and(|description| description.alpha == Alpha::Opaque);
            let crop = child.source_crop;
            listed.push(ChildSurface {
                id: child.surface.get(),
                kind: ChildKindName(child.kind),
                below: child.stacking == Stacking::Below,
                x: child.position.x,
                y: child.position.y,
                width: child.size.width,
                height: child.size.height,
                crop: Crop {
                    x: crop.left(),
                    y: crop.top(),
                    width: crop.right() - crop.left(),
                    height: crop.bottom() - crop.top(),
                },
                texture: PresentTexture(texture),
                opaque,
            });
        }
        Ok(listed)
    })
}

record! {
    /// A popup or subsurface of a window, as of this frame. Its texture rotates with the client's
    /// buffers, so it is not kept across frames.
    struct ChildSurface {
        /// The child's surface, stable while it lives, so a consumer can keep per-child state.
        id: u64,
        kind: ChildKindName,
        /// Whether the child is drawn beneath the window's own surface, showing where the window
        /// is transparent. Only a subsurface placed below the window is.
        below: bool,
        /// The child's left edge relative to the window's, in the window's surface coordinates,
        /// which pointer positions use. A popup can reach outside the window.
        x: i32,
        y: i32,
        /// The child's size in surface coordinates.
        width: u32,
        height: u32,
        /// The part of the texture the child shows, as fractions of the texture's size.
        crop: Crop,
        texture: PresentTexture,
        /// Whether the fourth pixel component is padding, so a consumer treats it as opaque.
        opaque: bool,
    }
}

record! {
    /// A rectangle as fractions of a texture's width and height, from its top-left corner.
    struct Crop {
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    }
}

/// Requests that the client close the window.
///
/// The window remains until it unmaps, which `lovr.lunwindowclosed` reports. Returns `false` if
/// the window is already gone.
fn close<T>(window: &Window<T>) -> bool {
    if !window.refresh() {
        return false;
    }

    window
        .session
        .queue(Command::CloseWindow { window: window.id });
    true
}

/// Requests a new toplevel size in pixels.
///
/// The client controls when and what size it commits. `window.width` and `window.height` change
/// only after a buffer commit, and `window.configuring` holds until the client answers.
///
/// # Errors
///
/// Returns an error unless both dimensions are positive whole pixel counts.
fn resize<T>(window: &Window<T>, width: f64, height: f64) -> mlua::Result<bool> {
    let size = pixel_size(width, height, "window size")?;
    if !window.refresh() {
        return Ok(false);
    }

    let request = window
        .session
        .with_resizes(|requests| requests.mint(window.id))
        .ok_or_else(|| mlua::Error::runtime("lunette: the resize request numbers are exhausted"))?;
    window.session.queue(Command::ConfigureWindow {
        window: window.id,
        size: Some(size),
        states: window.known.borrow().states.clone(),
        request,
    });
    Ok(true)
}

/// Whether the latest request this session made of the window is newer than the latest one the
/// snapshot reports the client answered.
fn configuring<T>(window: &Window<T>) -> bool {
    if !window.refresh() {
        return false;
    }
    let Some(latest) = window
        .session
        .with_resizes(|requests| requests.latest(window.id))
    else {
        return false;
    };
    window
        .known
        .borrow()
        .acknowledged
        .is_none_or(|answered| answered < latest)
}

/// The latest size request the session made of each window.
///
/// The session outlives Lua states, so request numbers keep increasing across a reload and a
/// request made after one never compares below a request the compositor already answered.
#[derive(Debug, Default)]
pub(crate) struct ResizeRequests {
    minted: u64,
    latest: HashMap<WindowId, ResizeRequest>,
}

impl ResizeRequests {
    /// Names a new request of the window, or `None` once the numbers are exhausted.
    fn mint(&mut self, window: WindowId) -> Option<ResizeRequest> {
        let request = ResizeRequest::new(self.minted.checked_add(1)?)?;
        self.minted = request.get();
        self.latest.insert(window, request);
        Some(request)
    }

    fn latest(&self, window: WindowId) -> Option<ResizeRequest> {
        self.latest.get(&window).copied()
    }

    /// Forgets the requests of windows that have closed.
    pub(crate) fn retain(&mut self, live: &[WindowId]) {
        self.latest.retain(|window, _| live.contains(window));
    }
}

/// Sets a ceiling on the client's frame callback rate.
///
/// The rate has an approximate 1 Hz floor because a client with no frame callbacks stops processing
/// input. `nil` restores unthrottled pacing. Returns `false` when the window is gone.
///
/// # Errors
///
/// Returns an error unless the rate is finite and positive.
fn set_frame_rate<T>(window: &Window<T>, hertz: Option<f64>) -> mlua::Result<bool> {
    let pacing = match hertz {
        None => FramePacing::Unthrottled,
        Some(hertz) => FramePacing::Limited(FrameRate::new(hertz).ok_or_else(|| {
            mlua::Error::runtime(format!(
                "lunette: {hertz} is not a frame rate; a rate is a finite number of hertz above \
                 zero, and nil is how a window is returned to unthrottled"
            ))
        })?),
    };

    if !window.refresh() {
        return Ok(false);
    }

    let Some(surface) = window.known.borrow().surface else {
        return Ok(false);
    };

    window
        .session
        .queue(Command::SetFramePacing { surface, pacing });
    Ok(true)
}

/// Stores a window property that survives Lua state reloads.
///
/// Values may be numbers, strings, or booleans. Tables are rejected because they retain Lua values
/// that cannot survive reloads. `nil` removes the key. Returns `false` for a dead handle.
///
/// # Errors
///
/// Returns an error for an empty or non-UTF-8 key, an unsupported value, or a non-finite number.
fn set_property<T>(window: &Window<T>, key: &LuaString, value: &Value) -> mlua::Result<bool> {
    let key = property_key(key)?;
    let stored = match value {
        Value::Nil => None,
        Value::Boolean(held) => Some(PropertyValue::Boolean(*held)),
        Value::Integer(held) => Some(PropertyValue::number(&key, *held as f64).map_err(raised)?),
        Value::Number(held) => Some(PropertyValue::number(&key, *held).map_err(raised)?),
        Value::String(held) => Some(PropertyValue::Text(text(held, &key)?)),
        other => {
            return Err(raised(PropertyError::Unsupported {
                key,
                kind: other.type_name(),
            }));
        }
    };

    if !window.refresh() {
        return Ok(false);
    }

    window.session.with_properties(|properties| match stored {
        Some(value) => properties.set(window.id, key, value),
        None => properties.clear(window.id, key.as_str()),
    });
    Ok(true)
}

/// Returns the stored value, or `nil` when the key is absent.
///
/// Properties remain readable on dead handles so `lunwindowclosed` handlers can inspect them.
///
/// # Errors
///
/// Returns an error for an empty or non-UTF-8 key.
fn get_property<T>(
    lua: &mlua::Lua,
    window: &Window<T>,
    key: &LuaString,
) -> mlua::Result<StoredProperty> {
    let key = property_key(key)?;
    window
        .session
        .with_properties(|properties| {
            properties
                .get(window.id, key.as_str())
                .map_or(Ok(Value::Nil), |value| push_property(lua, value))
        })
        .map(StoredProperty)
}

/// Reads the name a property call was made against.
fn property_key(key: &LuaString) -> mlua::Result<PropertyKey> {
    // Preserve key bytes exactly; lossy conversion could merge distinct keys.
    PropertyKey::new(&*key.to_str()?).map_err(raised)
}

/// Reads a string property, refusing bytes that are not text.
fn text(value: &LuaString, key: &PropertyKey) -> mlua::Result<String> {
    value.to_str().map(|text| text.to_owned()).map_err(|_| {
        raised(PropertyError::Unsupported {
            key: key.clone(),
            kind: "string of bytes that are not UTF-8",
        })
    })
}

/// Hands a stored value back to Lua.
fn push_property(lua: &mlua::Lua, value: &PropertyValue) -> mlua::Result<Value> {
    Ok(match value {
        PropertyValue::Boolean(held) => Value::Boolean(*held),
        PropertyValue::Number(held) => Value::Number(*held),
        PropertyValue::Text(held) => Value::String(lua.create_string(held)?),
    })
}

/// Turns a rejected property into the error Lua sees.
fn raised(error: PropertyError) -> mlua::Error {
    mlua::Error::runtime(format!("lunette: {error}"))
}

/// Returns the alpha interpretation recorded for the current buffer.
///
/// Opacity belongs to the committed buffer, not the window snapshot.
fn is_opaque<T>(window: &Window<T>) -> bool {
    window.refresh();
    let Some(surface) = window.known.borrow().surface else {
        return false;
    };

    window.session.with_textures(|textures| {
        textures
            .describe(surface)
            .is_some_and(|description| description.alpha == Alpha::Opaque)
    })
}

/// Names this frame's texture for the window, if it has one to name.
///
/// `None` when the client is gone or nothing has been committed, the cases Lua
/// receives `false` for.
fn texture_ref<T>(window: &Window<T>) -> Option<TextureRef> {
    if !window.refresh() {
        return None;
    }

    let surface = window.known.borrow().surface?;
    Some(TextureRef::new(surface, window.session.generation()))
}

/// Turns what the ledger answered into what Lua receives.
///
/// A client exiting mid-frame is a race and answers `false`. A stale handle or
/// a refused copy is a defect, so each raises with the failure named.
pub(super) fn answer<T: LuaTexture>(
    lua: &mlua::Lua,
    answered: Result<&T, TextureUnavailable>,
) -> mlua::Result<MaybeTexture> {
    match answered {
        // Pushing while the ledger is borrowed is safe because no caller Lua
        // runs until this returns.
        Ok(texture) => texture.push(lua).map(MaybeTexture),
        Err(TextureUnavailable::Dead | TextureUnavailable::Unknown) => {
            Ok(MaybeTexture(Value::Boolean(false)))
        }
        // Both callers build the reference from the current generation, so
        // this branch raises only for a future caller that holds one too long.
        Err(raised @ (TextureUnavailable::Stale { .. } | TextureUnavailable::CopyFailed)) => {
            Err(mlua::Error::runtime(format!("lunette: {raised}")))
        }
    }
}
