// SPDX-License-Identifier: MIT

//! These tests verify that a menu closes when any seat presses outside it.
//!
//! The client grabs for its popup on the first advertised seat with no serial,
//! as GTK does, and another seat presses. The client reports whether the
//! compositor closed the popup.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use harness::{WINDOW_SIZE, only_window, with_one_window};
use lunette_compositor::{test_client::TestClient, testing::TestCompositor};
use lunette_protocol::{
    Command, DEFAULT_SEAT, KeyboardConfig, PixelPoint, PixelSize, PointerButton, SeatId, SinkId,
};

const ORIGIN: (i32, i32) = (100, 100);
const SIZE: PixelSize = PixelSize::new(50, 40);
const ON_THE_POPUP: PixelPoint = PixelPoint::new(110.0, 110.0);
const OUTSIDE: PixelPoint = PixelPoint::new(20.0, 20.0);

fn mouse(compositor: &mut TestCompositor) -> SeatId {
    let seat = SeatId::new(2).expect("a seat identifier");
    compositor.send(Command::CreateSeat {
        seat,
        name: "mouse".to_owned(),
        keyboard: Box::new(KeyboardConfig::default()),
    });
    seat
}

fn click(
    compositor: &mut TestCompositor,
    client: &mut TestClient,
    seat: SeatId,
    sink: SinkId,
    position: PixelPoint,
) {
    compositor.send(Command::Pointer {
        seat,
        sink,
        position,
    });
    for pressed in [true, false] {
        compositor.send(Command::Button {
            seat,
            sink,
            button: PointerButton::Left,
            pressed,
        });
    }
    client.settle_quiet(compositor);
}

#[test]
fn a_press_by_another_seat_closes_the_popup_only_from_outside_it() {
    let (mut compositor, mut client) = with_one_window();
    let sink = only_window(&compositor).sink;
    let popup = client.open_grabbing_popup(&mut compositor, ORIGIN, SIZE);
    let mouse = mouse(&mut compositor);
    // A client that does not know the seat hears it through the one it grabbed.
    client.settle_quiet(&mut compositor);
    client.open_pointer_for(&mut compositor, "mouse");

    click(&mut compositor, &mut client, mouse, sink, ON_THE_POPUP);
    assert!(
        !client.popup_closed(&popup),
        "a press on the menu is its own"
    );
    click(&mut compositor, &mut client, mouse, sink, OUTSIDE);
    assert!(client.popup_closed(&popup), "a press outside closes it");
}

#[test]
fn a_press_in_another_window_closes_the_popup() {
    let (mut compositor, mut client) = with_one_window();
    let popup = client.open_grabbing_popup(&mut compositor, ORIGIN, SIZE);
    let mut other = TestClient::connect(&mut compositor);
    other.open_toplevel(&mut compositor);
    other.attach_buffer(&mut compositor, WINDOW_SIZE);
    let sink = compositor.snapshot().windows[1].sink;
    let mouse = mouse(&mut compositor);

    click(&mut compositor, &mut other, mouse, sink, OUTSIDE);
    client.settle_quiet(&mut compositor);
    assert!(client.popup_closed(&popup));
}

#[test]
fn the_client_answers_a_press_by_the_seat_that_it_grabbed() {
    let (mut compositor, mut client) = with_one_window();
    let sink = only_window(&compositor).sink;
    let popup = client.open_grabbing_popup(&mut compositor, ORIGIN, SIZE);

    click(&mut compositor, &mut client, DEFAULT_SEAT, sink, OUTSIDE);
    assert!(!client.popup_closed(&popup));
}

#[test]
fn a_popup_without_a_grab_stays() {
    let (mut compositor, mut client) = with_one_window();
    let sink = only_window(&compositor).sink;
    let popup = client.open_popup(&mut compositor, ORIGIN, SIZE);
    let mouse = mouse(&mut compositor);

    click(&mut compositor, &mut client, mouse, sink, OUTSIDE);
    assert!(!client.popup_closed(&popup), "a tooltip is not a menu");
}
