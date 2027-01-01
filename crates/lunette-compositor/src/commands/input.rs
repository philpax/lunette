// SPDX-License-Identifier: GPL-3.0-only

//! Applies the seat and input commands.
//!
//! Each command resolves its [`SeatId`] before delivery. An unknown seat is
//! refused; it is not routed to another seat. The delivery itself runs
//! through WayVR's input methods on [`WayVRCompositor`], one seat's view of
//! the state, in `src/wayvr/client.rs`. This module adds what lunette's
//! commands need beyond them: per-seat hover, keyboard focus, explicit
//! modifier state, typing text through a synthetic layout, and continuous
//! scrolling.

use std::{error::Error, fmt, sync::Arc};

use glam::{DVec2, Vec2};
use smithay::{
    backend::input::{Axis, AxisSource},
    input::{Seat, keyboard::KeyboardTarget, pointer::AxisFrame},
    reexports::wayland_server::protocol::wl_surface::WlSurface,
    utils::SERIAL_COUNTER,
};
use tracing::{debug, info, warn};

use crate::{
    keymap::{self, Keymap, XKB_KEYCODE_OFFSET},
    protocol::{
        DEFAULT_SEAT, KeyboardConfig, Keycode, KeymapConfig, KeymapText, ModifierState, PixelPoint,
        PointerButton, RepeatPolicy, ScrollAxis, ScrollDelta, SeatId, SinkId,
    },
    seat::{self, MouseState},
    type_text::{self, TypePlan, TypeStep},
    wayvr::{
        client::WayVRCompositor,
        comp::Application,
        hit_test::{self, WvrHitTarget},
    },
};

impl Application {
    pub(crate) fn create_seat(&mut self, seat: SeatId, name: &str, keyboard: &KeyboardConfig) {
        match self.seats.create(
            &mut self.seat_state,
            &self.display_handle,
            seat,
            name,
            keyboard,
            &self.config.keymap_defaults,
        ) {
            Ok(entry) => {
                info!(seat = %entry.id(), name, "a seat was created");
                self.touch();
            }
            Err(error) => warn!(%error, "could not create a seat"),
        }
    }

    /// The compositor forwards every key event. Binding policy belongs to Lua,
    /// and the compositor must not swallow a key before the configuration sees
    /// it.
    pub(crate) fn press_key(&mut self, seat: SeatId, key: Keycode, pressed: bool) {
        if self.seats.get(seat).is_none() {
            warn!(%seat, "a key was addressed to a seat that does not exist");
            return;
        }
        let key = xkb_keycode(key);
        let wire = if pressed {
            self.act_with_keyboard(seat)
        } else {
            self.release_wire(seat, key)
        };
        if let Some(mut compositor) = self.seat_view(wire) {
            compositor.send_key(key, pressed);
        }
        self.touch();
    }

    /// A key sent to a seat without focus reaches no client.
    pub(crate) fn set_focus(&mut self, seat: SeatId, sink: Option<SinkId>) {
        if let Some(sink) = sink
            && self.windows.by_sink(sink).is_none()
        {
            debug!(%sink, "focus was asked for a sink that is already gone");
            return;
        }
        let Some(entry) = self.seats.get_mut(seat) else {
            warn!(%seat, "focus was addressed to a seat that does not exist");
            return;
        };
        entry.set_focus(sink);
        self.apply_focus(seat);
    }

    /// Updates the modifier mask without synthesising key presses, which would
    /// misreport the state and send unsolicited key events.
    pub(crate) fn set_modifiers(&mut self, seat: SeatId, modifiers: &ModifierState) {
        if self.seats.get(seat).is_none() {
            warn!(%seat, "modifiers were addressed to a seat that does not exist");
            return;
        }
        for wire in self.modifier_wires(seat, modifiers) {
            self.apply_modifiers_on(wire, modifiers);
        }
        self.touch();
    }

    /// Updates the modifier mask of one `wl_keyboard`.
    pub(crate) fn apply_modifiers_on(&mut self, wire: SeatId, modifiers: &ModifierState) {
        let Some(handle) = self.seats.get(wire).map(|entry| entry.seat().clone()) else {
            return;
        };
        if let Some(mut compositor) = self.seat_view(wire) {
            compositor.apply_modifiers(&handle, modifiers);
        }
    }

