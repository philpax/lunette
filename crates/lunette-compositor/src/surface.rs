// SPDX-License-Identifier: GPL-3.0-only

//! Per-surface state for the compositor's commit path.
//!
//! [`SurfaceRegistry`] maps compositor-thread `wl_surface` objects to stable
//! [`SurfaceId`] values that can cross to the main thread, and keeps a weak
//! handle to each so the graphics handover can find the buffers they retain.
//!
//! [`BufferImporter`] separates Wayland buffer handling from graphics-device
//! imports. `lunette-protocol` declares the seam and `lunette` implements it
//! over the graphics device; compositor tests substitute a device-free fake.
//!
//! The bookkeeping a commit does for lunette's windows and the frame thread is
//! here too: the content-type hint, the committed size, the reports when a
//! surface loses its content, and the copy of a `wl_shm` buffer from its offset
//! in the client's pool.

use std::collections::HashMap;

pub(crate) use lunette_protocol::{
    BufferImporter, ImportFailed, PixelBuffer, PixelFormat as ShmFormat, ShmLayout,
};
use smithay::{
    backend::allocator::dmabuf::Dmabuf,
    reexports::{
        wayland_protocols::wp::content_type::v1::server::wp_content_type_v1,
        wayland_server::{
            Resource, Weak,
            backend::ObjectId,
            protocol::{wl_buffer, wl_output, wl_shm, wl_surface::WlSurface},
        },
    },
    utils::{Logical, Point, Rectangle, Size},
    wayland::{
        compositor::{SurfaceData, with_states},
        shell::xdg::{SurfaceCachedState, XdgToplevelSurfaceData},
        shm::with_buffer_contents,
    },
};

use crate::{
    config::DEFAULT_OUTPUT,
    output::window_limit,
    protocol::{ContentType, Event, ImportedImage, PixelSize, SourceCrop, SurfaceId},
    wayvr::{SurfaceBufWithImage, comp::Application},
};

/// Maps compositor-thread surface objects to stable identifiers.
///
/// Identifiers are minted in order and never reused, so a stale [`SurfaceId`]
/// cannot refer to a different surface.
#[derive(Debug, Default)]
pub(crate) struct SurfaceRegistry {
    ids: HashMap<ObjectId, (SurfaceId, Weak<WlSurface>)>,
    minted: u64,
}

impl SurfaceRegistry {
    /// Returns the stable identifier for a surface, minting one on first sight.
    pub(crate) fn id_for(&mut self, surface: &WlSurface) -> SurfaceId {
        if let Some((id, _)) = self.ids.get(&surface.id()) {
            return *id;
        }

        self.minted += 1;
        let id = SurfaceId::new(self.minted).unwrap_or_else(|| {
            unreachable!("the counter starts at one and only increases, so it is never zero")
        });
        self.ids.insert(surface.id(), (id, surface.downgrade()));
        id
    }

    /// Whether an identifier still names a live surface.
    #[must_use]
    pub(crate) fn knows(&self, id: SurfaceId) -> bool {
        self.ids.values().any(|(known, _)| *known == id)
    }

    /// Removes a destroyed surface's identifier and returns it.
    pub(crate) fn forget(&mut self, surface: &WlSurface) -> Option<SurfaceId> {
        self.ids.remove(&surface.id()).map(|(id, _)| id)
    }

    /// The live surfaces with their identifiers.
    pub(crate) fn live(&self) -> impl Iterator<Item = (SurfaceId, WlSurface)> + '_ {
        self.ids
            .values()
            .filter_map(|(id, surface)| Some((*id, surface.upgrade().ok()?)))
    }
}

/// An importer used while a graphics restart has no device available.
///
/// It rejects imports so the commit path releases the client buffer and preserves
/// the surface's previous content until the client draws again. The compositor keeps
/// this implementation and does not use an optional importer, so every call follows
/// the same stateful interface.
#[derive(Debug)]
pub(crate) struct NoGraphics;

