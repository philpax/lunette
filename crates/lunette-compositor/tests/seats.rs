// SPDX-License-Identifier: MIT

//! These tests verify that each `wl_seat` keeps independent pointer and keyboard state.
//!
//! Seat names let clients distinguish protocol objects. Pointer position and hover, cursor images,
//! keyboard focus, and modifiers remain scoped to their seat. Input targets the surface under that
//! seat, and destruction sends leave events before withdrawing the seat global. A reset releases
//! what the seat held and keeps its global, so clients keep the objects they bound.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use std::time::Instant;

use harness::WINDOW_SIZE;
use lunette_compositor::{
    config::CompositorConfig,
    keymap::Keymap,
    test_client::{Driver, PointerEvent, TestClient},
    testing::{DEADLINE, TestCompositor},
};
use lunette_protocol::{
    Command, DEFAULT_SEAT, KeyModifier, KeyboardConfig, Keycode, KeymapConfig, KeymapDefaults,
    ModifierState, PixelPoint, PointerButton, RepeatDelay, RepeatPolicy, RepeatRate, SeatCursor,
    SeatId, WindowSnapshot,
};
use pretty_assertions::assert_eq;
use wayland_client::protocol::wl_pointer::WlPointer;

/// Uses evdev code 30, which the explicit US layout maps to a key for press/release tests.
const KEY_A: Keycode = Keycode::from_evdev(30);

/// Uses an explicit single-layout keymap so keyboard assertions do not depend on compositor
/// defaults.
fn keyboard() -> Box<KeyboardConfig> {
    Box::new(KeyboardConfig {
        keymap: KeymapConfig {
            layout: Some("us".to_owned()),
            ..KeymapConfig::default()
        },
        ..KeyboardConfig::default()
    })
}

const LEFT: (SeatId, &str) = (seat_id(2), "left");
const RIGHT: (SeatId, &str) = (seat_id(3), "right");

/// The expected global count after creating `LEFT` and `RIGHT`, including the default seat.
const SEAT_COUNT: usize = 3;

const fn seat_id(raw: u64) -> SeatId {
    match SeatId::new(raw) {
        Some(seat) => seat,
        None => unreachable!(),
    }
}

#[test]
fn two_seats_hover_two_different_windows_at_once() {
    let mut compositor = TestCompositor::new();
    let mut first = open_window(&mut compositor);
    let mut second = open_window(&mut compositor);

    let (left, right) = add_both_seats(&mut compositor, &mut first);
    let left_pointer = first.open_pointer_for(&mut compositor, left);
    // Seat names identify existing globals when a second connection binds its own
    // registry.
    await_seats(&mut compositor, &mut second, SEAT_COUNT);
    let right_pointer = second.open_pointer_for(&mut compositor, right);

    let windows = windows(&compositor, 2);
    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink: windows[0].sink,
        position: PixelPoint::new(10.0, 20.0),
    });
    compositor.send(Command::Pointer {
        seat: RIGHT.0,
        sink: windows[1].sink,
        position: PixelPoint::new(30.0, 40.0),
    });

    first.settle(&mut compositor, |driver| {
        driver.first_enter(&left_pointer).is_some()
    });
    second.settle(&mut compositor, |driver| {
        driver.first_enter(&right_pointer).is_some()
    });

    let (left_surface, left_x, left_y) = first
        .driver()
        .first_enter(&left_pointer)
        .expect("the left seat entered a surface");
    let (right_surface, right_x, right_y) = second
        .driver()
        .first_enter(&right_pointer)
        .expect("the right seat entered a surface");

    assert_eq!(
        left_surface,
        first.surface_id().expect("the first client has a toplevel")
    );
    assert_eq!(
        right_surface,
        second
            .surface_id()
            .expect("the second client has a toplevel")
    );
    assert_eq!((left_x, left_y), (10.0, 20.0));
    assert_eq!(
        (right_x, right_y),
        (30.0, 40.0),
        "each seat carries its own pointer position"
    );
}