    /// Types text the seat's layout may not be able to express.
    ///
    /// This method may upload a synthetic layout and attempts to restore the
    /// seat's layout before it returns. Do not interleave it with key events on
    /// the same seat.
    ///
    /// After a failure while typing, the method attempts to restore any
    /// synthetic layout already loaded. If that restore fails, the synthetic
    /// layout remains tracked, so later requests can repair it before native
    /// typing.
    pub(crate) fn type_text(&mut self, seat: SeatId, text: &str) {
        if self.seats.get(seat).is_none() {
            warn!(%seat, "text was addressed to a seat that does not exist");
            return;
        }
        let seat = self.act_with_keyboard(seat);
        let Some(entry) = self.seats.get(seat) else {
            return;
        };
        let handle = entry.seat().clone();
        let original = Arc::clone(entry.keymap().text());
        let held = seat::held(entry.seat_keyboard.modifier_state());

        // Track smithay's actual layout, including one left by a failed restore,
        // so native chunks are not typed against a stale synthetic layout.
        let mut loaded: Option<Arc<KeymapText>> = entry.uploaded().map(Arc::clone);

        let plan = match type_text::plan(text, entry.keymap(), type_text::SPARE_KEYCODES) {
            Ok(plan) => (!plan.is_empty()).then_some(plan),
            Err(error) => {
                warn!(%seat, %error, "text could not be typed");
                None
            }
        };

        // A failed restore can leave a synthetic layout loaded even when this
        // request produces no typing plan, so keep running to repair it.
        if plan.is_none() && loaded.is_none() {
            return;
        }

        let Some(mut compositor) = self.seat_view(seat) else {
            return;
        };

        for chunk in plan.iter().flat_map(TypePlan::chunks) {
            let wanted = chunk.keymap().map(|text| Arc::new(text.clone()));
            if loaded != wanted {
                let text = wanted.as_deref().unwrap_or(&original);
                match compositor.upload_keymap(text) {
                    Ok(()) => loaded = wanted,
                    Err(error) => {
                        warn!(%seat, %error, "a layout could not be uploaded while typing");
                        break;
                    }
                }
            }

            for step in chunk.steps() {
                match step {
                    TypeStep::Modifiers(modifiers) => {
                        compositor.apply_modifiers(&handle, modifiers);
                    }
                    TypeStep::Tap(key) => compositor.tap(*key),
                }
            }
        }

        if loaded.is_some() {
            match compositor.upload_keymap(&original) {
                Ok(()) => loaded = None,
                Err(error) => {
                    warn!(%seat, %error, "the seat's own layout could not be restored");
                }
            }
        }

        compositor.apply_modifiers(&handle, &held);
        if let Some(entry) = self.seats.get_mut(seat) {
            entry.set_uploaded(loaded);
        }
        self.touch();
    }

    /// Sends pointer and keyboard leave events before destroying the seat.
    /// Removing the keyboard capability alone does not send `wl_keyboard.leave`.
    pub(crate) fn destroy_seat(&mut self, seat: SeatId) {
        if self.seats.get(seat).is_none() {
            warn!(%seat, "a destroy was asked for a seat that does not exist");
            return;
        }

        self.cancel_drag(seat);
        // What the seat holds down goes with it, unless another seat carries it.
        if self.seats.lent().pointer == Some(seat) {
            self.release_buttons(seat);
        }
        if self.seats.lent().keyboard == Some(seat) {
            self.release_keys(seat);
        }
        self.move_pointer(seat, None);
        self.set_focus(seat, None);
        match self.seats.destroy(&self.display_handle, seat) {
            Ok(()) => {
                info!(%seat, "a seat was destroyed");
                self.touch();
            }
            Err(error) => warn!(%error, "could not destroy a seat"),
        }
    }