impl BufferImporter for NoGraphics {
    fn accepts_imports(&self) -> bool {
        false
    }

    fn import_dmabuf(&mut self, _dmabuf: &Dmabuf) -> Result<ImportedImage, ImportFailed> {
        Err(ImportFailed::new(NO_DEVICE))
    }

    fn import_shm(
        &mut self,
        _pixels: &[u8],
        _layout: ShmLayout,
    ) -> Result<PixelBuffer, ImportFailed> {
        Err(ImportFailed::new(NO_DEVICE))
    }

    fn sweep(&mut self) {}
}

const NO_DEVICE: &str = "lunette has no graphics device while a restart is in progress";

/// The packed pixel format of a `wl_shm` format, or `None` for one lunette does
/// not import.
pub(crate) fn shm_format(format: wl_shm::Format) -> Option<ShmFormat> {
    match format {
        wl_shm::Format::Argb8888 => Some(ShmFormat::Argb8888),
        wl_shm::Format::Xrgb8888 => Some(ShmFormat::Xrgb8888),
        _ => None,
    }
}

/// A client's requested buffer transform before display.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum BufferTransform {
    #[default]
    Normal,
    Rotated90,
    Rotated180,
    Rotated270,
    Flipped,
    Flipped90,
    Flipped180,
    Flipped270,
}

impl BufferTransform {
    /// Converts a protocol transform when it is known to this implementation.
    ///
    /// Unknown values are rejected; a value unknown to this implementation is
    /// not treated as `Normal`.
    #[must_use]
    pub fn from_protocol(transform: wl_output::Transform) -> Option<Self> {
        match transform {
            wl_output::Transform::Normal => Some(Self::Normal),
            wl_output::Transform::_90 => Some(Self::Rotated90),
            wl_output::Transform::_180 => Some(Self::Rotated180),
            wl_output::Transform::_270 => Some(Self::Rotated270),
            wl_output::Transform::Flipped => Some(Self::Flipped),
            wl_output::Transform::Flipped90 => Some(Self::Flipped90),
            wl_output::Transform::Flipped180 => Some(Self::Flipped180),
            wl_output::Transform::Flipped270 => Some(Self::Flipped270),
            _ => None,
        }
    }

    #[must_use]
    pub const fn swaps_axes(self) -> bool {
        matches!(
            self,
            Self::Rotated90 | Self::Rotated270 | Self::Flipped90 | Self::Flipped270
        )
    }
}

/// The size of an image lunette imported from a client buffer.
///
/// Upstream's `SurfaceBufWithImage` keeps the image itself. lunette's images
/// belong to the frame thread, which receives each one in
/// `Event::BufferImported`, so the compositor keeps only the extent it needs
/// for sizes and hit tests.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ImportedExtent {
    pub(crate) size: PixelSize,
}

impl ImportedExtent {
    pub(crate) const fn extent_2d(&self) -> [u32; 2] {
        [self.size.width, self.size.height]
    }
}

impl SurfaceBufWithImage {
    /// The image's extent in surface axes. A quarter turn exchanges the
    /// buffer's axes, which upstream does not account for.
    pub(crate) const fn oriented_extent(&self) -> [u32; 2] {
        let extent = self.image.extent_2d();
        if self.transform.swaps_axes() {
            [extent[1], extent[0]]
        } else {
            extent
        }
    }
}

impl Application {
    /// Records the client's content-type hint for Lua's throttling policy.
    pub(crate) fn remember_content_type(&mut self, id: SurfaceId, content_type: ContentType) {
        if let Some(window) = self.windows.by_surface_mut(id)
            && window.remember_content_type(content_type)
        {
            self.touch();
        }
    }