#[test]
fn two_seats_over_one_window_keep_separate_positions() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_pointer = client.open_pointer_for(&mut compositor, left);
    let right_pointer = client.open_pointer_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink,
        position: PixelPoint::new(1.0, 2.0),
    });
    compositor.send(Command::Pointer {
        seat: RIGHT.0,
        sink,
        position: PixelPoint::new(300.0, 400.0),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&left_pointer).is_some() && driver.first_enter(&right_pointer).is_some()
    });

    assert_eq!(
        enter_position(client.driver(), &left_pointer),
        (1.0, 2.0),
        "the left seat's position followed the right seat's"
    );
    assert_eq!(
        enter_position(client.driver(), &right_pointer),
        (300.0, 400.0)
    );
}

#[test]
fn a_button_is_refused_on_a_seat_whose_pointer_is_elsewhere() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_pointer = client.open_pointer_for(&mut compositor, left);
    let right_pointer = client.open_pointer_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    // Button routing checks the named seat's hovered window; another seat's hover
    // does not qualify.
    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink,
        position: PixelPoint::new(5.0, 5.0),
    });
    compositor.send(Command::Button {
        seat: RIGHT.0,
        sink,
        button: PointerButton::Left,
        pressed: true,
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&left_pointer).is_some()
    });
    client.settle_quiet(&mut compositor);

    assert_eq!(
        client.driver().buttons(&right_pointer),
        [],
        "a seat that is not hovering must not borrow another seat's hover"
    );
    assert_eq!(
        client.driver().buttons(&left_pointer),
        [],
        "and the hovering seat did not press anything either"
    );
}

#[test]
fn destroying_a_seat_leaves_the_other_one_working() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_pointer = client.open_pointer_for(&mut compositor, left);
    let right_pointer = client.open_pointer_for(&mut compositor, right);
    let right_keyboard = client.open_keyboard_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Pointer {
        seat: RIGHT.0,
        sink,
        position: PixelPoint::new(7.0, 8.0),
    });
    compositor.send(Command::Focus {
        seat: RIGHT.0,
        sink: Some(sink),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&right_pointer).is_some()
            && driver.keyboard_focus(&right_keyboard).is_some()
    });

    // The compositor sends pointer and keyboard leaves before withdrawing the seat
    // global.
    compositor.send(Command::DestroySeat { seat: RIGHT.0 });
    client.settle(&mut compositor, |driver| {
        driver
            .events(&right_pointer)
            .iter()
            .any(|event| matches!(event, PointerEvent::Leave { .. }))
    });

    assert_eq!(
        client.driver().keyboard_focus(&right_keyboard),
        None,
        "the destroyed seat's keyboard never left the surface it was focused on",
    );
    assert_eq!(
        seat_globals(&client),
        SEAT_COUNT - 1,
        "the destroyed seat's global is still advertised"
    );

    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink,
        position: PixelPoint::new(9.0, 10.0),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&left_pointer).is_some()
    });

    assert_eq!(
        enter_position(client.driver(), &left_pointer),
        (9.0, 10.0),
        "destroying one seat stopped the other from delivering"
    );
}

#[test]
fn each_seat_keeps_its_own_cursor_image() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_pointer = client.open_pointer_for(&mut compositor, left);
    let right_pointer = client.open_pointer_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    for seat in [LEFT.0, RIGHT.0] {
        compositor.send(Command::Pointer {
            seat,
            sink,
            position: PixelPoint::new(5.0, 5.0),
        });
    }
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&left_pointer).is_some() && driver.first_enter(&right_pointer).is_some()
    });

    let cursor = client.open_plain_surface(&mut compositor, WINDOW_SIZE);
    client.set_cursor(&mut compositor, &left_pointer, Some(&cursor), (0, 0));

    let cursor_of = |compositor: &TestCompositor, seat: SeatId| {
        compositor
            .snapshot()
            .seats
            .iter()
            .find(|entry| entry.seat == seat)
            .map(|entry| entry.cursor.clone())
    };
    let deadline = Instant::now() + DEADLINE;
    while !matches!(cursor_of(&compositor, LEFT.0), Some(SeatCursor::Image(_))) {
        assert!(
            Instant::now() < deadline,
            "the seat the client set a cursor on did not record it"
        );
        client.settle_quiet(&mut compositor);
    }
    assert_eq!(
        cursor_of(&compositor, RIGHT.0),
        Some(SeatCursor::Default),
        "a cursor set on one seat must not follow the other hand"
    );
}

