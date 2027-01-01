// SPDX-License-Identifier: MIT

//! These tests use a real `wayland-client` over an in-process socket pair instead
//! of calling handlers directly. The fake buffer importer keeps the protocol
//! tests independent of a graphics device.

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use harness::{EXPECTED_GLOBALS, WINDOW_SIZE, only_window, with_one_window};
use lunette_compositor::{
    test_client::{OutputTransform, TestClient},
    testing::TestCompositor,
};
use lunette_protocol::{
    DEFAULT_OUTPUT, Event, PixelFormat as ShmFormat, PixelSize, ShmLayout, WindowId,
};
use pretty_assertions::assert_eq;

#[test]
fn a_client_connecting_over_a_socket_pair_sees_every_global() {
    let mut compositor = TestCompositor::new();
    let client = TestClient::connect(&mut compositor);

    assert_eq!(client.globals(), EXPECTED_GLOBALS);
}

#[test]
fn a_toplevel_appears_in_the_snapshot_once_it_has_committed_content() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);

    assert!(
        compositor.snapshot().windows.is_empty(),
        "a toplevel that has never committed content has nothing to show"
    );

    client.attach_buffer(&mut compositor, WINDOW_SIZE);

    let opened: Vec<WindowId> = compositor
        .drain_events()
        .into_iter()
        .filter_map(|event| match event {
            Event::WindowOpened { window } => Some(window),
            _ => None,
        })
        .collect();
    assert_eq!(opened.len(), 1, "exactly one window opened");

    let window = only_window(&compositor);
    assert_eq!(window.window, opened[0]);
    assert_eq!(window.size, WINDOW_SIZE);
    assert_eq!(window.output, DEFAULT_OUTPUT);
}

/// A frame can load the snapshot while the compositor handles the commit that maps a window. The
/// event would name a window that the frame does not have, and nothing would announce it again.
#[test]
fn a_frame_hears_about_a_window_only_with_a_snapshot_that_shows_the_change() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);
    drop(compositor.drain_events());

    client.send_buffer(WINDOW_SIZE);
    let (during, next) = compositor.step_during_frame();
    let opened = |events: &[Event]| {
        events
            .iter()
            .any(|event| matches!(event, Event::WindowOpened { .. }))
    };
    assert!(!opened(&during), "the frame's snapshot has no window yet");
    assert!(opened(&next), "the snapshot that has it brings the event");
    let window = only_window(&compositor).window;

    client.send_detach();
    let closed = |events: &[Event]| {
        events
            .iter()
            .any(|event| matches!(event, Event::WindowClosed { window: gone } if *gone == window))
    };
    let (during, next) = compositor.step_during_frame();
    assert!(
        !closed(&during),
        "the frame's snapshot still has the window"
    );
    assert!(
        closed(&next) && compositor.snapshot().windows.is_empty(),
        "the first snapshot without the window brings the event"
    );
}

#[test]
fn a_title_change_is_reported_and_reaches_the_snapshot() {
    let (mut compositor, mut client) = with_one_window();
    drop(compositor.drain_events());

    client.set_title(&mut compositor, "a terminal");
    client.set_title(&mut compositor, "a terminal");

    let titles: Vec<String> = compositor
        .drain_events()
        .into_iter()
        .filter_map(|event| match event {
            Event::TitleChanged { title, .. } => Some(title),
            _ => None,
        })
        .collect();
    assert_eq!(
        titles,
        ["a terminal"],
        "setting the same title twice is not a change"
    );
    assert_eq!(
        only_window(&compositor).title.as_deref(),
        Some("a terminal")
    );
}

#[test]
fn a_disconnecting_client_closes_its_window_and_takes_it_out_of_the_snapshot() {
    let (mut compositor, client) = with_one_window();
    let window = only_window(&compositor).window;
    drop(compositor.drain_events());

    client.disconnect(&mut compositor);

    let events = compositor.collect_events(|events| {
        events
            .iter()
            .any(|event| matches!(event, Event::WindowClosed { .. }))
    });
    assert!(
        events.iter().any(
            |event| matches!(event, Event::WindowClosed { window: closed } if *closed == window)
        ),
        "the window that went away is the one reported: {events:?}"
    );
    assert!(
        compositor.snapshot().windows.is_empty(),
        "a handle whose window is absent from the snapshot is what `dead` reads as"
    );
}