    /// Hands a seat to a new owner, keeping its global so that clients keep
    /// the objects they bound to it.
    ///
    /// Buttons are released before the pointer leaves and keys before the
    /// keyboard does, so each client that saw a press sees its release. A
    /// replacement keyboard is uploaded in place; one whose layout does not
    /// compile is refused and the seat keeps its own.
    pub(crate) fn reset_seat(&mut self, seat: SeatId, keyboard: Option<&KeyboardConfig>) {
        if self.seats.get(seat).is_none() {
            warn!(%seat, "a reset was asked for a seat that does not exist");
            return;
        }

        self.cancel_drag(seat);
        self.release_buttons(seat);
        self.move_pointer(seat, None);
        self.release_keys(seat);
        self.set_modifiers(seat, &ModifierState::new());
        self.set_focus(seat, None);
        if let Some(keyboard) = keyboard {
            self.replace_keyboard(seat, keyboard);
        }
        info!(%seat, "a seat was reset for a new owner");
        self.touch();
    }

    fn release_buttons(&mut self, seat: SeatId) {
        let held = self
            .seats
            .get_mut(seat)
            .map(seat::SeatEntry::take_pressed)
            .unwrap_or_default();
        if held.is_empty() {
            return;
        }
        let wire = self.pointer_wire(seat);
        if let Some(mut compositor) = self.seat_view(wire) {
            for button in held {
                compositor.send_pointer_button(button, false);
            }
        }
    }

    fn release_keys(&mut self, seat: SeatId) {
        self.release_keys_on(seat);
        if self.seats.lent().keyboard == Some(seat) {
            self.release_keys_on(DEFAULT_SEAT);
        }
    }

    fn release_keys_on(&mut self, wire: SeatId) {
        let Some(keyboard) = self
            .seats
            .get(wire)
            .map(|entry| entry.seat_keyboard.clone())
        else {
            return;
        };
        // Sorted so the releases arrive in an order a test can state.
        let mut held: Vec<u32> = keyboard
            .pressed_keys()
            .into_iter()
            .map(|key| key.raw())
            .collect();
        held.sort_unstable();
        if let Some(mut compositor) = self.seat_view(wire) {
            for key in held {
                compositor.send_key(key, false);
            }
        }
    }

    /// Replaces a seat's layout and repeat policy without replacing its
    /// keyboard, so every bound `wl_keyboard` receives the new keymap.
    fn replace_keyboard(&mut self, seat: SeatId, keyboard: &KeyboardConfig) {
        if !self.replace_layout(seat, &keyboard.keymap) {
            return;
        }
        if let Some(entry) = self.seats.get_mut(seat) {
            entry.set_configured(keyboard.keymap.clone());
            entry
                .seat_keyboard
                .change_repeat_info(keyboard.repeat.rate.get(), keyboard.repeat.delay.millis());
        }
    }

    /// Chooses the keymap seats resolve their absent names from, and gives each
    /// seat whose keymap changes its new one. A choice that does not compile is
    /// refused, so that it cannot keep a later seat from being made.
    pub(crate) fn set_keymap_choice(&mut self, chosen: KeymapConfig) {
        let defaults = self.config.keymap_defaults.chosen(&chosen);
        if let Err(error) = Keymap::compile(&KeymapConfig::default(), &defaults) {
            warn!(%error, "the chosen keymap stays as it was, because the new one does not compile");
            return;
        }
        self.seats.choose_keymap(chosen);
        let seats: Vec<(SeatId, KeymapConfig)> = self
            .seats
            .iter()
            .map(|entry| (entry.id(), entry.configured().clone()))
            .collect();
        for (seat, configured) in seats {
            self.replace_layout(seat, &configured);
        }
        info!("the chosen keymap changed");
        self.touch();
    }

