// SPDX-License-Identifier: MIT

//! A window's snapshot reports its popups and subsurfaces, so a consumer can
//! draw what the compositor hit-tests. `surface_routing.rs` covers the hit
//! tests themselves.
//!
//! The harness runs the real compositor with a client connected over an
//! in-process `UnixStream::pair()` and a fake buffer importer, so these tests do
//! not require a GPU.

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use harness::{only_window, with_one_window};
use lunette_compositor::testing::TestCompositor;
use lunette_protocol::{ChildKind, ChildSurface, PixelSize, SourceCrop, Stacking, SurfaceOffset};
use pretty_assertions::assert_eq;

const POPUP_ORIGIN: (i32, i32) = (100, 80);
const POPUP_SIZE: PixelSize = PixelSize::new(120, 60);
const SUBSURFACE_ORIGIN: (i32, i32) = (30, 40);
const SUBSURFACE_SIZE: PixelSize = PixelSize::new(50, 20);

fn children(compositor: &TestCompositor) -> Vec<ChildSurface> {
    only_window(compositor).children
}

/// What the snapshot reports, without the identifiers a test cannot predict.
fn shapes(compositor: &TestCompositor) -> Vec<(ChildKind, Stacking, SurfaceOffset, PixelSize)> {
    children(compositor)
        .iter()
        .map(|child| (child.kind, child.stacking, child.position, child.size))
        .collect()
}

fn offset((x, y): (i32, i32)) -> SurfaceOffset {
    SurfaceOffset { x, y }
}

#[test]
fn a_window_without_popups_or_subsurfaces_reports_no_children() {
    let (compositor, _client) = with_one_window();

    assert_eq!(children(&compositor), Vec::new());
}

#[test]
fn a_popup_is_reported_above_the_window_at_its_origin() {
    let (mut compositor, mut client) = with_one_window();
    client.open_popup(&mut compositor, POPUP_ORIGIN, POPUP_SIZE);

    let reported = children(&compositor);
    assert_eq!(
        shapes(&compositor),
        vec![(
            ChildKind::Popup,
            Stacking::Above,
            offset(POPUP_ORIGIN),
            POPUP_SIZE
        )]
    );
    assert_eq!(reported[0].source_crop, SourceCrop::FULL);
    assert_ne!(
        reported[0].surface,
        only_window(&compositor).surface,
        "the popup has a surface of its own"
    );
}

#[test]
fn a_subsurface_is_reported_at_its_position() {
    let (mut compositor, mut client) = with_one_window();
    client.open_subsurface(&mut compositor, SUBSURFACE_ORIGIN, SUBSURFACE_SIZE);

    assert_eq!(
        shapes(&compositor),
        vec![(
            ChildKind::Subsurface,
            Stacking::Above,
            offset(SUBSURFACE_ORIGIN),
            SUBSURFACE_SIZE
        )]
    );
}

#[test]
fn a_subsurface_placed_below_its_parent_is_reported_below_and_first() {
    let (mut compositor, mut client) = with_one_window();
    let below = client.open_subsurface(&mut compositor, (0, 0), SUBSURFACE_SIZE);
    client.open_subsurface(&mut compositor, SUBSURFACE_ORIGIN, SUBSURFACE_SIZE);
    client.place_subsurface_below_parent(&mut compositor, &below);

    let stacking: Vec<_> = children(&compositor)
        .iter()
        .map(|child| (child.stacking, child.position))
        .collect();
    assert_eq!(
        stacking,
        vec![
            (Stacking::Below, offset((0, 0))),
            (Stacking::Above, offset(SUBSURFACE_ORIGIN)),
        ],
        "children are listed in the order they are drawn, bottom first",
    );
}

#[test]
fn a_nested_popup_follows_its_parent_at_the_accumulated_origin() {
    let (mut compositor, mut client) = with_one_window();
    let menu = client.open_popup(&mut compositor, (10, 10), PixelSize::new(200, 200));
    client.open_nested_popup(&mut compositor, &menu, (50, 50), PixelSize::new(80, 80));

    let positions: Vec<_> = children(&compositor)
        .iter()
        .map(|child| child.position)
        .collect();
    assert_eq!(positions, vec![offset((10, 10)), offset((60, 60))]);
}

#[test]
fn popups_are_drawn_above_every_subsurface() {
    let (mut compositor, mut client) = with_one_window();
    client.open_popup(&mut compositor, POPUP_ORIGIN, POPUP_SIZE);
    client.open_subsurface(&mut compositor, SUBSURFACE_ORIGIN, SUBSURFACE_SIZE);

    let kinds: Vec<_> = children(&compositor)
        .iter()
        .map(|child| child.kind)
        .collect();
    assert_eq!(kinds, vec![ChildKind::Subsurface, ChildKind::Popup]);
}

#[test]
fn a_child_without_content_is_not_reported() {
    let (mut compositor, mut client) = with_one_window();
    client.open_bufferless_popup(&mut compositor, POPUP_ORIGIN, POPUP_SIZE, &[(0, 0, 10, 10)]);
    client.open_bufferless_subsurface(&mut compositor, SUBSURFACE_ORIGIN);

    assert_eq!(children(&compositor), Vec::new());
}

#[test]
fn an_unmapped_popup_leaves_the_next_snapshot() {
    let (mut compositor, mut client) = with_one_window();
    let popup = client.open_popup(&mut compositor, POPUP_ORIGIN, POPUP_SIZE);
    assert_eq!(children(&compositor).len(), 1);

    client.unmap_surface(&mut compositor, &popup);

    assert_eq!(children(&compositor), Vec::new());
}

#[test]
fn a_moved_subsurface_is_reported_at_its_new_position() {
    // The move commits no new buffer, so only the tree has changed.
    let (mut compositor, mut client) = with_one_window();
    let child = client.open_subsurface(&mut compositor, SUBSURFACE_ORIGIN, SUBSURFACE_SIZE);

    client.move_subsurface(&mut compositor, &child, (200, 100));

    assert_eq!(
        children(&compositor)
            .iter()
            .map(|child| child.position)
            .collect::<Vec<_>>(),
        vec![offset((200, 100))]
    );
}
