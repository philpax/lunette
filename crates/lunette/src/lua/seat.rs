//! Implements seat handles for Lua.
//!
//! Each Wayland seat provides one pointer and keyboard, so multiple pointers require multiple
//! seats. The Lua thread compiles its own keymaps because libxkbcommon is not thread-safe.
//!
//! A seat released during a source reload is held for the replacement configuration, which keeps
//! it by asking for its name. Running clients are not relied on to move to a new seat.

use std::{cell::RefCell, collections::HashMap, rc::Rc};

use lunette_compositor::{
    config::DEFAULT_SEAT,
    protocol::{
        Command, KeyboardConfig, KeymapConfig, ModifierState, RepeatDelay, RepeatPolicy,
        RepeatRate, SeatId, SeatSnapshot,
    },
};
use mlua::{Lua, Table, UserDataRef};
#[cfg(target_os = "linux")]
use {
    lunette_compositor::{
        keymap::Keymap,
        protocol::{Keycode, KeymapDefaults, Keysym},
    },
    mlua::Value,
};

use crate::{
    control::wire::HandleKind,
    lua::{
        Drag, LuaTexture, Session, Sink,
        cursor::SeatCursorValue,
        declarations::{Options, handle, record},
        keys::ModifierName,
        values::StrokeQuery,
    },
    reload::Retention,
};

/// One `wl_seat`, as Lua holds it.
#[derive(Debug)]
pub struct Seat<T> {
    id: SeatId,
    session: Rc<Session<T>>,
    /// The requested name. `seat.name` reports it before the compositor
    /// creates the seat and after the seat is gone.
    name: RefCell<String>,
    /// The state the snapshot last reported. Absent for a seat the compositor
    /// has not created yet.
    known: RefCell<Option<SeatSnapshot>>,
}

/// Two handles are equal when they name the same seat.
impl<T> PartialEq for Seat<T> {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
    }
}

impl<T> Seat<T> {
    pub(crate) fn new(session: Rc<Session<T>>, snapshot: &SeatSnapshot) -> Self {
        Self {
            id: snapshot.seat,
            session,
            name: RefCell::new(snapshot.name.clone()),
            known: RefCell::new(Some(snapshot.clone())),
        }
    }

    fn refresh(&self) -> bool {
        let snapshot = self.session.snapshot();
        let Some(current) = snapshot.seats.iter().find(|seat| seat.seat == self.id) else {
            *self.known.borrow_mut() = None;
            return false;
        };
        *self.name.borrow_mut() = current.name.clone();
        *self.known.borrow_mut() = Some(current.clone());
        true
    }

    /// Returns this seat's compiled keymap, or `None` when the seat is absent.
    #[cfg(target_os = "linux")]
    fn keymap(&self) -> Option<Rc<Keymap>> {
        if !self.refresh() {
            return None;
        }
        let text = self.known.borrow().as_ref()?.keymap.clone();
        self.session
            .with_keymaps(|cache| cache.compiled(self.id, &text))
    }

    pub(crate) const fn id(&self) -> SeatId {
        self.id
    }
}