    /// Records a window's committed size and source crop, mapping it on its
    /// first content.
    pub(crate) fn remember_committed_size(&mut self, surface: &WlSurface, id: SurfaceId) {
        self.remember_drag_icon(surface);
        self.remember_cursor_image(surface);
        let Some(view) = with_states(surface, window_view) else {
            return;
        };
        let monitor = self.output_bounds(
            self.windows
                .by_surface(id)
                .map_or(DEFAULT_OUTPUT, |window| window.output),
        );
        let largest = self.config.window_limit;
        let Some(window) = self.windows.by_surface_mut(id) else {
            return;
        };

        // Size limits can change at any commit, so refresh them before sizing.
        let limited = window.refresh_constraints(window_limit(surface, monitor, largest));
        // Only a commit that acknowledged the pending configure settles it.
        let configure_serial = with_states(window.toplevel.wl_surface(), |states| {
            states
                .data_map
                .get::<XdgToplevelSurfaceData>()
                .and_then(|data| data.lock().ok().and_then(|data| data.current_serial))
        });
        let opened = window.map().then_some(window.id);
        let resized = window.remember_committed_size(view.size, configure_serial);
        let answered = window.settle_request();
        let cropped = window.remember_source_crop(view.source_crop)
            | window.remember_geometry_origin(view.origin);

        if opened.is_some() || resized || answered || cropped || limited {
            self.touch();
        }
        if let Some(window) = opened {
            self.report(Event::WindowOpened { window });
        }
    }

    /// Unmaps a surface after a null-buffer commit. A later commit may remap the
    /// same window, so its identifier remains stable. Reports `WindowClosed`
    /// before `SurfaceGone` so consumers observe the window before its texture
    /// is dropped.
    pub(crate) fn unmap_surface(&mut self, id: SurfaceId) {
        self.touch();

        if let Some(window) = self.windows.by_surface_mut(id)
            && window.unmap()
        {
            let window = window.id;
            self.report(Event::WindowClosed { window });
        }

        self.report(Event::SurfaceGone { surface: id });
    }

    /// Releases the state retained for a destroyed surface. Releasing its
    /// retained `wl_buffer` lets the client's dmabuf be collected.
    pub(crate) fn forget_surface(&mut self, surface: &WlSurface) {
        self.forget_cursor_image(surface);
        let Some(id) = self.surfaces.forget(surface) else {
            return;
        };

        // The surface's callbacks are destroyed with it; answering them would
        // be a protocol error.
        self.pending_frame_callbacks.remove(&id);
        self.forget_pacing(id);
        if let Some(buffer) = with_states(surface, SurfaceBufWithImage::remove_from_surface) {
            buffer.release();
        }
        self.report(Event::SurfaceGone { surface: id });
    }
}

/// Converts the protocol's non-exhaustive content-type hint to lunette's closed
/// set. Unknown future variants become [`ContentType::None`].
pub(crate) fn protocol_content_type(reported: wp_content_type_v1::Type) -> ContentType {
    match reported {
        wp_content_type_v1::Type::Photo => ContentType::Photo,
        wp_content_type_v1::Type::Video => ContentType::Video,
        wp_content_type_v1::Type::Game => ContentType::Game,
        _ => ContentType::None,
    }
}

/// Copies a `wl_shm` buffer's own pixels out of the client's pool.
///
/// The buffer starts at its offset in the pool, and the pool must hold its
/// whole stride and height from there. Only the buffer is copied, not the rest
/// of the pool.
pub(crate) fn copy_shm(buffer: &wl_buffer::WlBuffer) -> Result<(Vec<u8>, ShmLayout), String> {
    let outcome = with_buffer_contents(buffer, |pointer, length, data| {
        let Some(format) = shm_format(data.format) else {
            return Err(format!("unsupported wl_shm format {:?}", data.format));
        };

        let size = match (u32::try_from(data.width), u32::try_from(data.height)) {
            (Ok(width), Ok(height)) => PixelSize::new(width, height),
            _ => return Err("a wl_shm buffer declared a negative size".to_owned()),
        };
        let Ok(stride) = u32::try_from(data.stride) else {
            return Err("a wl_shm buffer declared a negative stride".to_owned());
        };
        let Ok(offset) = usize::try_from(data.offset) else {
            return Err("a wl_shm buffer declared a negative offset".to_owned());
        };

        let needed = usize::try_from(stride)
            .ok()
            .and_then(|stride| stride.checked_mul(size.height as usize))
            .and_then(|bytes| bytes.checked_add(offset))
            .filter(|needed| *needed <= length);
        let Some(needed) = needed else {
            return Err("a wl_shm buffer is smaller than its own stride implies".to_owned());
        };

        // SAFETY: `with_buffer_contents` guarantees the pointer addresses
        // `length` readable bytes of the client's pool for the duration of
        // this call, and the bounds check above keeps the slice inside it.
        let pixels = unsafe { std::slice::from_raw_parts(pointer.add(offset), needed - offset) };

        Ok((
            pixels.to_vec(),
            ShmLayout {
                size,
                stride,
                format,
            },
        ))
    });

    match outcome {
        Ok(gathered) => gathered,
        Err(error) => Err(format!("could not read a shared-memory buffer: {error}")),
    }
}