    /// Compiles a seat's names against the defaults and the chosen keymap, and
    /// uploads the result when it differs from the seat's keymap. Answers false
    /// when the seat keeps a keymap that differs from the names.
    fn replace_layout(&mut self, seat: SeatId, names: &KeymapConfig) -> bool {
        let defaults = self
            .config
            .keymap_defaults
            .chosen(self.seats.chosen_keymap());
        let resolved = keymap::resolve(names, &defaults);
        let compiled = match Keymap::compile_resolved(&resolved) {
            Ok(compiled) => compiled,
            Err(error) => {
                warn!(%seat, %error, "the seat keeps its layout, because the new one does not compile");
                return false;
            }
        };
        let unchanged = self.seats.get(seat).is_some_and(|entry| {
            entry.uploaded().is_none() && entry.keymap().text() == compiled.text()
        });
        if unchanged {
            return true;
        }
        let Some(mut compositor) = self.seat_view(seat) else {
            return false;
        };
        if let Err(error) = compositor.upload_keymap(compiled.text()) {
            warn!(%seat, %error, "the seat keeps its layout, because the new one was refused");
            return false;
        }
        if let Some(entry) = self.seats.get_mut(seat) {
            entry.replace_keymap(compiled);
        }
        true
    }

    /// Replaces a seat's repeat policy in place.
    pub(crate) fn set_repeat(&mut self, seat: SeatId, repeat: RepeatPolicy) {
        let Some(keyboard) = self
            .seats
            .get(seat)
            .map(|entry| entry.seat_keyboard.clone())
        else {
            warn!(%seat, "a repeat policy was addressed to a seat that does not exist");
            return;
        };
        keyboard.change_repeat_info(repeat.rate.get(), repeat.delay.millis());
        self.touch();
    }

    /// Moves the seat's pointer onto a sink, or withdraws it.
    ///
    /// The relative motion is the distance from the seat's last position on the
    /// same window, and nothing when the pointer arrives from elsewhere, as
    /// upstream's `get_mouse_relative` has it.
    pub(crate) fn move_pointer(&mut self, seat: SeatId, target: Option<(SinkId, PixelPoint)>) {
        let Some(previous) = self.seats.get(seat).map(seat::SeatEntry::mouse) else {
            warn!(%seat, "input was addressed to a seat that does not exist");
            return;
        };

        let hovered = target.and_then(|(sink, position)| {
            Some(MouseState {
                hovered: self.windows.by_sink(sink)?.id,
                position,
            })
        });
        let delta = match (previous, hovered) {
            (Some(previous), Some(hovered)) if previous.hovered == hovered.hovered => DVec2::new(
                hovered.position.x - previous.position.x,
                hovered.position.y - previous.position.y,
            ),
            _ => DVec2::ZERO,
        };
        let now = self.elapsed();
        let moved = self
            .seats
            .get_mut(seat)
            .is_some_and(|entry| entry.set_mouse(hovered, now));

        if let Some(wire) = self.route_motion(seat, moved) {
            self.send_motion(wire, target, delta);
        }
    }

    /// Moves the pointer of one `wl_seat`.
    pub(crate) fn send_motion(
        &mut self,
        wire: SeatId,
        target: Option<(SinkId, PixelPoint)>,
        delta: DVec2,
    ) {
        let focus = target.and_then(|(sink, position)| self.focus_at(sink, position));
        let global_pos = target.map_or(DVec2::new(-1.0, -1.0), |(_, position)| {
            DVec2::new(position.x, position.y)
        });

        if let Some(mut compositor) = self.seat_view(wire) {
            compositor.send_mouse_move(focus, global_pos, delta, delta);
        }
    }