#[test]
fn a_shm_commit_reaches_the_importer_with_the_layout_the_client_declared() {
    let (compositor, _client) = with_one_window();

    let layouts = compositor.imports().shm_layouts();
    assert_eq!(layouts.len(), 1, "one commit, one import");
    assert_eq!(layouts[0].size, WINDOW_SIZE);
    assert_eq!(layouts[0].stride, WINDOW_SIZE.width * 4);
    assert_eq!(layouts[0].format, ShmFormat::Argb8888);
    assert_eq!(
        compositor.imports().dmabuf_count(),
        0,
        "a shared-memory client must not reach the dmabuf path"
    );
}

#[test]
fn a_shm_buffer_past_the_start_of_its_pool_imports_its_own_pixels() {
    // A client that double-buffers in one pool places its second buffer at an
    // offset, and the bytes before it belong to the first.
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);
    let size = PixelSize::new(2, 2);
    let pixels: Vec<u8> = (0..16).collect();

    client.attach_buffer_at_offset(&mut compositor, size, 64, &pixels);

    assert_eq!(compositor.imports().shm_pixels(), vec![pixels]);
}

#[test]
fn a_single_pixel_buffer_is_imported_as_one_pixel_and_scaled_by_the_viewport() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);

    client.set_viewport_destination(300, 200);
    client.attach_single_pixel(
        &mut compositor,
        (u32::MAX, u32::MAX / 255 * 128, 0, u32::MAX),
    );

    assert_eq!(only_window(&compositor).size, PixelSize::new(300, 200));
    assert_eq!(
        compositor.imports().shm_layouts(),
        vec![ShmLayout {
            size: PixelSize::new(1, 1),
            stride: 4,
            format: ShmFormat::Argb8888,
        }]
    );
    assert_eq!(
        compositor.imports().shm_pixels(),
        vec![vec![0, 128, 255, 255]],
        "the pixel is packed as wl_shm's argb8888, blue first"
    );
}

#[test]
fn a_buffer_the_importer_refuses_leaves_the_window_out_of_the_snapshot() {
    let mut compositor = TestCompositor::new();
    compositor.imports().refuse("no graphics device");
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);
    client.attach_buffer(&mut compositor, WINDOW_SIZE);

    assert!(
        compositor.snapshot().windows.is_empty(),
        "a window with no importable content is not shown"
    );
}

#[test]
fn a_window_with_a_scaled_buffer_is_its_buffer_divided_by_the_scale() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);

    client.set_buffer_scale(2);
    client.attach_buffer(&mut compositor, PixelSize::new(1280, 960));

    assert_eq!(only_window(&compositor).size, PixelSize::new(640, 480));
}

#[test]
fn a_window_with_a_turned_buffer_exchanges_its_axes_only_for_a_quarter_turn() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    client.open_toplevel(&mut compositor);

    // One surface takes each transform in turn. The steps alternate between
    // exchanged and kept axes, so a transform that is not applied leaves the
    // previous step's size and fails.
    let kept = PixelSize::new(640, 480);
    let exchanged = PixelSize::new(480, 640);
    for (transform, expected) in [
        (OutputTransform::_90, exchanged),
        (OutputTransform::_180, kept),
        (OutputTransform::_270, exchanged),
        (OutputTransform::Flipped, kept),
        (OutputTransform::Flipped90, exchanged),
        (OutputTransform::Flipped180, kept),
        (OutputTransform::Flipped270, exchanged),
    ] {
        client.set_buffer_transform(transform);
        client.attach_buffer(&mut compositor, PixelSize::new(640, 480));

        assert_eq!(
            only_window(&compositor).size,
            expected,
            "{transform:?} does not size the window as its turn requires"
        );
    }
}