/// A surface's committed size in surface coordinates and the part of its
/// buffer it shows, or `None` while it has no content.
pub(crate) fn committed_view(states: &SurfaceData) -> Option<(Size<i32, Logical>, SourceCrop)> {
    let buffer = SurfaceBufWithImage::get_from_surface(states)?;
    let [left, top, right, bottom] = buffer.source_uv(states).map(f64::from);
    // `source_uv` clamps each edge into the buffer, and smithay refuses a
    // source rectangle without a positive size, so the edges are ordered. The
    // full buffer stands in if they ever were not.
    let source_crop = SourceCrop::new(left, top, right, bottom).unwrap_or(SourceCrop::FULL);
    Some((buffer.logical_size(states), source_crop))
}

/// The part of a toplevel's surface that is its window.
struct WindowView {
    /// Where the part starts in the surface.
    origin: Point<i32, Logical>,
    size: Size<i32, Logical>,
    /// The part of the buffer that shows it.
    source_crop: SourceCrop,
}

/// A toplevel's window geometry within its committed surface, or the whole
/// surface where the client declares none. A client that draws its own shadow
/// leaves the shadow outside the geometry, and every configure size, popup
/// position, and size limit refers to the geometry.
fn window_view(states: &SurfaceData) -> Option<WindowView> {
    let (surface, crop) = committed_view(states)?;
    let whole = Rectangle::from_size(surface);
    let declared = states
        .cached_state
        .get::<SurfaceCachedState>()
        .current()
        .geometry;
    // A geometry can also cover subsurfaces outside the surface, which has no
    // pixels there.
    let shown = declared
        .and_then(|geometry| geometry.intersection(whole))
        .filter(|shown| !shown.is_empty())
        .unwrap_or(whole);
    let within = |low: f64, high: f64, edge: i32, extent: i32| {
        (low + (high - low) * f64::from(edge) / f64::from(extent)).clamp(low, high)
    };
    let source_crop = SourceCrop::new(
        within(crop.left(), crop.right(), shown.loc.x, surface.w),
        within(crop.top(), crop.bottom(), shown.loc.y, surface.h),
        within(
            crop.left(),
            crop.right(),
            shown.loc.x + shown.size.w,
            surface.w,
        ),
        within(
            crop.top(),
            crop.bottom(),
            shown.loc.y + shown.size.h,
            surface.h,
        ),
    )
    .unwrap_or(crop);
    Some(WindowView {
        origin: shown.loc,
        size: shown.size,
        source_crop,
    })
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn only_the_two_mandatory_shm_formats_are_accepted() {
        assert_eq!(
            shm_format(wl_shm::Format::Argb8888),
            Some(ShmFormat::Argb8888)
        );
        assert_eq!(
            shm_format(wl_shm::Format::Xrgb8888),
            Some(ShmFormat::Xrgb8888)
        );
        assert_eq!(shm_format(wl_shm::Format::Rgb332), None);
        assert_eq!(shm_format(wl_shm::Format::Abgr16161616), None);
    }
}