#[test]
fn a_seat_is_refused_when_its_identifier_or_its_name_is_taken() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    add_both_seats(&mut compositor, &mut client);

    compositor.send(Command::CreateSeat {
        seat: LEFT.0,
        name: "another".to_owned(),
        keyboard: keyboard(),
    });
    compositor.send(Command::CreateSeat {
        seat: seat_id(4),
        name: LEFT.1.to_owned(),
        keyboard: keyboard(),
    });
    client.settle_quiet(&mut compositor);

    assert_eq!(
        seat_globals(&client),
        SEAT_COUNT,
        "a duplicate identifier or name must not produce a fourth seat"
    );
}

#[test]
fn the_default_seat_is_the_one_a_caller_gets_without_asking() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let pointer = client.open_pointer(&mut compositor);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Pointer {
        seat: DEFAULT_SEAT,
        sink,
        position: PixelPoint::new(2.0, 3.0),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&pointer).is_some()
    });

    assert_eq!(seat_globals(&client), 1);
    assert_eq!(enter_position(client.driver(), &pointer), (2.0, 3.0));
}

#[test]
fn a_seat_advertises_a_keyboard_and_uploads_its_layout() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    let uploaded = client.driver().keymaps(&keyboard);
    assert_eq!(uploaded.len(), 1, "a keyboard is given exactly one keymap");
    assert!(
        uploaded[0].contains("xkb_keymap"),
        "what arrived was not a keymap: {:?}",
        uploaded[0].get(..64),
    );

    let published = compositor
        .snapshot()
        .seats
        .iter()
        .find(|seat| seat.seat == LEFT.0)
        .expect("the left seat is in the snapshot")
        .keymap
        .as_str()
        .to_owned();
    assert_eq!(
        uploaded[0], published,
        "the snapshot's keymap is not the one the client was given, so a virtual keyboard drawn \
         from it would show the wrong legends",
    );
}

#[test]
fn a_keyboard_repeats_after_half_a_second_at_fifty_keys_a_second_by_default() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    assert_eq!(client.driver().repeat_info(&keyboard), Some((50, 500)));
}

#[test]
fn a_key_reaches_the_focused_client_and_no_other_seat() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_keyboard = client.open_keyboard_for(&mut compositor, left);
    let right_keyboard = client.open_keyboard_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Focus {
        seat: LEFT.0,
        sink: Some(sink),
    });
    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: true,
    });
    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: false,
    });
    client.settle(&mut compositor, |driver| {
        driver.keys(&left_keyboard).len() == 2
    });

    assert_eq!(
        client.driver().keys(&left_keyboard),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)],
        "the key did not arrive in evdev numbering",
    );
    assert_eq!(
        client.driver().keys(&right_keyboard),
        [],
        "a key sent to one seat reached the other hand's keyboard",
    );
}

#[test]
fn a_key_sent_to_an_unfocused_seat_reaches_nobody() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: true,
    });
    client.settle_quiet(&mut compositor);

    assert_eq!(client.driver().keys(&keyboard), []);
    assert_eq!(client.driver().keyboard_focus(&keyboard), None);
}

