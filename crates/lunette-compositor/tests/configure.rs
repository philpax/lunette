// SPDX-License-Identifier: MIT

//! Toplevel configures requested through `Command::ConfigureWindow`.
//!
//! A configure stays pending until the client commits with its serial
//! acknowledged. While it is pending, a request for the same size is not sent
//! again. The snapshot names the latest request whose configure the client
//! answered, whatever size it committed.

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
use lunette_compositor::test_client::DecorationMode;
use lunette_protocol::{Command, PixelSize, ResizeRequest, ToplevelStates, WindowId};
use pretty_assertions::assert_eq;

const REQUESTED: PixelSize = PixelSize::new(800, 600);

fn configure(window: WindowId) -> Command {
    configure_as(window, 1)
}

fn configure_as(window: WindowId, request: u64) -> Command {
    Command::ConfigureWindow {
        window,
        size: Some(REQUESTED),
        states: ToplevelStates::new(),
        request: ResizeRequest::new(request).expect("the test names a non-zero request"),
    }
}

#[test]
fn a_commit_that_answers_a_request_acknowledges_it_whatever_size_it_commits() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;
    assert_eq!(only_window(&compositor).acknowledged, None);

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    assert_eq!(
        only_window(&compositor).acknowledged,
        None,
        "the client has not answered yet"
    );

    // A client that rounds its size, such as a terminal sized in whole cells,
    // commits another size than the one asked for.
    client.acknowledge_toplevel_configure();
    client.attach_buffer(&mut compositor, PixelSize::new(796, 588));

    let answered = only_window(&compositor);
    assert_eq!(answered.size, PixelSize::new(796, 588));
    assert_eq!(answered.acknowledged, ResizeRequest::new(1));
}

#[test]
fn a_commit_that_has_not_answered_a_request_leaves_it_unacknowledged() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    client.attach_buffer(&mut compositor, PixelSize::new(800, 600));

    let window = only_window(&compositor);
    assert_eq!(
        window.size,
        PixelSize::new(800, 600),
        "the size can arrive before the answer"
    );
    assert_eq!(window.acknowledged, None);
}

#[test]
fn the_answer_to_a_pending_configure_answers_a_request_of_the_same_size() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    compositor.send(configure_as(window, 1));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    // The second request matches the pending configure, so nothing new is
    // sent, and the client's answer to the first answers both.
    compositor.send(configure_as(window, 2));
    client.settle_quiet(&mut compositor);
    client.acknowledge_toplevel_configure();
    client.attach_buffer(&mut compositor, REQUESTED);

    assert_eq!(only_window(&compositor).acknowledged, ResizeRequest::new(2));
}

#[test]
fn a_commit_that_has_not_acknowledged_a_configure_leaves_it_pending() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    let sent = client.driver().configure_serials().len();

    // The client commits new content without acknowledging the configure, so
    // the commit carries the older serial.
    client.attach_buffer(&mut compositor, WINDOW_SIZE);

    compositor.send(configure(window));
    client.settle_quiet(&mut compositor);

    assert_eq!(
        client.driver().configure_serials().len(),
        sent,
        "the first configure is still pending, so the same size is not sent again"
    );
}

#[test]
fn a_commit_that_changes_only_the_size_hints_publishes_them() {
    let (mut compositor, mut client) = with_one_window();

    client.set_size_hints((300, 200), (900, 700));
    client.commit_toplevel(&mut compositor);

    let window = only_window(&compositor);
    assert_eq!(window.size, WINDOW_SIZE, "the commit carried no new size");
    assert_eq!(window.min_size, Some(PixelSize::new(300, 200)));
    assert_eq!(window.max_size, Some(PixelSize::new(900, 700)));
}

#[test]
fn a_window_can_be_larger_than_its_monitor() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor);
    assert_eq!(window.max_size, Some(PixelSize::new(8192, 8192)));

    compositor.send(Command::ConfigureWindow {
        window: window.window,
        size: Some(PixelSize::new(3000, 4000)),
        states: ToplevelStates::new(),
        request: ResizeRequest::new(1).expect("non-zero"),
    });
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((3000, 4000))
    });
}