handle! {
    /// A seat with its own pointer and keyboard. Clients see it as `wl_seat`.
    Seat<T: LuaTexture> = HandleKind::Seat;

    field id(_lua, this) -> u64 { Ok(this.id.get()) }

    /// What clients see on `wl_seat.name`, the only thing on the wire that tells two seats apart.
    field name(_lua, this) -> String {
        this.refresh();
        Ok(this.name.borrow().clone())
    }

    /// True before the compositor creates the seat and after the seat is destroyed.
    field dead(_lua, this) -> bool { Ok(!this.refresh()) }

    /// The name of this seat's keyboard layout, such as `English (US)`, or nil when the seat is
    /// dead. It changes when the seat's keymap does.
    field layout(_lua, this) -> Option<String> {
        #[cfg(target_os = "linux")]
        return Ok(this
            .keymap()
            .and_then(|keymap| keymap.layouts().first().map(|name| name.as_str().to_owned())));
        #[cfg(windows)]
        {
            let _ = this;
            Ok(None)
        }
    }

    /// Whether this seat's clipboard and primary selection are the host desktop's. At most one seat's are.
    field clipboardBridge(_lua, this) -> bool {
        this.refresh();
        Ok(this
            .known
            .borrow()
            .as_ref()
            .is_some_and(|known| known.clipboard_bridge))
    }

    /// The drag this seat's pointer carries, or nil. A client starts one from a press, and it
    /// lasts until the release or a cancellation.
    field drag(_lua, this) -> Option<Drag<T>> {
        this.refresh();
        let known = this.known.borrow();
        Ok(known.as_ref().and_then(|known| {
            known
                .drag
                .as_ref()
                .map(|drag| Drag::new(Rc::clone(&this.session), this.id, drag))
        }))
    }

    /// The cursor the client under this seat's pointer requests, as of this frame, or nil
    /// when the seat is dead. An image's texture rotates with the client's buffers, so read the
    /// cursor each frame.
    method getCursor(lua, this) -> Option<SeatCursorValue> { get_cursor(lua, this) }

    /// Withdraws this seat's `wl_seat` global or cancels its pending creation. The default seat cannot be removed. During a source reload the seat is held instead, and the replacement configuration keeps it by asking `newSeat` for its name.
    method destroy(_lua, this) -> bool { Ok(destroy(this)) }

    /// Assigns keyboard focus to a window sink, or clears it. The host compositor controls host
    /// focus, so host sinks are refused.
    method setFocus(_lua, this, sink: Option<UserDataRef<Sink<T>>>) -> bool {
        set_focus(this, sink.as_deref())
    }

    /// Bridges this seat's clipboard and primary selection to the host desktop. Only one seat can
    /// be bridged.
    method setClipboardBridge(_lua, this, bridged: bool) -> bool {
        Ok(set_clipboard_bridge(this, bridged))
    }

    /// Returns the keysym for a keycode and modifier set in this seat's keymap.
    method symbolFor(_lua, this, key: u32, names: Option<Vec<ModifierName>>) -> Option<u32> {
        symbol_for(this, key, names.as_deref())
    }

    /// Returns the character for a keycode and modifier set.
    method characterFor(_lua, this, key: u32, names: Option<Vec<ModifierName>>) -> Option<String> {
        character_for(this, key, names.as_deref())
    }

    /// Returns the keycode and modifiers that produce a character or keysym.
    /// A string must contain one character; a number names a keysym.
    method strokeFor(_lua, this, wanted: StrokeQuery) -> Option<Stroke> {
        #[cfg(target_os = "linux")]
        return stroke_for(this, &wanted.0);
        #[cfg(windows)]
        {
            let _ = (this, wanted);
            Ok(None)
        }
    }
}

/// Reads the seat's cursor from this frame's snapshot.
fn get_cursor<T: LuaTexture>(lua: &Lua, seat: &Seat<T>) -> mlua::Result<Option<SeatCursorValue>> {
    if !seat.refresh() {
        return Ok(None);
    }
    let cursor = seat
        .known
        .borrow()
        .as_ref()
        .map(|known| known.cursor.clone());
    cursor
        .map(|cursor| SeatCursorValue::new(lua, &seat.session, &cursor))
        .transpose()
}