#[test]
fn a_modifier_set_on_one_seat_is_visible_to_the_client_and_not_on_the_other() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, right) = add_both_seats(&mut compositor, &mut client);
    let left_keyboard = client.open_keyboard_for(&mut compositor, left);
    let right_keyboard = client.open_keyboard_for(&mut compositor, right);

    let sink = windows(&compositor, 1)[0].sink;
    for seat in [LEFT.0, RIGHT.0] {
        compositor.send(Command::Focus {
            seat,
            sink: Some(sink),
        });
    }
    compositor.send(Command::Modifiers {
        seat: LEFT.0,
        modifiers: ModifierState::from_iter([KeyModifier::Shift]),
    });
    client.settle(&mut compositor, |driver| {
        driver
            .modifiers(&left_keyboard)
            .is_some_and(|(depressed, _)| depressed != 0)
    });

    let (depressed, locked) = client
        .driver()
        .modifiers(&left_keyboard)
        .expect("the focused client was told about the modifier");
    assert_ne!(depressed, 0, "shift was not reported as depressed");
    assert_eq!(locked, 0, "shift is not a lock");

    assert_eq!(
        client
            .driver()
            .modifiers(&right_keyboard)
            .map(|(depressed, _)| depressed),
        Some(0),
        "a modifier held on one hand appeared on the other",
    );

    let published = seat_modifiers(&compositor, LEFT.0);
    assert!(
        published.contains(&KeyModifier::Shift),
        "the snapshot does not report what the client was told: {published:?}",
    );
    assert!(seat_modifiers(&compositor, RIGHT.0).is_empty());
}

#[test]
fn a_lock_is_reported_as_locked_rather_than_as_depressed() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Focus {
        seat: LEFT.0,
        sink: Some(sink),
    });
    compositor.send(Command::Modifiers {
        seat: LEFT.0,
        modifiers: ModifierState::from_iter([KeyModifier::CapsLock]),
    });
    client.settle(&mut compositor, |driver| {
        driver
            .modifiers(&keyboard)
            .is_some_and(|(_, locked)| locked != 0)
    });

    let (depressed, locked) = client
        .driver()
        .modifiers(&keyboard)
        .expect("the client was told about the lock");
    assert_eq!(
        depressed, 0,
        "a lock reported as depressed toggles itself off"
    );
    assert_ne!(locked, 0);
}

#[test]
fn a_seat_whose_layout_does_not_compile_is_not_created() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);

    compositor.send(Command::CreateSeat {
        seat: LEFT.0,
        name: LEFT.1.to_owned(),
        keyboard: Box::new(KeyboardConfig {
            keymap: KeymapConfig {
                layout: Some("this-is-not-a-layout".to_owned()),
                ..KeymapConfig::default()
            },
            ..KeyboardConfig::default()
        }),
    });
    client.settle_quiet(&mut compositor);

    assert_eq!(
        seat_globals(&client),
        1,
        "a seat whose keymap failed to compile was advertised anyway",
    );
}

#[test]
fn the_default_seat_exists_when_the_desktop_default_names_two_layouts() {
    // An inherited multi-layout default is narrowed to its first entry because one
    // seat exposes one layout group.
    let mut compositor = TestCompositor::with_config(CompositorConfig {
        keymap_defaults: KeymapDefaults::new(KeymapConfig {
            layout: Some("us,de".to_owned()),
            ..KeymapConfig::default()
        }),
        ..CompositorConfig::default()
    });
    let mut client = open_window(&mut compositor);
    client.settle_quiet(&mut compositor);

    assert_eq!(seat_globals(&client), 1, "the default seat was not created");

    let published = compositor
        .snapshot()
        .seats
        .iter()
        .find(|seat| seat.seat == DEFAULT_SEAT)
        .expect("the default seat is published")
        .keymap
        .clone();
    let keymap = Keymap::from_text(&published).expect("the published layout compiles");

    assert_eq!(
        keymap.layouts().len(),
        1,
        "the seat was given both groups: {:?}",
        keymap.layouts(),
    );
}

