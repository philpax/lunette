use crate::protocol::{PixelSize, SourceCrop, SurfaceId, SurfaceOffset};

/// The cursor that a seat's pointer shows, as the client under it requested.
///
/// A client sets the cursor for the seat whose pointer entered its surface.
/// When the pointer enters another surface or leaves every surface, the seat
/// returns to [`SeatCursor::Default`] until the next client sets one.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum SeatCursor {
    /// The client hides the cursor. A cursor surface without content shows
    /// nothing, so it is reported here too.
    Hidden,
    /// The compositor's own cursor.
    ///
    /// The compositor does not advertise `wp_cursor_shape_manager_v1`, so a
    /// client cannot name another shape, and draws one into a surface instead.
    #[default]
    Default,
    /// The client draws its cursor into a surface.
    Image(CursorImage),
}

/// A cursor surface, with what drawing it at the pointer needs.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CursorImage {
    pub surface: SurfaceId,
    /// The size of the image's content in surface coordinates, as
    /// [`crate::protocol::WindowSnapshot::size`] is a window's.
    pub size: PixelSize,
    /// The part of the buffer the image shows.
    pub source_crop: SourceCrop,
    /// The point of the image that sits at the pointer, from the image's
    /// top-left corner in surface coordinates. It can lie outside the image.
    pub hotspot: SurfaceOffset,
}