/// Creates a seat with its own pointer and keyboard, or keeps one a source reload holds.
///
/// The returned handle is dead until the compositor reports the seat in a snapshot. A keymap
/// compilation failure is logged and prevents the seat from appearing. A held seat with the same
/// name is handed over instead: it keeps its identifier and global, the compositor resets what its
/// previous owner left held, and the requested keyboard replaces its layout in place.
///
/// # Errors
///
/// Returns an error if the name is missing, empty, or already in use, or an option is unknown.
pub(crate) fn new_seat<T: LuaTexture>(
    session: &Rc<Session<T>>,
    options: &Options<NewSeat>,
) -> mlua::Result<Seat<T>> {
    let options = options.table();
    let name: String = options.get::<Option<String>>("name")?.unwrap_or_default();
    let name = name.as_str();
    if name.trim().is_empty() {
        return Err(mlua::Error::runtime(
            "lunette: a seat needs a name; clients tell two seats apart by it and nothing else",
        ));
    }
    let keyboard = KeyboardConfig {
        keymap: read_keymap(options)?,
        repeat: session.key_repeat.get(),
    };

    let reclaimed = session.seat_names.borrow_mut().reclaim(name);
    if let Some(seat) = reclaimed {
        session.queue(Command::ResetSeat {
            seat,
            keyboard: Some(Box::new(keyboard)),
        });
        return Ok(Seat {
            id: seat,
            session: Rc::clone(session),
            name: RefCell::new(name.to_owned()),
            known: RefCell::new(None),
        });
    }

    if session.seat_names.borrow().in_use(name) {
        return Err(mlua::Error::runtime(format!(
            "lunette: a seat named '{name}' already exists, and a client cannot tell two seats \
             with one name apart"
        )));
    }

    let id = session
        .mint_seat()
        .ok_or_else(|| mlua::Error::runtime("lunette: the seat identifier space is exhausted"))?;

    session.queue(Command::CreateSeat {
        seat: id,
        name: name.to_owned(),
        keyboard: Box::new(keyboard),
    });

    Ok(Seat {
        id,
        session: Rc::clone(session),
        name: RefCell::new(name.to_owned()),
        known: RefCell::new(None),
    })
}

/// `lunette.setKeyRepeat{ delay = 0.5, rate = 50 }`: the repeat policy of every seat, including
/// the default seat and seats created later. Each live seat receives it at once.
///
/// # Errors
///
/// The call fails when the delay is not a finite number of seconds from 0 to 65.535, when the rate
/// is not a whole number of repeats per second from 0 to 65535, or when an option is not one this
/// call takes.
pub(crate) fn set_key_repeat<T: LuaTexture>(
    session: &Rc<Session<T>>,
    options: &Options<KeyRepeat>,
) -> mlua::Result<()> {
    let options = options.table();
    let delay: f64 = options.get("delay")?;
    if !delay.is_finite() || !(0.0..=65.535).contains(&delay) {
        return Err(mlua::Error::runtime(format!(
            "lunette: setKeyRepeat: the delay must be from 0 to 65.535 seconds, not {delay}"
        )));
    }
    let rate: f64 = options.get("rate")?;
    if !rate.is_finite() || rate.fract() != 0.0 || !(0.0..=65535.0).contains(&rate) {
        return Err(mlua::Error::runtime(format!(
            "lunette: setKeyRepeat: the rate must be a whole number of repeats per second from 0 \
             to 65535, not {rate}"
        )));
    }
    #[expect(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "Both values were checked to lie within the protocol's 16-bit range."
    )]
    let repeat = RepeatPolicy {
        delay: RepeatDelay::from_millis((delay * 1000.0).round() as u32),
        rate: RepeatRate::per_second(rate as u32),
    };
    session.key_repeat.set(repeat);
    let mut seats = session.seat_names.borrow().live();
    if !seats.contains(&DEFAULT_SEAT) {
        seats.push(DEFAULT_SEAT);
    }
    for seat in seats {
        session.queue(Command::SetRepeat { seat, repeat });
    }
    Ok(())
}

/// `lunette.setKeymap{ layout = 'de' }`: the keymap every seat resolves the names it was not given
/// from, in place of the desktop's, including seats created later. An absent name keeps the
/// desktop's, so an empty table returns to the desktop keymap.
///
/// # Errors
///
/// The call fails when the names do not compile into a keymap with one layout, or when an option
/// is not one this call takes.
pub(crate) fn set_keymap<T: LuaTexture>(
    session: &Rc<Session<T>>,
    options: &Options<SetKeymap>,
) -> mlua::Result<()> {
    let keymap = read_keymap(options.table())?;
    // The desktop's names fill the absent ones in the compositor; compiling against the fixed
    // defaults checks the names given.
    #[cfg(target_os = "linux")]
    if let Err(error) = Keymap::compile(&keymap, &KeymapDefaults::default()) {
        return Err(mlua::Error::runtime(format!("lunette: setKeymap: {error}")));
    }
    session.queue(Command::SetKeymap {
        keymap: Box::new(keymap),
    });
    Ok(())
}