/// A seat kept across a source reload is reset for its new owner. The client keeps the seat it
/// bound, sees everything the old owner held released, and goes on receiving input on it.
#[test]
fn a_reset_seat_releases_what_it_held_and_keeps_delivering_to_the_objects_clients_bound() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let pointer = client.open_pointer_for(&mut compositor, left);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    let sink = windows(&compositor, 1)[0].sink;
    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink,
        position: PixelPoint::new(5.0, 6.0),
    });
    compositor.send(Command::Button {
        seat: LEFT.0,
        sink,
        button: PointerButton::Left,
        pressed: true,
    });
    compositor.send(Command::Focus {
        seat: LEFT.0,
        sink: Some(sink),
    });
    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: true,
    });
    compositor.send(Command::Modifiers {
        seat: LEFT.0,
        modifiers: ModifierState::from_iter([KeyModifier::Shift]),
    });
    client.settle(&mut compositor, |driver| {
        driver.buttons(&pointer).len() == 1
            && driver.keys(&keyboard).len() == 1
            && driver
                .modifiers(&keyboard)
                .is_some_and(|(depressed, _)| depressed != 0)
    });

    compositor.send(Command::ResetSeat {
        seat: LEFT.0,
        keyboard: None,
    });
    client.settle(&mut compositor, |driver| {
        driver.keyboard_focus(&keyboard).is_none()
            && driver
                .events(&pointer)
                .iter()
                .any(|event| matches!(event, PointerEvent::Leave { .. }))
    });

    assert_eq!(
        client.driver().buttons(&pointer),
        [(0x110, true), (0x110, false)],
        "the button the old owner held was never released"
    );
    assert_eq!(
        client.driver().keys(&keyboard),
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)],
        "the key the old owner held was never released"
    );
    assert!(
        seat_modifiers(&compositor, LEFT.0).is_empty(),
        "the old owner's modifiers outlived the reset"
    );
    assert_eq!(
        seat_globals(&client),
        SEAT_COUNT,
        "a reset seat must keep its global, so no client has to bind a new one"
    );

    compositor.send(Command::Pointer {
        seat: LEFT.0,
        sink,
        position: PixelPoint::new(7.0, 8.0),
    });
    compositor.send(Command::Button {
        seat: LEFT.0,
        sink,
        button: PointerButton::Left,
        pressed: true,
    });
    compositor.send(Command::Button {
        seat: LEFT.0,
        sink,
        button: PointerButton::Left,
        pressed: false,
    });
    compositor.send(Command::Focus {
        seat: LEFT.0,
        sink: Some(sink),
    });
    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: true,
    });
    compositor.send(Command::Key {
        seat: LEFT.0,
        key: KEY_A,
        pressed: false,
    });
    client.settle(&mut compositor, |driver| {
        driver.buttons(&pointer).len() == 4 && driver.keys(&keyboard).len() == 4
    });

    let enters = client
        .driver()
        .events(&pointer)
        .into_iter()
        .filter(|event| matches!(event, PointerEvent::Enter { .. }))
        .count();
    assert_eq!(enters, 2, "the pointer did not enter again after the reset");
    assert!(
        client.driver().keyboard_focus(&keyboard).is_some(),
        "the keyboard the client bound before the reset was not focused again"
    );
    assert_eq!(
        client.driver().keys(&keyboard)[2..],
        [(KEY_A.evdev(), true), (KEY_A.evdev(), false)],
        "a key after the reset did not reach the keyboard the client bound before it"
    );
}

#[test]
fn setting_a_seats_repeat_sends_its_bound_keyboards_the_new_repeat_info() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);
    client.settle(&mut compositor, |driver| {
        driver.repeat_info(&keyboard) == Some((50, 500))
    });

    compositor.send(Command::SetRepeat {
        seat: LEFT.0,
        repeat: RepeatPolicy {
            delay: RepeatDelay::from_millis(250),
            rate: RepeatRate::per_second(40),
        },
    });
    client.settle(&mut compositor, |driver| {
        driver.repeat_info(&keyboard) == Some((40, 250))
    });
}