#[test]
fn a_new_window_limit_applies_to_open_windows_but_never_below_the_monitor() {
    let (mut compositor, mut client) = with_one_window();
    client.attach_buffer(&mut compositor, PixelSize::new(3000, 2000));
    compositor.send(Command::SetWindowLimit {
        limit: PixelSize::new(2800, 100),
    });
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((2800, 1440))
    });
    assert_eq!(
        only_window(&compositor).max_size,
        Some(PixelSize::new(2800, 1440)),
        "a fullscreen window still fits its monitor"
    );
}

#[test]
fn the_published_size_limits_are_those_a_configure_is_held_within() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    // The compositor never holds a client to less than 160 pixels, and never
    // asks for more than its own limit, whatever the client's hints say.
    client.set_size_hints((9000, 1), (100, 100));
    client.commit_toplevel(&mut compositor);
    let limits = only_window(&compositor);

    let sent = client.driver().configure_serials().len();
    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.configure_serials().len() > sent
    });
    let asked = client
        .driver()
        .toplevel_size
        .expect("the configure carried a size");

    let minimum = limits.min_size.expect("a window reports its limits");
    let maximum = limits.max_size.expect("a window reports its limits");
    assert_eq!(minimum, PixelSize::new(8192, 1));
    assert_eq!(maximum, PixelSize::new(8192, 160));
    assert_eq!(
        (
            u32::try_from(asked.0).expect("a configure size is positive"),
            u32::try_from(asked.1).expect("a configure size is positive"),
        ),
        (
            REQUESTED.width.clamp(minimum.width, maximum.width),
            REQUESTED.height.clamp(minimum.height, maximum.height),
        ),
        "the configure holds the request within the published limits"
    );
}

#[test]
fn a_commit_that_acknowledges_a_configure_settles_it() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    let sent = client.driver().configure_serials().len();

    client.acknowledge_toplevel_configure();
    client.attach_buffer(&mut compositor, REQUESTED);
    assert_eq!(only_window(&compositor).size, REQUESTED);

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.configure_serials().len() > sent
    });

    assert_eq!(
        client.driver().configure_serials().len(),
        sent + 1,
        "the acknowledged configure is no longer pending, so a new request is sent"
    );
}

/// A client that draws its own shadow commits a surface larger than its window geometry, which is
/// what a configure sizes. A window reported with its shadow would grow by it at every request.
#[test]
fn a_request_for_the_size_of_a_window_with_a_shadow_keeps_that_size() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;
    client.set_size_hints((300, 200), (2000, 1000));
    client.set_window_geometry((26, 26, 800, 600));
    client.attach_buffer(&mut compositor, PixelSize::new(852, 652));

    let shown = only_window(&compositor);
    assert_eq!(shown.size, REQUESTED);
    assert_eq!(shown.min_size, Some(PixelSize::new(300, 200)));
    assert_eq!(shown.max_size, Some(PixelSize::new(2000, 1000)));

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    client.acknowledge_toplevel_configure();
    client.attach_buffer(&mut compositor, PixelSize::new(852, 652));
    let answered = only_window(&compositor);
    assert_eq!(answered.size, REQUESTED);
    assert_eq!(answered.acknowledged, ResizeRequest::new(1));
}

#[test]
fn a_new_window_limit_keeps_the_size_of_a_window_with_a_shadow() {
    let (mut compositor, mut client) = with_one_window();
    client.set_window_geometry((26, 26, 800, 600));
    client.attach_buffer(&mut compositor, PixelSize::new(852, 652));

    compositor.send(Command::SetWindowLimit {
        limit: PixelSize::new(6000, 4000),
    });
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
}

/// Each configure carries the whole state, so a client that answers the latest one has seen the size
/// that an earlier one asked for.
#[test]
fn the_answer_to_a_later_configure_answers_a_size_request() {
    let (mut compositor, mut client) = with_one_window();
    let window = only_window(&compositor).window;

    compositor.send(configure(window));
    client.settle(&mut compositor, |driver| {
        driver.toplevel_size == Some((800, 600))
    });
    client.request_decoration(&mut compositor, DecorationMode::ClientSide);
    client.acknowledge_toplevel_configure();
    client.attach_buffer(&mut compositor, REQUESTED);

    assert_eq!(
        only_window(&compositor).acknowledged,
        ResizeRequest::new(1),
        "the decoration's configure came after the size request"
    );
}
