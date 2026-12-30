//! Where the host cursor is requested to go, and how far its wheel turns.
//!
//! The coordinate types are the host desktop's own space, logical and
//! spanning every monitor. This is the only space an input provider uses.
//!
//! Nothing here does I/O.

use std::fmt;

/// A position on the host desktop, in the compositor's logical coordinates.
///
/// The coordinate is in logical units, not pixels.
/// [`crate::monitor::LogicalPosition`] states the reason: on a scaled display
/// the two differ by the scale factor, and a pointer mapped through pixels
/// lands wrong by exactly that ratio.
///
/// The coordinate is fractional. A hit on a mirrored panel does not land on a
/// whole logical pixel, and rounding at the point of the hit throws away
/// precision the provider still has a use for.
#[derive(Clone, Copy, Debug, PartialEq, PartialOrd)]
pub struct DesktopPoint {
    pub x: f64,
    pub y: f64,
}

impl DesktopPoint {
    pub const ORIGIN: Self = Self { x: 0.0, y: 0.0 };

    #[must_use]
    pub const fn new(x: f64, y: f64) -> Self {
        Self { x, y }
    }

    /// Keeps the point inside the rectangle `origin` and `extent` describe.
    ///
    /// A non-rectangular arrangement leaves dead zones inside the desktop's
    /// bounding box, so this is not the whole of the clamping a pointer needs;
    /// [`crate::hid::mapping`] clamps to the target monitor first. This is the
    /// last clamp, and it keeps a position from leaving the desktop entirely.
    #[must_use]
    pub fn clamped(self, origin: Self, extent: DesktopExtent) -> Self {
        Self::new(
            self.x.clamp(origin.x, origin.x + extent.width),
            self.y.clamp(origin.y, origin.y + extent.height),
        )
    }
}

impl fmt::Display for DesktopPoint {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:.1},{:.1}", self.x, self.y)
    }
}

/// How large the host desktop's bounding box is.
///
/// Validated positive and finite at construction, because it is a divisor:
/// uinput normalises a position by dividing through it, and
/// `zwlr_virtual_pointer_v1.motion_absolute` takes it as the extent a position
/// is expressed against. A zero extent produces an infinity in the first case
/// and a division by zero in the compositor in the second, and neither reports
/// anything back.
#[derive(Clone, Copy, Debug, PartialEq, PartialOrd)]
pub struct DesktopExtent {
    width: f64,
    height: f64,
}

impl DesktopExtent {
    /// Reads an extent, rejecting one that cannot be divided through.
    #[must_use]
    pub fn new(width: f64, height: f64) -> Option<Self> {
        let usable = |value: f64| value.is_finite() && value > 0.0;
        (usable(width) && usable(height)).then_some(Self { width, height })
    }

    #[must_use]
    pub const fn width(self) -> f64 {
        self.width
    }

    #[must_use]
    pub const fn height(self) -> f64 {
        self.height
    }
}

impl fmt::Display for DesktopExtent {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:.0}x{:.0}", self.width, self.height)
    }
}

/// How far a scroll wheel turned, in detents.
///
/// One unit is one click of a notched wheel, and the value is fractional
/// because a trackpad-style source produces a fraction of one. Both providers
/// convert from here into whatever their transport counts in: uinput's
/// high-resolution axes are 120ths of a detent, and `wl_pointer.axis` is ten
/// surface-local units per detent. The unit has to be stated once, here, and
/// not implied differently at each end.
///
/// So has the direction: `y` grows as the wheel turns up, away from the user,
/// as the kernel's `REL_WHEEL` and Windows's `MOUSEEVENTF_WHEEL` do. A scroll
/// distance, such as `wl_pointer.axis` or Lua's `sink:scroll`, grows downwards.
#[derive(Clone, Copy, Debug, Default, PartialEq, PartialOrd)]
pub struct WheelDelta {
    /// Rightward.
    pub x: f64,
    /// Upward, away from the user.
    pub y: f64,
}

impl WheelDelta {
    #[must_use]
    pub const fn new(x: f64, y: f64) -> Self {
        Self { x, y }
    }

    #[must_use]
    pub fn is_zero(self) -> bool {
        self.x == 0.0 && self.y == 0.0
    }
}

impl fmt::Display for WheelDelta {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:+.2},{:+.2}", self.x, self.y)
    }
}

/// Relative pointer motion in device units, x rightward and y downward, as
/// relative mouse mode sends it to an application that locks the host pointer.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct RelativeMotion {
    pub dx: f64,
    pub dy: f64,
}

impl RelativeMotion {
    pub const ZERO: Self = Self { dx: 0.0, dy: 0.0 };

    /// Motion with finite components, or `None`.
    #[must_use]
    pub fn new(dx: f64, dy: f64) -> Option<Self> {
        (dx.is_finite() && dy.is_finite()).then_some(Self { dx, dy })
    }

    #[must_use]
    pub fn is_zero(self) -> bool {
        self.dx == 0.0 && self.dy == 0.0
    }
}

/// Whether relative motion reaches the host desktop.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RelativeSupport {
    Available,
    /// Neither a relative uinput device nor a Wayland virtual pointer is open,
    /// for the reason given.
    Unavailable(String),
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn non_finite_relative_motion_is_refused() {
        assert_eq!(RelativeMotion::new(f64::NAN, 0.0), None);
        assert_eq!(RelativeMotion::new(0.0, f64::INFINITY), None);
        assert!(RelativeMotion::new(-2.0, 3.0).is_some());
    }

    #[test]
    fn an_extent_that_cannot_be_divided_through_is_rejected() {
        assert_eq!(DesktopExtent::new(0.0, 1080.0), None);
        assert_eq!(DesktopExtent::new(1920.0, -1.0), None);
        assert_eq!(DesktopExtent::new(f64::NAN, 1080.0), None);
        assert_eq!(DesktopExtent::new(f64::INFINITY, 1080.0), None);
        assert!(DesktopExtent::new(1920.0, 1080.0).is_some());
    }
}
