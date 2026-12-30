// SPDX-License-Identifier: GPL-3.0-only

//! lunette's methods over WayVR's windows: what Lua's window snapshot
//! reports, the lookups by lunette's identifiers, and the size limits.
//!
//! A window stays tracked while unmapped, and its `WindowId` and `SinkId` stay
//! stable if it maps again. The client's size limits are read again at every
//! commit, because a client may change them; upstream reads them once, in
//! `tick_events`, where `size_constraints` comes from.

use smithay::{
    utils::{Logical, Size},
    wayland::{
        compositor::with_states,
        shell::xdg::{SurfaceCachedState, ToplevelSurface},
    },
};

use crate::{
    protocol::{
        ContentType, OutputId, PixelSize, ResizeRequest, SinkId, SourceCrop, SurfaceId,
        ToplevelState, WindowId, WindowSnapshot,
    },
    wayvr::window::{Window, WindowManager},
};

impl Window {
    /// The last size the client committed. Configure requests do not change it
    /// until the client commits content.
    pub(crate) const fn size(&self) -> PixelSize {
        PixelSize::new(self.size_x, self.size_y)
    }

    /// Refreshes the client's size limits before sizing, with the same floor
    /// on the maximum that `new` applies, and answers whether the limits that
    /// the snapshot publishes changed.
    pub(crate) fn refresh_constraints(&mut self, bounds: Size<i32, Logical>) -> bool {
        let published = self.configure_limits();
        let (min_size, max_size) = size_constraints(&self.toplevel, bounds);
        self.bounds = bounds;
        self.min_size = min_size;
        self.max_size = max_size.clamp(Size::new(160, 160), bounds);
        self.configure_limits() != published
    }

    /// The least and the greatest size a configure asks of the client: the
    /// limits `clamp_configure_size` holds a request within.
    pub(crate) fn configure_limits(&self) -> (Size<i32, Logical>, Size<i32, Logical>) {
        // Clamping the smallest and the largest sizes there are yields the
        // limits themselves, because the minimum is at least one pixel and
        // neither limit exceeds the bounds.
        (
            self.clamp_configure_size(Size::new(1, 1), self.bounds),
            self.clamp_configure_size(self.bounds, self.bounds),
        )
    }

    /// The limits as sizes of the surface, which is what the snapshot reports
    /// and what Lua asks for.
    fn surface_limits(&self) -> (Size<i32, Logical>, Size<i32, Logical>) {
        let (min_size, max_size) = self.configure_limits();
        (min_size + self.margins, max_size + self.margins)
    }

    /// Records how far the surface extends beyond the window geometry, and
    /// answers whether the limits that the snapshot publishes changed.
    pub(crate) fn remember_margins(&mut self, surface: Size<i32, Logical>) -> bool {
        let geometry = with_states(self.toplevel.wl_surface(), |states| {
            states
                .cached_state
                .get::<SurfaceCachedState>()
                .current()
                .geometry
        });
        // A geometry can also cover subsurfaces that lie outside the surface.
        let margins = geometry.map_or_else(Size::default, |geometry| {
            Size::new(
                (surface.w - geometry.size.w).max(0),
                (surface.h - geometry.size.h).max(0),
            )
        });
        replace_if_changed(&mut self.margins, margins)
    }

    /// The window geometry that makes the client's surface as large as `size`.
    pub(crate) fn geometry_for(&self, size: Size<i32, Logical>) -> Size<i32, Logical> {
        Size::new(
            (size.w - self.margins.w).max(1),
            (size.h - self.margins.h).max(1),
        )
    }

    /// Records a size request before its configure is sent.
    pub(crate) const fn note_request(&mut self, request: ResizeRequest) {
        self.requested = Some(request);
    }

    /// Records that the client answered the latest size request once no
    /// configure awaits its acknowledgement, and answers whether that changed
    /// what the snapshot reports. A request whose size matched a pending
    /// configure sent nothing of its own, so the answer to that configure
    /// answers it, and so does the answer to a configure that replaced it.
    pub(crate) fn settle_request(&mut self) -> bool {
        if self.pending_configure.is_some() || self.acknowledged == self.requested {
            return false;
        }
        self.acknowledged = self.requested;
        true
    }

    /// Marks the window mapped after a buffer commit, and returns whether it
    /// was unmapped before.
    pub(crate) fn map(&mut self) -> bool {
        !std::mem::replace(&mut self.mapped, true)
    }

    /// Marks the window unmapped after a null-buffer commit. A later buffer
    /// commit can map the same window and retain its identifiers.
    pub(crate) fn unmap(&mut self) -> bool {
        self.pending_configure = None;
        std::mem::replace(&mut self.mapped, false)
    }

    pub(crate) fn set_title(&mut self, title: Option<String>) -> bool {
        replace_if_changed(&mut self.title, title)
    }