/// The name of the layout a seat publishes in its snapshot.
fn published_layout(compositor: &mut TestCompositor, seat: SeatId) -> String {
    let text = compositor
        .snapshot()
        .seats
        .iter()
        .find(|published| published.seat == seat)
        .expect("the seat is in the snapshot")
        .keymap
        .clone();
    Keymap::from_text(&text)
        .expect("the published layout compiles")
        .layouts()[0]
        .as_str()
        .to_owned()
}

fn choose(compositor: &mut TestCompositor, layout: &str) {
    compositor.send(Command::SetKeymap {
        keymap: Box::new(KeymapConfig {
            layout: Some(layout.to_owned()),
            ..KeymapConfig::default()
        }),
    });
}

#[test]
fn a_chosen_keymap_reaches_seats_without_a_layout_of_their_own_and_seats_made_later() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    compositor.send(Command::CreateSeat {
        seat: LEFT.0,
        name: LEFT.1.to_owned(),
        keyboard: Box::new(KeyboardConfig::default()),
    });
    compositor.send(Command::CreateSeat {
        seat: RIGHT.0,
        name: RIGHT.1.to_owned(),
        keyboard: keyboard(),
    });
    await_seats(&mut compositor, &mut client, SEAT_COUNT);
    let left = client.open_keyboard_for(&mut compositor, LEFT.1);
    let right = client.open_keyboard_for(&mut compositor, RIGHT.1);

    choose(&mut compositor, "de");
    client.settle(&mut compositor, |driver| driver.keymaps(&left).len() == 2);
    assert_eq!(published_layout(&mut compositor, LEFT.0), "German");
    assert_eq!(
        published_layout(&mut compositor, RIGHT.0),
        "English (US)",
        "a seat given its own layout keeps it"
    );
    assert_eq!(
        client.driver().keymaps(&right).len(),
        1,
        "a seat whose keymap is unchanged receives no new one"
    );

    let later = seat_id(4);
    compositor.send(Command::CreateSeat {
        seat: later,
        name: "later".to_owned(),
        keyboard: Box::new(KeyboardConfig::default()),
    });
    await_seats(&mut compositor, &mut client, SEAT_COUNT + 1);
    assert_eq!(published_layout(&mut compositor, later), "German");
}

#[test]
fn a_chosen_keymap_that_does_not_compile_is_refused_and_the_previous_choice_stays() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    compositor.send(Command::CreateSeat {
        seat: LEFT.0,
        name: LEFT.1.to_owned(),
        keyboard: Box::new(KeyboardConfig::default()),
    });
    await_seats(&mut compositor, &mut client, 2);
    choose(&mut compositor, "de");
    choose(&mut compositor, "not-a-layout");
    compositor.send(Command::CreateSeat {
        seat: RIGHT.0,
        name: RIGHT.1.to_owned(),
        keyboard: Box::new(KeyboardConfig::default()),
    });
    await_seats(&mut compositor, &mut client, SEAT_COUNT);
    assert_eq!(published_layout(&mut compositor, LEFT.0), "German");
    assert_eq!(
        published_layout(&mut compositor, RIGHT.0),
        "German",
        "a seat made after the refused choice takes the previous one"
    );
}

#[test]
fn a_reset_seat_given_a_keyboard_uploads_its_layout_and_repeat_in_place() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);

    compositor.send(Command::ResetSeat {
        seat: LEFT.0,
        keyboard: Some(Box::new(KeyboardConfig {
            keymap: KeymapConfig {
                layout: Some("de".to_owned()),
                ..KeymapConfig::default()
            },
            repeat: RepeatPolicy {
                delay: RepeatDelay::from_millis(300),
                rate: RepeatRate::per_second(30),
            },
        })),
    });
    client.settle(&mut compositor, |driver| {
        driver.keymaps(&keyboard).len() == 2 && driver.repeat_info(&keyboard) == Some((30, 300))
    });

    let uploaded = client.driver().keymaps(&keyboard);
    let published = compositor
        .snapshot()
        .seats
        .iter()
        .find(|seat| seat.seat == LEFT.0)
        .expect("the left seat is in the snapshot")
        .keymap
        .clone();
    assert_eq!(
        uploaded[1],
        published.as_str(),
        "the snapshot's keymap is not the one the client was given"
    );
    let layouts = Keymap::from_text(&published)
        .expect("the published layout compiles")
        .layouts()
        .len();
    assert_eq!(layouts, 1);
    assert_ne!(uploaded[0], uploaded[1], "the layout did not change");
    assert_eq!(seat_globals(&client), SEAT_COUNT);
}