/// `lunette.seats()`: every seat, as of this frame's snapshot.
///
/// # Errors
///
/// If the table could not be built.
pub(crate) fn seats<T: LuaTexture>(
    _lua: &Lua,
    session: &Rc<Session<T>>,
) -> mlua::Result<Vec<Seat<T>>> {
    let snapshot = session.snapshot();
    Ok(snapshot
        .seats
        .iter()
        .map(|seat| Seat::new(Rc::clone(session), seat))
        .collect())
}

/// Returns the default seat from this frame's snapshot, or `None` when it is absent.
pub(crate) fn default_seat<T: LuaTexture>(session: &Rc<Session<T>>) -> Option<Seat<T>> {
    session
        .snapshot()
        .seats
        .iter()
        .find(|seat| seat.seat == DEFAULT_SEAT)
        .map(|seat| Seat::new(Rc::clone(session), seat))
}

/// Withdraws a non-default seat's `wl_seat` global, or holds it during a source reload.
fn destroy<T>(seat: &Seat<T>) -> bool {
    if seat.id == DEFAULT_SEAT {
        return false;
    }
    {
        let mut names = seat.session.seat_names.borrow_mut();
        if !names.can_destroy(seat.id) {
            return false;
        }
        if names.hold(seat.id) {
            return true;
        }
    }

    seat.session.queue(Command::DestroySeat { seat: seat.id });
    true
}

/// Holds the seats a closing configuration releases until its replacement has loaded.
impl<T> Retention for Session<T> {
    fn begin_reload(&self) -> bool {
        self.seat_names.borrow_mut().begin_holding()
    }

    fn finish_reload(&self) {
        let unclaimed = self.seat_names.borrow_mut().finish_holding();
        for seat in unclaimed {
            self.queue(Command::DestroySeat { seat });
        }
    }
}

/// Tracks requested names across command flushes and delayed compositor snapshots.
#[derive(Debug, Default)]
pub(super) struct SeatNames {
    seats: HashMap<SeatId, SeatName>,
    /// The seats released while a source reload holds them, in release order. `None` outside a
    /// reload. A held seat keeps its name reserved and cannot be destroyed again.
    held: Option<Vec<SeatId>>,
}

#[derive(Debug)]
enum SeatName {
    Creating(String),
    Published(String),
    CancelledCreation,
    Destroying,
}

impl SeatNames {
    /// The seats that exist or are being created.
    fn live(&self) -> Vec<SeatId> {
        self.seats
            .iter()
            .filter(|(_, state)| matches!(state, SeatName::Creating(_) | SeatName::Published(_)))
            .map(|(seat, _)| *seat)
            .collect()
    }

    pub(super) fn in_use(&self, name: &str) -> bool {
        self.seats.values().any(|state| match state {
            SeatName::Creating(existing) | SeatName::Published(existing) => existing == name,
            SeatName::CancelledCreation | SeatName::Destroying => false,
        })
    }

    fn can_destroy(&self, seat: SeatId) -> bool {
        matches!(
            self.seats.get(&seat),
            Some(SeatName::Creating(_) | SeatName::Published(_))
        ) && !self.held.as_ref().is_some_and(|held| held.contains(&seat))
    }

    /// Starts holding released seats. Answers false when a hold is already in place.
    fn begin_holding(&mut self) -> bool {
        if self.held.is_some() {
            return false;
        }
        self.held = Some(Vec::new());
        true
    }

    /// Holds a released seat, answering false when no reload is holding seats.
    fn hold(&mut self, seat: SeatId) -> bool {
        let Some(held) = self.held.as_mut() else {
            return false;
        };
        held.push(seat);
        true
    }

    /// Takes the held seat with this name back out of the hold.
    fn reclaim(&mut self, name: &str) -> Option<SeatId> {
        let seats = &self.seats;
        let held = self.held.as_mut()?;
        let index = held.iter().position(|seat| {
            matches!(
                seats.get(seat),
                Some(SeatName::Creating(existing) | SeatName::Published(existing)) if existing == name
            )
        })?;
        Some(held.remove(index))
    }