    pub(crate) fn set_app_id(&mut self, app_id: Option<String>) -> bool {
        replace_if_changed(&mut self.app_id, app_id)
    }

    pub(crate) fn set_state(&mut self, state: ToplevelState, held: bool) -> bool {
        if held {
            self.states.insert(state)
        } else {
            self.states.remove(&state)
        }
    }

    pub(crate) fn remember_content_type(&mut self, content_type: ContentType) -> bool {
        replace_if_changed(&mut self.content_type, content_type)
    }

    pub(crate) fn remember_source_crop(&mut self, source_crop: SourceCrop) -> bool {
        replace_if_changed(&mut self.source_crop, source_crop)
    }

    /// The decoration mode is kept per surface by `Application`, which
    /// passes it in.
    pub(crate) fn snapshot(&self, server_side_decorations: bool) -> WindowSnapshot {
        let (min_size, max_size) = self.surface_limits();
        WindowSnapshot {
            window: self.id,
            surface: self.surface,
            sink: self.sink,
            process: self.process,
            output: self.output,
            title: self.title.clone(),
            app_id: self.app_id.clone(),
            size: self.size(),
            min_size: Some(pixel_size(min_size)),
            max_size: Some(pixel_size(max_size)),
            acknowledged: self.acknowledged,
            parent: None,
            states: self.states.clone(),
            content_type: self.content_type,
            source_crop: self.source_crop,
            server_side_decorations,
            children: self.children.clone(),
        }
    }
}

impl WindowManager {
    pub(crate) fn get(&self, id: WindowId) -> Option<&Window> {
        self.windows.values().find(|window| window.id == id)
    }

    pub(crate) fn get_mut(&mut self, id: WindowId) -> Option<&mut Window> {
        self.windows.values_mut().find(|window| window.id == id)
    }

    pub(crate) fn by_sink(&self, sink: SinkId) -> Option<&Window> {
        self.windows.values().find(|window| window.sink == sink)
    }

    pub(crate) fn by_surface(&self, surface: SurfaceId) -> Option<&Window> {
        self.windows
            .values()
            .find(|window| window.surface == surface)
    }

    pub(crate) fn by_surface_mut(&mut self, surface: SurfaceId) -> Option<&mut Window> {
        self.windows
            .values_mut()
            .find(|window| window.surface == surface)
    }

    pub(crate) fn by_toplevel_mut(&mut self, toplevel: &ToplevelSurface) -> Option<&mut Window> {
        let handle = self.find_window_handle(toplevel)?;
        self.windows.get_mut(handle)
    }

    pub(crate) fn mapped(&self) -> impl Iterator<Item = &Window> {
        self.windows.values().filter(|window| window.mapped)
    }

    /// Includes unmapped windows so an output change configures them before their
    /// first buffer commit.
    pub(crate) fn on_output(&mut self, output: OutputId) -> impl Iterator<Item = &mut Window> {
        self.windows
            .values_mut()
            .filter(move |window| window.output == output)
    }

    /// Reassigns windows before a withdrawn output is rescaled. Snapshot
    /// identity and configure bounds use the window's output.
    pub(crate) fn move_to_output(&mut self, from: OutputId, to: OutputId) {
        for window in self.windows.values_mut() {
            if window.output == from {
                window.output = to;
            }
        }
    }
}

/// The identifiers lunette gives a window, which Lua sees.
pub(crate) struct WindowIds {
    pub(crate) id: WindowId,
    pub(crate) sink: SinkId,
    pub(crate) surface: SurfaceId,
    pub(crate) output: OutputId,
}

/// Reads the current size limits from the surface's cached xdg state. An empty
/// minimum means one pixel, and an empty maximum means the largest size a window is asked for.
pub(crate) fn size_constraints(
    toplevel: &ToplevelSurface,
    bounds: Size<i32, Logical>,
) -> (Size<i32, Logical>, Size<i32, Logical>) {
    with_states(toplevel.wl_surface(), |state| {
        let mut guard = state.cached_state.get::<SurfaceCachedState>();
        let current = guard.current();

        let mut min_size = current.min_size;
        let mut max_size = current.max_size;

        if min_size.is_empty() {
            min_size = Size::new(1, 1);
        }

        if max_size.is_empty() {
            max_size = bounds;
        } else {
            max_size = max_size.clamp(Size::new(1, 1), bounds);
        }

        (min_size, max_size)
    })
}

fn replace_if_changed<T: PartialEq>(slot: &mut T, value: T) -> bool {
    if *slot == value {
        return false;
    }
    *slot = value;
    true
}

fn pixel_size(size: Size<i32, Logical>) -> PixelSize {
    PixelSize::new(size.w.max(0) as u32, size.h.max(0) as u32)
}