#[test]
fn a_reset_seat_given_a_layout_that_does_not_compile_keeps_the_one_it_has() {
    let mut compositor = TestCompositor::new();
    let mut client = open_window(&mut compositor);
    let (left, _) = add_both_seats(&mut compositor, &mut client);
    let keyboard = client.open_keyboard_for(&mut compositor, left);
    let before = compositor.snapshot().seats[1].keymap.clone();

    compositor.send(Command::ResetSeat {
        seat: LEFT.0,
        keyboard: Some(Box::new(KeyboardConfig {
            keymap: KeymapConfig {
                layout: Some("this-is-not-a-layout".to_owned()),
                ..KeymapConfig::default()
            },
            ..KeyboardConfig::default()
        })),
    });
    client.settle_quiet(&mut compositor);

    assert_eq!(client.driver().keymaps(&keyboard).len(), 1);
    assert_eq!(compositor.snapshot().seats[1].keymap, before);
    assert_eq!(seat_globals(&client), SEAT_COUNT);
}

fn seat_modifiers(compositor: &TestCompositor, seat: SeatId) -> ModifierState {
    compositor
        .snapshot()
        .seats
        .iter()
        .find(|entry| entry.seat == seat)
        .map(|entry| entry.modifiers.clone())
        .unwrap_or_else(|| panic!("{seat} is not in the snapshot"))
}

fn open_window(compositor: &mut TestCompositor) -> TestClient {
    let mut client = TestClient::connect(compositor);
    client.open_toplevel(compositor);
    client.attach_buffer(compositor, WINDOW_SIZE);
    client
}

fn add_both_seats(
    compositor: &mut TestCompositor,
    client: &mut TestClient,
) -> (&'static str, &'static str) {
    compositor.send(Command::CreateSeat {
        seat: LEFT.0,
        name: LEFT.1.to_owned(),
        keyboard: keyboard(),
    });
    compositor.send(Command::CreateSeat {
        seat: RIGHT.0,
        name: RIGHT.1.to_owned(),
        keyboard: keyboard(),
    });
    await_seats(compositor, client, SEAT_COUNT);
    (LEFT.1, RIGHT.1)
}

/// Waits for registry events to reach the client; it does not assume fixed
/// event-loop timing.
fn await_seats(compositor: &mut TestCompositor, client: &mut TestClient, expected: usize) {
    client.settle(compositor, |driver| {
        driver
            .globals
            .iter()
            .filter(|global| global.interface == "wl_seat")
            .count()
            == expected
    });
}

fn seat_globals(client: &TestClient) -> usize {
    client
        .globals()
        .iter()
        .filter(|interface| *interface == "wl_seat")
        .count()
}

/// Snapshots preserve window creation order, which callers use to select sinks after this count check.
fn windows(compositor: &TestCompositor, expected: usize) -> Vec<WindowSnapshot> {
    let snapshot = compositor.snapshot();
    assert_eq!(
        snapshot.windows.len(),
        expected,
        "expected {expected} windows, found {:?}",
        snapshot.windows
    );
    snapshot.windows.clone()
}

fn enter_position(driver: &Driver, pointer: &WlPointer) -> (f64, f64) {
    let (_, x, y) = driver
        .first_enter(pointer)
        .expect("the pointer entered a surface");
    (x, y)
}
