//! Seat cursors: what `seat:getCursor()` reports for each cursor a client can
//! request, and the image's texture, which comes from the ledger as a window's
//! does.

use lunette_compositor::protocol::{
    CursorImage, PixelSize, SeatCursor, SeatSnapshot, SourceCrop, SurfaceOffset,
};
use pretty_assertions::assert_eq;

use super::*;
use crate::{
    lua::tests::seats::{seat, seated},
    texture::{Alpha, TextureDescription},
};

const CURSOR_SURFACE: u64 = 9;

fn image() -> CursorImage {
    CursorImage {
        surface: surface_id(CURSOR_SURFACE),
        size: PixelSize::new(24, 32),
        source_crop: SourceCrop::new(0.0, 0.5, 1.0, 1.0).expect("ordered"),
        hotspot: SurfaceOffset { x: 3, y: -2 },
    }
}

/// The default seat, showing `cursor`.
fn showing(cursor: SeatCursor) -> Arc<Snapshot> {
    let mut carrier: SeatSnapshot = seat(DEFAULT_SEAT.get(), "lunette", "us");
    carrier.cursor = cursor;
    seated(Vec::new(), vec![carrier])
}

fn install_cursor(session: &TestSession, texture: i64, alpha: Alpha) {
    session.with_textures(|textures| {
        textures.install(
            surface_id(CURSOR_SURFACE),
            FakeTexture(texture),
            TextureDescription {
                size: PixelSize::new(24, 64),
                alpha,
            },
        )
    });
}

#[test]
fn a_seat_reports_the_default_cursor_and_a_hidden_one() {
    let session = session(Vec::new());
    session.begin(showing(SeatCursor::Default));
    let lua = lua(&session);
    let kind: String = run(&lua, "return lunette.defaultSeat():getCursor().kind");
    assert_eq!(kind, "default");

    session.begin(showing(SeatCursor::Hidden));
    let (kind, texture): (String, Option<bool>) = run(
        &lua,
        "local c = lunette.defaultSeat():getCursor() return c.kind, c.texture",
    );
    assert_eq!((kind.as_str(), texture), ("hidden", None));
}

#[test]
fn an_image_cursor_reports_its_size_hotspot_crop_and_texture() {
    let session = session(Vec::new());
    session.begin(showing(SeatCursor::Image(image())));
    install_cursor(&session, 42, Alpha::Present);
    let lua = lua(&session);

    let (kind, id, width, height, x, y, opaque): (String, u64, u32, u32, i32, i32, bool) = run(
        &lua,
        "local c = lunette.defaultSeat():getCursor()
         return c.kind, c.id, c.width, c.height, c.hotspotX, c.hotspotY, c.opaque",
    );
    assert_eq!(kind, "image");
    assert_eq!((id, width, height), (CURSOR_SURFACE, 24, 32));
    assert_eq!((x, y), (3, -2), "a hotspot may lie outside the image");
    assert!(!opaque);

    let (texture, left, top, width, height): (i64, f64, f64, f64, f64) = run(
        &lua,
        "local c = lunette.defaultSeat():getCursor()
         return c.texture, c.crop.x, c.crop.y, c.crop.width, c.crop.height",
    );
    assert_eq!(texture, 42);
    assert_eq!((left, top, width, height), (0.0, 0.5, 1.0, 0.5));
}

#[test]
fn an_image_cursor_follows_the_client_s_rotating_buffers_and_reports_opacity() {
    let session = session(Vec::new());
    session.begin(showing(SeatCursor::Image(image())));
    install_cursor(&session, 42, Alpha::Present);
    let lua = lua(&session);
    assert_eq!(
        run::<i64>(&lua, "return lunette.defaultSeat():getCursor().texture"),
        42
    );

    install_cursor(&session, 43, Alpha::Opaque);
    session.begin(showing(SeatCursor::Image(image())));
    let (texture, opaque): (i64, bool) = run(
        &lua,
        "local c = lunette.defaultSeat():getCursor() return c.texture, c.opaque",
    );
    assert_eq!(texture, 43, "each read names this frame's texture");
    assert!(opaque);
}

#[test]
fn an_image_without_a_texture_this_frame_reports_false_for_it() {
    let session = session(Vec::new());
    session.begin(showing(SeatCursor::Image(image())));
    let lua = lua(&session);
    let (kind, texture): (String, bool) = run(
        &lua,
        "local c = lunette.defaultSeat():getCursor() return c.kind, c.texture",
    );
    assert_eq!(kind, "image");
    assert!(!texture);
}

#[test]
fn a_cursor_is_read_only_and_a_dead_seat_has_none() {
    let session = session(Vec::new());
    session.begin(showing(SeatCursor::Default));
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.defaultSeat()");
    assert!(
        lua.load("held:getCursor().kind = 'hidden'").exec().is_err(),
        "the cursor is a report, not a request"
    );

    session.begin(seated(Vec::new(), Vec::new()));
    assert!(run::<bool>(&lua, "return held:getCursor() == nil"));
}
