// SPDX-License-Identifier: MIT

//! These tests verify the cursor that a seat's snapshot reports: the default
//! shape until a client sets a cursor, a client's cursor surface with its
//! size, crop, and hotspot, a hidden cursor, and the return to the default when
//! the pointer leaves the client. The cursor surface's buffer reaches the frame
//! thread as any surface's does, so the reported surface names a texture.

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

use harness::with_one_window;
use lunette_compositor::{
    test_client::TestClient,
    testing::{DEADLINE, TestCompositor},
};
use lunette_protocol::{
    Command, CursorImage, DEFAULT_SEAT, Event, PixelPoint, PixelSize, SeatCursor, SourceCrop,
    SurfaceId, SurfaceOffset,
};
use pretty_assertions::assert_eq;
use wayland_client::protocol::{wl_pointer::WlPointer, wl_surface::WlSurface};

const CURSOR: PixelSize = PixelSize::new(24, 32);

/// A window whose client has a pointer on the default seat, which has entered
/// the window.
struct Fixture {
    compositor: TestCompositor,
    client: TestClient,
    pointer: WlPointer,
}

impl Fixture {
    fn new() -> Self {
        let (mut compositor, mut client) = with_one_window();
        let pointer = client.open_pointer(&mut compositor);
        let sink = compositor
            .snapshot()
            .windows
            .first()
            .expect("a window is mapped")
            .sink;
        compositor.send(Command::Pointer {
            seat: DEFAULT_SEAT,
            sink,
            position: PixelPoint::new(5.0, 5.0),
        });
        client.settle(&mut compositor, |driver| {
            driver.enter_serial(&pointer).is_some()
        });
        Self {
            compositor,
            client,
            pointer,
        }
    }

    /// Opens a cursor surface with content and returns it with the identifier
    /// its imported buffer was reported under.
    fn open_cursor(&mut self) -> (WlSurface, SurfaceId) {
        self.compositor.drain_events();
        let surface = self.client.open_plain_surface(&mut self.compositor, CURSOR);
        let imported = self
            .compositor
            .drain_events()
            .iter()
            .find_map(|event| match event {
                Event::BufferImported { surface, buffer } if buffer.size() == CURSOR => {
                    Some(*surface)
                }
                _ => None,
            })
            .expect("the cursor surface's buffer was imported");
        (surface, imported)
    }

    fn set_cursor(&mut self, cursor: Option<&WlSurface>, hotspot: (i32, i32)) {
        let pointer = self.pointer.clone();
        self.client
            .set_cursor(&mut self.compositor, &pointer, cursor, hotspot);
    }

    fn cursor(&self) -> SeatCursor {
        self.compositor
            .snapshot()
            .seats
            .iter()
            .find(|seat| seat.seat == DEFAULT_SEAT)
            .expect("the default seat is in the snapshot")
            .cursor
            .clone()
    }

    fn await_cursor(&mut self, expected: &SeatCursor) {
        let deadline = Instant::now() + DEADLINE;
        while self.cursor() != *expected {
            assert!(
                Instant::now() < deadline,
                "the seat's cursor did not become {expected:?}; it is {:?}",
                self.cursor()
            );
            self.client.settle_quiet(&mut self.compositor);
        }
    }
}

fn image(surface: SurfaceId, hotspot: SurfaceOffset) -> SeatCursor {
    SeatCursor::Image(CursorImage {
        surface,
        size: CURSOR,
        source_crop: SourceCrop::FULL,
        hotspot,
    })
}

#[test]
fn a_seat_shows_the_default_cursor_until_a_client_sets_one() {
    let fixture = Fixture::new();
    assert_eq!(fixture.cursor(), SeatCursor::Default);
}

#[test]
fn a_client_s_cursor_surface_is_reported_with_its_size_crop_hotspot_and_texture() {
    let mut fixture = Fixture::new();
    let (surface, imported) = fixture.open_cursor();
    fixture.set_cursor(Some(&surface), (3, 4));
    fixture.await_cursor(&image(imported, SurfaceOffset { x: 3, y: 4 }));
}

#[test]
fn an_offset_commit_moves_the_hotspot_against_it_so_the_image_moves() {
    let mut fixture = Fixture::new();
    let (surface, imported) = fixture.open_cursor();
    fixture.set_cursor(Some(&surface), (3, 4));
    fixture.await_cursor(&image(imported, SurfaceOffset { x: 3, y: 4 }));

    fixture
        .client
        .offset_surface(&mut fixture.compositor, &surface, -2, 1);
    fixture.await_cursor(&image(imported, SurfaceOffset { x: 5, y: 3 }));

    fixture.set_cursor(Some(&surface), (1, 1));
    fixture.await_cursor(&image(imported, SurfaceOffset { x: 1, y: 1 }));
}

#[test]
fn a_client_hides_the_cursor_by_setting_no_surface() {
    let mut fixture = Fixture::new();
    fixture.set_cursor(None, (0, 0));
    fixture.await_cursor(&SeatCursor::Hidden);
}

#[test]
fn leaving_the_client_returns_the_seat_to_the_default_cursor() {
    let mut fixture = Fixture::new();
    let (surface, imported) = fixture.open_cursor();
    fixture.set_cursor(Some(&surface), (0, 0));
    fixture.await_cursor(&image(imported, SurfaceOffset::default()));

    fixture
        .compositor
        .send(Command::PointerLeave { seat: DEFAULT_SEAT });
    fixture.await_cursor(&SeatCursor::Default);
}

#[test]
fn a_cursor_surface_without_content_shows_nothing() {
    let mut fixture = Fixture::new();
    let (surface, imported) = fixture.open_cursor();
    fixture.set_cursor(Some(&surface), (0, 0));
    fixture.await_cursor(&image(imported, SurfaceOffset::default()));

    fixture
        .client
        .destroy_surface(&mut fixture.compositor, &surface);
    fixture.await_cursor(&SeatCursor::Hidden);
}