    /// Ends the hold, answering the seats no new owner asked for, in release order.
    fn finish_holding(&mut self) -> Vec<SeatId> {
        self.held.take().unwrap_or_default()
    }

    pub(super) fn apply(&mut self, command: &Command) {
        match command {
            Command::CreateSeat { seat, name, .. } => {
                self.seats.insert(*seat, SeatName::Creating(name.clone()));
            }
            Command::DestroySeat { seat } => {
                let state = match self.seats.get(seat) {
                    Some(SeatName::Creating(_) | SeatName::CancelledCreation) => {
                        SeatName::CancelledCreation
                    }
                    _ => SeatName::Destroying,
                };
                self.seats.insert(*seat, state);
            }
            _ => {}
        }
    }

    pub(super) fn reconcile(&mut self, seats: &[SeatSnapshot]) {
        // Absence cannot acknowledge a creation: failed requests publish no result.
        // Destruction suppresses stale snapshots until the old seat disappears.
        self.seats.retain(|id, state| match state {
            SeatName::Creating(_) | SeatName::CancelledCreation => true,
            SeatName::Published(_) | SeatName::Destroying => {
                seats.iter().any(|seat| seat.seat == *id)
            }
        });
        for seat in seats {
            let state = self
                .seats
                .entry(seat.seat)
                .or_insert_with(|| SeatName::Published(seat.name.clone()));
            *state = match state {
                SeatName::Creating(_) | SeatName::Published(_) => {
                    SeatName::Published(seat.name.clone())
                }
                SeatName::CancelledCreation | SeatName::Destroying => SeatName::Destroying,
            };
        }
    }
}

/// Assigns this seat's keyboard focus to a window sink, or clears it.
///
/// Host sinks are refused because the host compositor controls host focus.
fn set_focus<T: LuaTexture>(seat: &Seat<T>, sink: Option<&Sink<T>>) -> mlua::Result<bool> {
    let target = match sink {
        Some(sink) => {
            match sink.window_id() {
                Some(id) => Some(id),
                // A host sink names a monitor, which has no focus target.
                None => return Ok(false),
            }
        }
        None => None,
    };

    if !seat.refresh() {
        return Ok(false);
    }
    seat.session.queue(Command::Focus {
        seat: seat.id,
        sink: target,
    });
    Ok(true)
}

/// Bridges this seat's clipboard and primary selection to the host desktop.
///
/// Only one seat is bridged at a time. Enabling this seat replaces the previous bridge. Disabling
/// an unbridged seat has no effect.
fn set_clipboard_bridge<T>(seat: &Seat<T>, bridged: bool) -> bool {
    if !seat.refresh() {
        return false;
    }
    let held = seat
        .known
        .borrow()
        .as_ref()
        .is_some_and(|known| known.clipboard_bridge);
    if held == bridged {
        return true;
    }

    seat.session.queue(Command::SetClipboardBridge {
        seat: bridged.then_some(seat.id),
    });
    true
}

#[cfg(target_os = "linux")]
fn symbol_for<T>(
    seat: &Seat<T>,
    key: u32,
    names: Option<&[ModifierName]>,
) -> mlua::Result<Option<u32>> {
    let modifiers = read_modifiers(names);
    Ok(seat
        .keymap()
        .and_then(|map| map.symbol(Keycode::from_evdev(key), &modifiers))
        .map(Keysym::raw))
}

#[cfg(windows)]
fn symbol_for<T>(
    seat: &Seat<T>,
    key: u32,
    names: Option<&[ModifierName]>,
) -> mlua::Result<Option<u32>> {
    Ok(character_for(seat, key, names)?.and_then(|text| {
        let mut chars = text.chars();
        let character = chars.next()?;
        chars
            .next()
            .is_none()
            .then_some(lunette_compositor::protocol::Keysym::from_char(character).raw())
    }))
}

#[cfg(target_os = "linux")]
fn character_for<T>(
    seat: &Seat<T>,
    key: u32,
    names: Option<&[ModifierName]>,
) -> mlua::Result<Option<String>> {
    let modifiers = read_modifiers(names);
    Ok(seat
        .keymap()
        .and_then(|map| map.character(Keycode::from_evdev(key), &modifiers)))
}

