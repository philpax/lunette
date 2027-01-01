// SPDX-License-Identifier: MIT

//! These tests verify that a client which binds only the default seat, as
//! Chromium does, takes input from every seat.
//!
//! Such a client hears another seat through the default one. The default seat
//! is also the mouse's, so the tests cover which of them has it, and that the
//! mouse gets its hover and its focus back. The clients that know every seat are
//! the control: nothing they hear changes.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use std::time::Duration;

use harness::WINDOW_SIZE;
use lunette_compositor::{
    test_client::{PointerEvent, TestClient},
    testing::TestCompositor,
};
use lunette_protocol::{
    Command, DEFAULT_SEAT, KeyModifier, KeyboardConfig, Keycode, KeymapConfig, ModifierState,
    PixelPoint, PixelSize, PointerButton, SeatCursor, SeatId, SeatSnapshot, SinkId,
};
use pretty_assertions::assert_eq;
use wayland_client::protocol::{wl_keyboard::WlKeyboard, wl_pointer::WlPointer};

const MOUSE: SeatId = DEFAULT_SEAT;
const LASER: SeatId = match SeatId::new(2) {
    Some(seat) => seat,
    None => unreachable!(),
};
const OTHER_LASER: SeatId = match SeatId::new(3) {
    Some(seat) => seat,
    None => unreachable!(),
};
const KEY_A: Keycode = Keycode::from_evdev(30);
const LEFT: u32 = 0x110;
const REST: Duration = Duration::from_millis(600);

/// A window whose client knows only the default seat, and one whose client
/// knows them all.
struct Fixture {
    compositor: TestCompositor,
    single: TestClient,
    single_sink: SinkId,
    single_pointer: WlPointer,
    single_keyboard: WlKeyboard,
    full: TestClient,
    full_sink: SinkId,
    /// The full client's objects on the default seat and on the laser's.
    full_mouse: WlPointer,
    full_mouse_keyboard: WlKeyboard,
    full_laser: WlPointer,
}

impl Fixture {
    fn new() -> Self {
        let mut compositor = TestCompositor::new();
        // It connects and binds before the other seats exist, and binds no more.
        let mut single = open_window(&mut compositor);
        let single_pointer = single.open_pointer_for(&mut compositor, "lunette");
        let single_keyboard = single.open_keyboard_for(&mut compositor, "lunette");
        for (seat, name) in [(LASER, "laser"), (OTHER_LASER, "other")] {
            compositor.send(Command::CreateSeat {
                seat,
                name: name.to_owned(),
                keyboard: Box::new(KeyboardConfig {
                    keymap: KeymapConfig {
                        layout: Some("us".to_owned()),
                        ..KeymapConfig::default()
                    },
                    ..KeyboardConfig::default()
                }),
            });
        }
        compositor.step();
        let mut full = open_window(&mut compositor);
        let full_mouse = full.open_pointer_for(&mut compositor, "lunette");
        let full_mouse_keyboard = full.open_keyboard_for(&mut compositor, "lunette");
        let full_laser = full.open_pointer_for(&mut compositor, "laser");
        let windows = compositor.snapshot().windows.clone();
        let mut fixture = Self {
            compositor,
            single,
            single_sink: windows[0].sink,
            single_pointer,
            single_keyboard,
            full,
            full_sink: windows[1].sink,
            full_mouse,
            full_mouse_keyboard,
            full_laser,
        };
        fixture.compositor.advance_clock(REST);
        fixture
    }

    fn settle(&mut self) {
        self.single.settle_quiet(&mut self.compositor);
        self.full.settle_quiet(&mut self.compositor);
    }

    fn point(&mut self, seat: SeatId, sink: SinkId, x: f64) {
        self.compositor.send(Command::Pointer {
            seat,
            sink,
            position: PixelPoint::new(x, 10.0),
        });
        self.settle();
    }

    fn button(&mut self, seat: SeatId, sink: SinkId, pressed: bool) {
        self.compositor.send(Command::Button {
            seat,
            sink,
            button: PointerButton::Left,
            pressed,
        });
        self.settle();
    }

    fn focus(&mut self, seat: SeatId, sink: Option<SinkId>) {
        self.compositor.send(Command::Focus { seat, sink });
        self.settle();
    }

    fn key(&mut self, seat: SeatId, pressed: bool) {
        self.compositor.send(Command::Key {
            seat,
            key: KEY_A,
            pressed,
        });
        self.settle();
    }

    fn seat(&self, seat: SeatId) -> SeatSnapshot {
        self.compositor
            .snapshot()
            .seats
            .iter()
            .find(|entry| entry.seat == seat)
            .expect("the seat exists")
            .clone()
    }

    fn single_buttons(&self) -> Vec<(u32, bool)> {
        self.single.driver().buttons(&self.single_pointer)
    }