    /// Returns the pointer target and its origin for the given point. smithay
    /// subtracts the origin for surface-local coordinates, so popup and
    /// subsurface events use their own frame.
    fn focus_at(&self, sink: SinkId, position: PixelPoint) -> Option<(WlSurface, Vec2)> {
        let window = self.windows.by_sink(sink)?;
        let toplevel = window.toplevel.wl_surface().clone();

        let size = window.size();
        let surface_origin = window.surface_origin();
        let context = hit_test::build_hit_context(
            &toplevel,
            &self.popup_manager,
            [size.width, size.height],
            surface_origin,
        );

        #[expect(
            clippy::cast_possible_truncation,
            reason = "upstream's hit test works in f32, which is exact for any point on a window"
        )]
        let client_pos = Vec2::new(position.x as f32, position.y as f32);

        match context.hit_target_at(client_pos)? {
            WvrHitTarget::Toplevel { .. } => {
                let origin = Vec2::new(surface_origin.x as f32, surface_origin.y as f32);
                Some((toplevel, origin))
            }
            WvrHitTarget::Surface {
                surface, origin, ..
            }
            | WvrHitTarget::Popup {
                surface, origin, ..
            } => Some((surface, origin)),
        }
    }

    /// Presses or releases a button over a sink.
    ///
    /// A press needs the seat's pointer over the sink. A release is also
    /// accepted on the sink the button was pressed on, wherever the pointer
    /// has moved since: the pressed client holds the pointer until the
    /// release, and a drag drops on it.
    pub(crate) fn press_button(
        &mut self,
        seat: SeatId,
        sink: SinkId,
        button: PointerButton,
        pressed: bool,
    ) {
        let window = self.windows.by_sink(sink).map(|window| window.id);
        let held_here = !pressed
            && window.is_some_and(|window| {
                self.seats
                    .get(seat)
                    .is_some_and(|entry| entry.pressed_on(button, window))
            });
        let what = if pressed {
            "a button was pressed"
        } else {
            "a button was released"
        };
        if !held_here && !self.pointer_over(seat, sink, what) {
            return;
        }
        let wire = if pressed {
            let Some(wire) = self.act_with_pointer(seat) else {
                return;
            };
            self.close_popups_of_other_seats(wire);
            wire
        } else {
            // Another seat acts through the default seat, so the press that this
            // release belongs to was never delivered.
            if seat == DEFAULT_SEAT && self.pointer_holder() != seat {
                return;
            }
            self.pointer_wire(seat)
        };
        if let (Some(window), Some(entry)) = (window, self.seats.get_mut(seat)) {
            entry.remember_press(button, window, pressed);
        }
        if let Some(mut compositor) = self.seat_view(wire) {
            compositor.send_pointer_button(button, pressed);
        }
        if !pressed {
            self.settle_pointer(seat);
        }
    }

    /// Sends one axis event in one `wl_pointer.frame`. A diagonal delta uses a
    /// separate call for each axis, so clients accumulate the components.
    ///
    /// Continuous and discrete deltas remain distinct. Clients use the
    /// difference for kinetic scrolling. A discrete delta carries both a
    /// distance and a step count, because clients older than version 5 receive
    /// `wl_pointer.axis` only.
    pub(crate) fn scroll(
        &mut self,
        seat: SeatId,
        sink: SinkId,
        axis: ScrollAxis,
        delta: ScrollDelta,
    ) {
        if !self.pointer_over(seat, sink, "a scroll was sent") {
            return;
        }
        let Some(wire) = self.act_with_pointer(seat) else {
            return;
        };
        let Some(mut compositor) = self.seat_view(wire) else {
            return;
        };

        match delta {
            ScrollDelta::Continuous(distance) => {
                compositor.send_pointer_axis_continuous(axis, distance);
            }
            ScrollDelta::Discrete(steps) => {
                // smithay accumulates the v120 units and emits `axis_discrete`
                // for a client older than version 8. A partial detent is
                // preserved; it is not rounded away.
                let v120 = steps.saturating_mul(V120_PER_DETENT);
                compositor.send_pointer_axis_wheel_raw(match axis {
                    ScrollAxis::Vertical => WheelDelta { x: 0, y: v120 },
                    ScrollAxis::Horizontal => WheelDelta { x: v120, y: 0 },
                });
            }
        }
    }

    /// Whether the seat's pointer is over the named sink. The sink must be the
    /// surface currently under this seat's pointer; another seat's pointer
    /// does not qualify.
    fn pointer_over(&self, seat: SeatId, sink: SinkId, what: &'static str) -> bool {
        let Some(entry) = self.seats.get(seat) else {
            warn!(%seat, "input was addressed to a seat that does not exist");
            return false;
        };

        let Some(window) = self.windows.by_sink(sink).map(|window| window.id) else {
            debug!(%sink, "{what} over a sink that is already gone");
            return false;
        };

        match entry.mouse() {
            Some(mouse) if mouse.hovered == window => true,
            _ => {
                warn!(
                    %seat,
                    %sink,
                    "{what} over a sink the seat's pointer is not on; move it first"
                );
                false
            }
        }
    }

    /// Takes the named seat's view of the state, which the input methods run
    /// against, with the compositor clock read once for its timestamps.
    pub(crate) fn seat_view(&mut self, seat: SeatId) -> Option<WayVRCompositor<'_>> {
        let entry = self.seats.get(seat)?;
        let seat_keyboard = entry.seat_keyboard.clone();
        let seat_pointer = entry.seat_pointer.clone();
        let millis = self.millis();
        let micros = u64::try_from(self.elapsed().as_micros()).unwrap_or(u64::MAX);

        Some(WayVRCompositor {
            state: self,
            seat_keyboard,
            seat_pointer,
            serial_counter: &SERIAL_COUNTER,
            millis,
            micros,
        })
    }
}