#[cfg(windows)]
fn character_for<T>(
    seat: &Seat<T>,
    key: u32,
    names: Option<&[ModifierName]>,
) -> mlua::Result<Option<String>> {
    Ok(seat
        .refresh()
        .then(|| {
            lunette_capture::windows::character(
                lunette_compositor::protocol::Keycode::from_evdev(key),
                &read_modifiers(names),
            )
        })
        .flatten())
}

/// Returns the key and modifiers that produce a character or keysym.
///
/// A string must contain one character; a number is treated as a keysym. Text entry uses
/// `sink:typeText`.
#[cfg(target_os = "linux")]
fn stroke_for<T: LuaTexture>(seat: &Seat<T>, wanted: &Value) -> mlua::Result<Option<Stroke>> {
    let Some(keymap) = seat.keymap() else {
        return Ok(None);
    };

    let stroke = match wanted {
        Value::Integer(raw) => u32::try_from(*raw)
            .ok()
            .and_then(|raw| keymap.stroke(Keysym::from_raw(raw))),
        Value::String(text) => {
            let text = text.to_str()?;
            let mut characters = text.chars();
            match (characters.next(), characters.next()) {
                (Some(character), None) => keymap.stroke_for(character),
                _ => {
                    return Err(mlua::Error::runtime(format!(
                        "lunette: '{}' is not a single character; a stroke produces one keysym, \
                         and sink:typeText is what enters text",
                        &*text
                    )));
                }
            }
        }
        other => {
            return Err(mlua::Error::runtime(format!(
                "lunette: strokeFor takes a character or a keysym, not a {}",
                other.type_name()
            )));
        }
    };

    Ok(stroke.map(|stroke| Stroke {
        keycode: stroke.key.evdev(),
        modifiers: named(&stroke.modifiers),
    }))
}

record! {
    /// A key and the modifiers to hold with it. Together they produce one keysym.
    struct Stroke {
        /// The evdev keycode `sink:key` takes.
        keycode: u32,
        modifiers: Vec<ModifierName>,
    }
}

/// A modifier set as the array of names Lua reads.
#[cfg(target_os = "linux")]
fn named(modifiers: &ModifierState) -> Vec<ModifierName> {
    modifiers.into_iter().copied().map(ModifierName).collect()
}

/// Converts modifier names to a modifier set. Converting each name refused any outside the set.
pub(crate) fn read_modifiers(names: Option<&[ModifierName]>) -> ModifierState {
    let mut modifiers = ModifierState::new();
    for name in names.unwrap_or_default() {
        modifiers.insert(name.0);
    }
    modifiers
}

/// The keymap a `lunette.newSeat` or `lunette.setKeymap` option table describes.
fn read_keymap(options: &Table) -> mlua::Result<KeymapConfig> {
    Ok(KeymapConfig {
        rules: options.get("rules")?,
        model: options.get("model")?,
        layout: options.get("layout")?,
        variant: options.get("variant")?,
        options: options.get("options")?,
    })
}

record! {
    /// What `lunette.newSeat` takes. `rules` through `options` are the RMLVO
    /// names libxkbcommon compiles a layout from; an absent one takes the
    /// system default.
    options NewSeat as SeatOptions {
        /// What clients see on `wl_seat.name`. It must be non-empty and unused by another seat.
        name: String,
        rules: Option<String>,
        model: Option<String>,
        layout: Option<String>,
        variant: Option<String>,
        options: Option<String>,
    }
}

record! {
    /// What `lunette.setKeymap` takes: the RMLVO names libxkbcommon compiles a layout from. An
    /// absent one keeps the desktop's.
    options SetKeymap as KeymapOptions {
        rules: Option<String>,
        model: Option<String>,
        layout: Option<String>,
        variant: Option<String>,
        options: Option<String>,
    }
}

record! {
    /// What `lunette.setKeyRepeat` takes.
    options KeyRepeat as KeyRepeatOptions {
        /// Seconds a key is held before it repeats.
        delay: f64,
        /// Repeats per second once a held key repeats. Zero turns repeating off.
        rate: f64,
    }
}