    /// Whether the pointer is on its client's window.
    fn hovers(client: &TestClient, pointer: &WlPointer) -> bool {
        client
            .driver()
            .events(pointer)
            .iter()
            .rev()
            .find_map(|event| match event {
                PointerEvent::Enter { .. } => Some(true),
                PointerEvent::Leave { .. } => Some(false),
                _ => None,
            })
            .unwrap_or(false)
    }

    fn single_hovered(&self) -> bool {
        Self::hovers(&self.single, &self.single_pointer)
    }

    fn mouse_on_full(&self) -> bool {
        Self::hovers(&self.full, &self.full_mouse)
    }
}

fn open_window(compositor: &mut TestCompositor) -> TestClient {
    let mut client = TestClient::connect(compositor);
    client.open_toplevel(compositor);
    client.attach_buffer(compositor, WINDOW_SIZE);
    client
}

#[test]
fn a_client_that_knows_one_seat_is_clicked_scrolled_and_typed_into_by_another() {
    let mut fixture = Fixture::new();
    let sink = fixture.single_sink;
    fixture.point(LASER, sink, 20.0);
    assert!(fixture.single_hovered());
    fixture.button(LASER, sink, true);
    fixture.button(LASER, sink, false);
    assert_eq!(fixture.single_buttons(), [(LEFT, true), (LEFT, false)]);

    fixture.focus(LASER, Some(sink));
    fixture.key(LASER, true);
    fixture.key(LASER, false);
    let keyboard = fixture.single_keyboard.clone();
    assert_eq!(
        fixture.single.driver().keys(&keyboard),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)]
    );
    fixture.compositor.send(Command::TypeText {
        seat: LASER,
        text: "é".to_owned(),
    });
    fixture.settle();
    assert!(
        fixture.single.driver().keys(&keyboard).len() > 2,
        "text reaches it as well"
    );
}

#[test]
fn a_client_that_knows_the_seat_hears_it_directly() {
    let mut fixture = Fixture::new();
    let sink = fixture.full_sink;
    fixture.point(LASER, sink, 20.0);
    fixture.button(LASER, sink, true);
    fixture.button(LASER, sink, false);
    let (laser, mouse) = (fixture.full_laser.clone(), fixture.full_mouse.clone());
    assert_eq!(
        fixture.full.driver().buttons(&laser),
        [(LEFT, true), (LEFT, false)]
    );
    assert_eq!(fixture.full.driver().events(&mouse), []);
}

#[test]
fn the_mouse_gets_its_hover_back_when_the_controller_leaves() {
    let mut fixture = Fixture::new();
    let (single, full) = (fixture.single_sink, fixture.full_sink);
    fixture.point(MOUSE, full, 5.0);
    fixture.point(LASER, single, 20.0);
    assert!(
        fixture.mouse_on_full() && !fixture.single_hovered(),
        "a controller's movement does not take the seat from a mouse in use"
    );

    fixture.compositor.advance_clock(REST);
    fixture.point(LASER, single, 21.0);
    assert!(
        !fixture.mouse_on_full() && fixture.single_hovered(),
        "and takes it from one at rest"
    );
    fixture.point(MOUSE, full, 5.0);
    assert!(
        fixture.single_hovered(),
        "a mouse that did not move is at rest"
    );

    fixture
        .compositor
        .send(Command::PointerLeave { seat: LASER });
    fixture.settle();
    assert!(fixture.mouse_on_full() && !fixture.single_hovered());

    fixture.point(LASER, single, 22.0);
    fixture.point(MOUSE, full, 6.0);
    assert!(
        fixture.mouse_on_full() && !fixture.single_hovered(),
        "the mouse takes it back by moving"
    );
}

#[test]
fn a_press_takes_the_seat_and_keeps_it_until_the_release() {
    let mut fixture = Fixture::new();
    let (single, full) = (fixture.single_sink, fixture.full_sink);
    fixture.point(MOUSE, full, 5.0);
    fixture.point(LASER, single, 20.0);
    fixture.button(LASER, single, true);
    assert_eq!(fixture.single_buttons(), [(LEFT, true)], "at once");

    fixture.point(MOUSE, full, 6.0);
    fixture.button(MOUSE, full, true);
    fixture.button(MOUSE, full, false);
    let mouse = fixture.full_mouse.clone();
    assert_eq!(
        fixture.full.driver().buttons(&mouse),
        [],
        "the mouse waits, so neither press is torn in two"
    );
    fixture.button(LASER, single, false);
    assert_eq!(fixture.single_buttons(), [(LEFT, true), (LEFT, false)]);

    fixture.point(MOUSE, full, 7.0);
    fixture.button(MOUSE, full, true);
    fixture.button(LASER, single, true);
    fixture.button(LASER, single, false);
    fixture.button(MOUSE, full, false);
    assert_eq!(
        fixture.full.driver().buttons(&mouse),
        [(LEFT, true), (LEFT, false)]
    );
    assert_eq!(
        fixture.single_buttons().len(),
        2,
        "and a controller waits for the mouse in the same way"
    );
}