impl WayVRCompositor<'_> {
    /// Routes all keymap changes through one path so the tracked layout stays
    /// synchronized with smithay's keyboard. Tests can inject a failure here
    /// because smithay normally rejects only an invalid layout, which the
    /// generator does not produce.
    fn upload_keymap(&mut self, text: &KeymapText) -> Result<(), KeymapUploadError> {
        #[cfg(any(test, feature = "test-fakes"))]
        if self.state.take_upload_failure() {
            return Err(KeymapUploadError::Injected);
        }

        self.set_keymap(text)
    }

    /// The press and release use different serials because a serial identifies
    /// an event. Reusing one would make them indistinguishable when a client
    /// quotes it back.
    fn tap(&mut self, key: Keycode) {
        self.send_key(xkb_keycode(key), true);
        self.send_key(xkb_keycode(key), false);
    }

    /// smithay updates its own modifier state without notifying the focused
    /// surface, so this sends the update separately.
    fn apply_modifiers(&mut self, handle: &Seat<Application>, modifiers: &ModifierState) {
        let keyboard = &self.seat_keyboard;
        if keyboard.set_modifier_state(seat::modifiers_state(modifiers)) == 0 {
            return;
        }
        if let Some(focus) = keyboard.current_focus() {
            let serial = self.serial_counter.next_serial();
            KeyboardTarget::modifiers(
                &focus,
                handle,
                self.state,
                keyboard.modifier_state(),
                serial,
            );
        }
    }

    /// A thumbstick has no release event, so `AxisSource::Finger` cannot
    /// represent its lifecycle, and a continuous scroll is reported as
    /// `AxisSource::Continuous`.
    fn send_pointer_axis_continuous(&mut self, axis: ScrollAxis, distance: f64) {
        let axis = match axis {
            ScrollAxis::Vertical => Axis::Vertical,
            ScrollAxis::Horizontal => Axis::Horizontal,
        };
        let frame = AxisFrame::new(self.millis)
            .source(AxisSource::Continuous)
            .value(axis, distance);

        self.seat_pointer.axis(self.state, frame);
        self.seat_pointer.frame(self.state);
    }
}

/// What `wl_pointer.axis_value120` counts per wheel detent.
const V120_PER_DETENT: i32 = 120;

/// A wheel movement on each axis, in `wl_pointer.axis_value120` units, where
/// one detent is 120.
///
/// Upstream's `hid::WheelDelta` carries the same values as `f32`.
pub(crate) struct WheelDelta {
    pub(crate) x: i32,
    pub(crate) y: i32,
}

/// The XKB keycode for an evdev keycode, which upstream's `send_key` takes.
fn xkb_keycode(key: Keycode) -> u32 {
    key.evdev().saturating_add(XKB_KEYCODE_OFFSET)
}

/// Describes a keymap upload failure.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum KeymapUploadError {
    /// Keeps smithay's diagnostic as text because its error type is not comparable.
    Refused { message: String },
    #[cfg(any(test, feature = "test-fakes"))]
    Injected,
}

impl fmt::Display for KeymapUploadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Refused { message } => write!(f, "keymap: smithay refused a layout: {message}"),
            #[cfg(any(test, feature = "test-fakes"))]
            Self::Injected => f.write_str("keymap: a test asked this upload to fail"),
        }
    }
}

impl Error for KeymapUploadError {}
