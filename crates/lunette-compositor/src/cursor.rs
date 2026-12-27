// SPDX-License-Identifier: GPL-3.0-only

//! The cursor each seat's pointer shows.
//!
//! smithay reports a client's `wl_pointer.set_cursor` through
//! `SeatHandler::cursor_image`, whose handler in `src/wayvr/comp.rs` calls
//! [`Application::set_cursor_image`]. It also reports the default shape when
//! the pointer enters another surface or leaves every surface, so a seat never
//! keeps the cursor of a client it has left. The record kept here is what the
//! seat snapshot reports.
//!
//! The compositor does not advertise `wp_cursor_shape_manager_v1`. A client
//! without it draws each shape from its own cursor theme into a surface, which
//! Lua can draw, while lunette has no theme to draw a named shape from. The
//! only named cursor smithay then reports is its default.

use smithay::{
    input::{
        Seat,
        pointer::{CursorIcon, CursorImageStatus, CursorImageSurfaceData},
    },
    reexports::wayland_server::{Resource, protocol::wl_surface::WlSurface},
    wayland::compositor::{SurfaceAttributes, with_states},
};
use tracing::debug;

use crate::{
    protocol::{CursorImage, PixelSize, SeatCursor, SurfaceId, SurfaceOffset},
    surface::committed_view,
    wayvr::comp::Application,
};

/// The cursor a client last requested for one seat.
#[derive(Debug, Default)]
pub(crate) enum CursorRequest {
    Hidden,
    /// smithay's default before any client sets a cursor.
    #[default]
    Default,
    Surface {
        surface: WlSurface,
        id: SurfaceId,
        /// The hotspot the client set, moved against the offsets it has
        /// committed to the surface since.
        hotspot: SurfaceOffset,
    },
}

impl CursorRequest {
    /// The cursor as the seat snapshot reports it.
    pub(crate) fn snapshot(&self) -> SeatCursor {
        match self {
            Self::Hidden => SeatCursor::Hidden,
            Self::Default => SeatCursor::Default,
            Self::Surface {
                surface,
                id,
                hotspot,
            } => {
                if !surface.is_alive() {
                    return SeatCursor::Hidden;
                }
                with_states(surface, committed_view).map_or(
                    SeatCursor::Hidden,
                    |(size, source_crop)| {
                        SeatCursor::Image(CursorImage {
                            surface: *id,
                            size: PixelSize::new(
                                u32::try_from(size.w).unwrap_or(0),
                                u32::try_from(size.h).unwrap_or(0),
                            ),
                            source_crop,
                            hotspot: *hotspot,
                        })
                    },
                )
            }
        }
    }
}

impl Application {
    /// Records the cursor a client requested for `seat`.
    pub(crate) fn set_cursor_image(&mut self, seat: &Seat<Self>, image: CursorImageStatus) {
        let request = match image {
            CursorImageStatus::Hidden => CursorRequest::Hidden,
            CursorImageStatus::Named(icon) => {
                if icon != CursorIcon::Default {
                    debug!(shape = icon.name(), "a named cursor stands as the default");
                }
                CursorRequest::Default
            }
            CursorImageStatus::Surface(surface) => {
                let id = self.surfaces.id_for(&surface);
                let hotspot = set_hotspot(&surface);
                CursorRequest::Surface {
                    surface,
                    id,
                    hotspot,
                }
            }
        };
        let Some(entry) = self.seats.id_of(seat).and_then(|id| self.seats.get_mut(id)) else {
            return;
        };
        debug!(seat = %entry.id(), cursor = ?request, "a client set a seat's cursor");
        entry.set_cursor(request);
        self.touch();
    }

    /// Moves the hotspot of each seat's cursor image against the offset a
    /// commit to the image carries, and republishes the image's content.
    ///
    /// `wl_surface.offset`, or the position given to `wl_surface.attach`
    /// before version 5, moves the image relative to the pointer.
    pub(crate) fn remember_cursor_image(&mut self, committed: &WlSurface) {
        let shows = |request: &CursorRequest| matches!(request, CursorRequest::Surface { surface, .. } if surface == committed);
        if !self.seats.iter().any(|entry| shows(entry.cursor())) {
            return;
        }
        let delta = with_states(committed, |states| {
            states
                .cached_state
                .get::<SurfaceAttributes>()
                .current()
                .buffer_delta
                .take()
        });
        if let Some(delta) = delta {
            // A client may show one surface on the pointers of several seats.
            for entry in self.seats.iter_mut() {
                if let CursorRequest::Surface {
                    surface, hotspot, ..
                } = entry.cursor_mut()
                    && surface == committed
                {
                    *hotspot = SurfaceOffset {
                        x: hotspot.x.saturating_sub(delta.x),
                        y: hotspot.y.saturating_sub(delta.y),
                    };
                }
            }
        }
        self.touch();
    }

    /// Hides the cursor of each seat that showed a destroyed surface, which
    /// has no content left to show.
    pub(crate) fn forget_cursor_image(&mut self, destroyed: &WlSurface) {
        let mut forgot = false;
        for entry in self.seats.iter_mut() {
            if matches!(entry.cursor(), CursorRequest::Surface { surface, .. } if surface == destroyed)
            {
                entry.set_cursor(CursorRequest::Hidden);
                forgot = true;
            }
        }
        if forgot {
            self.touch();
        }
    }
}

/// The hotspot that `wl_pointer.set_cursor` gave the surface, which smithay
/// stores on the surface in logical coordinates.
fn set_hotspot(surface: &WlSurface) -> SurfaceOffset {
    with_states(surface, |states| {
        states
            .data_map
            .get::<CursorImageSurfaceData>()
            .map(|attributes| {
                let hotspot = attributes
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .hotspot;
                SurfaceOffset {
                    x: hotspot.x,
                    y: hotspot.y,
                }
            })
    })
    .unwrap_or_default()
}