#[test]
fn a_second_controller_takes_the_seat_with_a_press() {
    let mut fixture = Fixture::new();
    let single = fixture.single_sink;
    fixture.point(LASER, single, 20.0);
    fixture.point(OTHER_LASER, single, 90.0);
    fixture.button(OTHER_LASER, single, true);
    fixture.button(OTHER_LASER, single, false);
    let pointer = fixture.single_pointer.clone();
    let events = fixture.single.driver().events(&pointer);
    let press = events
        .iter()
        .position(|event| matches!(event, PointerEvent::Button { pressed: true, .. }))
        .expect("the press arrived");
    assert!(
        events[..press]
            .iter()
            .rev()
            .any(|event| matches!(event, PointerEvent::Motion { x, .. } if *x == 90.0)),
        "the press lands where the second controller points: {events:?}"
    );
}

#[test]
fn the_keyboard_focus_goes_to_whoever_acts_and_comes_back() {
    let mut fixture = Fixture::new();
    let (single, full) = (fixture.single_sink, fixture.full_sink);
    fixture.focus(MOUSE, Some(full));
    fixture.compositor.send(Command::Modifiers {
        seat: MOUSE,
        modifiers: [KeyModifier::Control].into_iter().collect(),
    });
    fixture.focus(LASER, Some(single));
    assert_eq!(
        fixture.seat(MOUSE).modifiers,
        ModifierState::new(),
        "a modifier that the mouse's user holds is not the controller's"
    );
    fixture.key(LASER, true);
    let (one, all) = (
        fixture.single_keyboard.clone(),
        fixture.full_mouse_keyboard.clone(),
    );
    // The mouse's seat types while the controller still has a key down.
    fixture.key(LASER, false);
    fixture.key(MOUSE, true);
    fixture.key(MOUSE, false);
    assert_eq!(
        fixture.single.driver().keys(&one),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)]
    );
    assert_eq!(
        fixture.full.driver().keys(&all),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)],
        "a key goes where its own seat has its focus"
    );

    fixture.key(LASER, true);
    fixture.key(LASER, false);
    assert_eq!(fixture.single.driver().keys(&one).len(), 4, "and back");
    fixture.focus(LASER, None);
    assert_eq!(
        fixture.full.driver().keyboard_focus(&all),
        fixture.full.surface_id(),
        "the default seat returns to its own focus"
    );
}

#[test]
fn a_cursor_is_reported_for_the_seat_that_acts() {
    let mut fixture = Fixture::new();
    let single = fixture.single_sink;
    fixture.point(LASER, single, 20.0);
    let surface = fixture
        .single
        .open_plain_surface(&mut fixture.compositor, PixelSize::new(16, 16));
    let pointer = fixture.single_pointer.clone();
    fixture
        .single
        .set_cursor(&mut fixture.compositor, &pointer, Some(&surface), (1, 1));
    fixture.settle();
    assert!(matches!(fixture.seat(LASER).cursor, SeatCursor::Image(_)));
    assert_eq!(fixture.seat(MOUSE).cursor, SeatCursor::Default);
}

#[test]
fn a_seat_that_goes_leaves_nothing_held() {
    let mut fixture = Fixture::new();
    let (single, full) = (fixture.single_sink, fixture.full_sink);
    fixture.point(MOUSE, full, 5.0);
    fixture.compositor.advance_clock(REST);
    fixture.point(LASER, single, 20.0);
    fixture.button(LASER, single, true);
    fixture.focus(LASER, Some(single));
    fixture.key(LASER, true);
    fixture
        .compositor
        .send(Command::DestroySeat { seat: LASER });
    fixture.settle();
    assert_eq!(fixture.single_buttons(), [(LEFT, true), (LEFT, false)]);
    let keyboard = fixture.single_keyboard.clone();
    assert_eq!(
        fixture.single.driver().keys(&keyboard),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)]
    );
    assert!(fixture.mouse_on_full(), "the mouse has its seat back");
}

#[test]
fn a_window_that_closes_under_a_press_does_not_keep_the_mouse() {
    let mut fixture = Fixture::new();
    let (single, full) = (fixture.single_sink, fixture.full_sink);
    fixture.point(MOUSE, full, 5.0);
    fixture.point(LASER, single, 20.0);
    fixture.button(LASER, single, true);
    fixture.single.close_toplevel(&mut fixture.compositor);
    fixture.settle();
    fixture.point(MOUSE, full, 6.0);
    fixture.button(MOUSE, full, true);
    fixture.button(MOUSE, full, false);
    let mouse = fixture.full_mouse.clone();
    assert_eq!(
        fixture.full.driver().buttons(&mouse),
        [(LEFT, true), (LEFT, false)]
    );
}
