// SPDX-License-Identifier: MIT

//! A client that draws its own shadow declares which part of its surface is
//! the window. The snapshot, the pointer, and the popups all use that part, so
//! the shadow is neither shown nor clicked.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use harness::{only_window, with_one_window};
use lunette_compositor::{test_client::TestClient, testing::TestCompositor};
use lunette_protocol::{
    ChildKind, Command, DEFAULT_SEAT, PixelPoint, PixelSize, SourceCrop, SurfaceOffset,
};
use pretty_assertions::assert_eq;

const SURFACE: PixelSize = PixelSize::new(500, 400);
/// The window lies 50 pixels in from the left, 40 from the top, 50 from the
/// right, and 60 from the bottom of the surface.
const GEOMETRY: (i32, i32, i32, i32) = (50, 40, 400, 300);

fn with_a_shadow() -> (TestCompositor, TestClient) {
    let (mut compositor, mut client) = with_one_window();
    client.set_window_geometry(GEOMETRY);
    client.attach_buffer(&mut compositor, SURFACE);
    (compositor, client)
}

fn crop(left: f64, top: f64, right: f64, bottom: f64) -> SourceCrop {
    SourceCrop::new(left, top, right, bottom).expect("the edges are ordered")
}

#[test]
fn a_window_is_the_part_of_its_surface_without_the_shadow() {
    let (compositor, _client) = with_a_shadow();
    let window = only_window(&compositor);
    assert_eq!(window.size, PixelSize::new(400, 300));
    assert_eq!(window.source_crop, crop(0.1, 0.1, 0.9, 0.85));
}

#[test]
fn a_geometry_beyond_the_surface_shows_what_the_surface_has() {
    let (mut compositor, mut client) = with_one_window();
    client.set_window_geometry((-20, -20, 900, 900));
    client.attach_buffer(&mut compositor, SURFACE);
    let window = only_window(&compositor);
    assert_eq!(window.size, SURFACE);
    assert_eq!(window.source_crop, SourceCrop::FULL);

    // Content that lies in subsurfaces alone leaves nothing of the surface itself.
    client.set_window_geometry((600, 600, 100, 100));
    client.attach_buffer(&mut compositor, SURFACE);
    assert_eq!(only_window(&compositor).size, SURFACE);
}

#[test]
fn a_geometry_applies_within_a_viewport() {
    let (mut compositor, mut client) = with_one_window();
    client.set_viewport_source((100.0, 0.0, 200.0, 200.0));
    client.set_viewport_destination(100, 100);
    client.set_window_geometry((10, 20, 80, 60));
    client.attach_buffer(&mut compositor, PixelSize::new(400, 400));
    let window = only_window(&compositor);
    assert_eq!(window.size, PixelSize::new(80, 60));
    assert_eq!(window.source_crop, crop(0.3, 0.1, 0.7, 0.4));
}

#[test]
fn the_pointer_is_aimed_from_the_corner_of_the_window() {
    let (mut compositor, mut client) = with_a_shadow();
    let pointer = client.open_pointer(&mut compositor);
    let sink = only_window(&compositor).sink;
    let surface = client.surface_id().expect("a toplevel was opened");

    // Past the window's edge there is only shadow, which takes no pointer.
    compositor.send(Command::Pointer {
        seat: DEFAULT_SEAT,
        sink,
        position: PixelPoint::new(420.0, 10.0),
    });
    client.settle_quiet(&mut compositor);
    assert_eq!(client.driver().first_enter(&pointer), None);

    compositor.send(Command::Pointer {
        seat: DEFAULT_SEAT,
        sink,
        position: PixelPoint::new(5.0, 7.0),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&pointer).is_some()
    });
    assert_eq!(
        client.driver().first_enter(&pointer),
        Some((surface, 55.0, 47.0)),
        "the client counts from the corner of its surface"
    );
}

#[test]
fn children_are_placed_from_the_corner_of_the_window() {
    let (mut compositor, mut client) = with_a_shadow();
    // A subsurface is placed on its parent's surface, and a popup on its parent's window.
    client.open_subsurface(&mut compositor, (50, 40), PixelSize::new(400, 300));
    client.open_popup(&mut compositor, (30, 20), PixelSize::new(60, 40));

    let placed: Vec<_> = only_window(&compositor)
        .children
        .iter()
        .map(|child| (child.kind, child.position))
        .collect();
    assert_eq!(
        placed,
        vec![
            (ChildKind::Subsurface, SurfaceOffset { x: 0, y: 0 }),
            (ChildKind::Popup, SurfaceOffset { x: 30, y: 20 }),
        ]
    );
}

#[test]
fn the_pointer_reaches_a_popup_where_it_is_drawn() {
    let (mut compositor, mut client) = with_a_shadow();
    let pointer = client.open_pointer(&mut compositor);
    client.open_popup(&mut compositor, (30, 20), PixelSize::new(60, 40));
    compositor.send(Command::Pointer {
        seat: DEFAULT_SEAT,
        sink: only_window(&compositor).sink,
        position: PixelPoint::new(35.0, 28.0),
    });
    client.settle(&mut compositor, |driver| {
        driver.first_enter(&pointer).is_some()
    });
    let (_, x, y) = client
        .driver()
        .first_enter(&pointer)
        .expect("the wait above returned because an enter arrived");
    assert_eq!((x, y), (5.0, 8.0), "the point is relative to the popup");
}
