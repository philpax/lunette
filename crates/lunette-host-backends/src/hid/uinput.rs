// SPDX-License-Identifier: GPL-3.0-only

//! Adapted from WayVR's `subsystem/hid/provider/uinput.rs` at commit
//! 98f800c644719d3f23a20e50bd3237c29a8082cb.
//! Copyright (c) the WayVR authors (galister, oo8dev). Licensed GPL-3.0-only.
//!
//! Linux-only: creates virtual devices through `/dev/uinput`.
//!
//! The default provider order tries uinput first because it injects below the
//! display server. It works under any Wayland compositor and under X11 without
//! host compositor support.
//!
//! Opening `/dev/uinput` requires write permission, which most distributions do
//! not grant to ordinary users. [`ACCESS_ADVICE`] describes a udev rule tagged
//! `uaccess` and membership of the `input` group. The `input` group also grants
//! read access to every input device on the machine, which creates a keylogging
//! surface.
//!
//! The provider creates separate keyboard and mouse devices, following WayVR's
//! design. A device declaring both would appear to the host as one peripheral.
//! A compositor that classifies devices by capability could then handle it
//! inconsistently.

use std::{
    ffi::{OsStr, OsString, c_int},
    fs::{self, OpenOptions},
    io::{self, Write},
    mem,
    os::{
        fd::{AsRawFd, RawFd},
        unix::{ffi::OsStrExt, fs::OpenOptionsExt},
    },
    path::{Path, PathBuf},
    slice,
};

use lunette_capture::{
    crash::{CrashClosedFile, Returns},
    hid::{
        DesktopExtent, DesktopPoint, KeyModifiers, PointerButton, ProviderError, ProviderKind,
        RelativeMotion, RelativeSupport, VirtualKey, WheelDelta, XkbKeymap,
        evdev::{
            ABS_X, ABS_Y, EV_ABS, EV_KEY, EV_REL, EV_SYN, EVIOCGRAB, IntRequest, REL_HWHEEL_HI_RES,
            REL_WHEEL_HI_RES, REL_X, REL_Y, SYN_REPORT, StructRequest, UI_ABS_SETUP, UI_DEV_CREATE,
            UI_DEV_DESTROY, UI_DEV_SETUP, UI_SET_ABSBIT, UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_PHYS,
            UI_SET_RELBIT, WHEEL_HI_RES_PER_DETENT, ui_get_sysname,
        },
        identity::{BUS_VIRTUAL, InjectionGrab, Product, VENDOR},
    },
};
use tracing::{debug, warn};

use crate::hid::{HidProvider, pending::PendingPointer};

/// The device node uinput lives at.
const DEVICE: &str = "/dev/uinput";

/// Where the kernel lists each input device, by the name `UI_GET_SYSNAME`
/// reports, with its event node among its entries.
const SYS_INPUT: &str = "/sys/class/input";

/// Where the event nodes live.
const DEV_INPUT: &str = "/dev/input";

/// Room for a device's sysfs name, such as `input123`.
const SYSNAME_BYTES: usize = 64;

/// A keyboard and a mouse, injected below the host's display server.
pub struct UinputProvider {
    keyboard: UinputDevice,
    mouse: UinputDevice,
    /// The relative pointer for relative mouse mode, separate from the absolute
    /// `mouse` because a device reporting absolute axes has its relative
    /// motion ignored by libinput. `Err` names why it could not be created;
    /// the absolute devices work without it.
    relative: Result<UinputDevice, String>,
    /// The fractions of a device unit relative motion has not yet sent.
    relative_residue: RelativeMotion,
    pending: PendingPointer,
    modifiers: KeyModifiers,
    desktop_origin: DesktopPoint,
    /// `None` until the monitor roster is known. Defaulting would be wrong:
    /// the extent is a divisor, and the desktop has no size that can be
    /// assumed.
    desktop_extent: Option<DesktopExtent>,
    /// Whether the "no desktop extent yet" warning has been emitted.
    ///
    /// The warning is emitted once per provider. The condition resolves as
    /// soon as the monitor roster is known. A per-frame warning would fill the
    /// log until then.
    warned_about_desktop: bool,
}

impl UinputProvider {
    /// Creates the two devices, or reports why it could not.
    ///
    /// # Errors
    ///
    /// [`ProviderError::Io`] when the device node cannot be opened, or when the
    /// kernel refuses part of the setup. `ENOENT` means the `uinput` module is
    /// not loaded; `EACCES` means the user lacks write access.
    pub fn open() -> Result<Self, ProviderError> {
        let keyboard = UinputDevice::create(Path::new(DEVICE), Product::Keyboard, |device| {
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_KEY))?;
            for key in VirtualKey::ALL {
                device.set_bit(UI_SET_KEYBIT, "key", c_int::from(key.evdev_code()))?;
            }
            Ok(Vec::new())
        })?;

        let mouse = UinputDevice::create(Path::new(DEVICE), Product::Mouse, |device| {
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_ABS))?;
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_REL))?;
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_KEY))?;
            device.set_bit(UI_SET_ABSBIT, "absolute axis", c_int::from(ABS_X))?;
            device.set_bit(UI_SET_ABSBIT, "absolute axis", c_int::from(ABS_Y))?;
            device.set_bit(
                UI_SET_RELBIT,
                "relative axis",
                c_int::from(REL_WHEEL_HI_RES),
            )?;
            device.set_bit(
                UI_SET_RELBIT,
                "relative axis",
                c_int::from(REL_HWHEEL_HI_RES),
            )?;
            for button in PointerButton::ALL {
                device.set_bit(UI_SET_KEYBIT, "button", c_int::from(button.evdev_code()))?;
            }
            Ok(vec![absolute_axis(ABS_X), absolute_axis(ABS_Y)])
        })?;

        // udev tags a device as a mouse only when it reports buttons beside
        // its relative axes, and libinput ignores an untagged device, so the
        // device declares the buttons it never sends.
        let relative = UinputDevice::create(Path::new(DEVICE), Product::RelativeMouse, |device| {
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_REL))?;
            device.set_bit(UI_SET_EVBIT, "event type", c_int::from(EV_KEY))?;
            device.set_bit(UI_SET_RELBIT, "relative axis", c_int::from(REL_X))?;
            device.set_bit(UI_SET_RELBIT, "relative axis", c_int::from(REL_Y))?;
            for button in PointerButton::ALL {
                device.set_bit(UI_SET_KEYBIT, "button", c_int::from(button.evdev_code()))?;
            }
            Ok(Vec::new())
        })
        .map_err(|error| {
            warn!(%error, "the relative uinput pointer could not be created, so relative mouse mode is unavailable");
            format!("the relative uinput pointer could not be created: {error}")
        });

        debug!(device = DEVICE, "created uinput keyboard and mouse devices",);

        Ok(Self {
            keyboard,
            mouse,
            relative,
            relative_residue: RelativeMotion::ZERO,
            pending: PendingPointer::new(),
            modifiers: KeyModifiers::NONE,
            desktop_origin: DesktopPoint::ORIGIN,
            desktop_extent: None,
            warned_about_desktop: false,
        })
    }

    /// Moves the cursor to `position`, if there is one and the desktop's
    /// extent is known.
    fn place(&mut self, position: Option<DesktopPoint>) -> Result<(), ProviderError> {
        match position.and_then(|position| self.normalise(position)) {
            Some((x, y)) => self.mouse.emit(&[
                event(EV_ABS, ABS_X, x),
                event(EV_ABS, ABS_Y, y),
                event(EV_SYN, SYN_REPORT, 0),
            ]),
            None => Ok(()),
        }
    }

    /// Maps a desktop position into the device's fixed normalised range.
    ///
    /// The range spans the whole desktop bounding box, not one monitor.
    /// Hotplug changes the origin and extent without recreating the device.
    fn normalise(&mut self, position: DesktopPoint) -> Option<(i32, i32)> {
        let Some(extent) = self.desktop_extent else {
            if !self.warned_about_desktop {
                self.warned_about_desktop = true;
                warn!(
                    "a pointer position was sent before the host desktop's extent was known, so it \
                     cannot be placed; the extent arrives with the monitor roster",
                );
            }
            return None;
        };

        let origin = self.desktop_origin;
        let position = position.clamped(origin, extent);
        let scale = |value: f64, origin: f64, span: f64| {
            ((value - origin) * (MOUSE_EXTENT / span)).round() as i32
        };
        Some((
            scale(position.x, origin.x, extent.width()),
            scale(position.y, origin.y, extent.height()),
        ))
    }
}

impl HidProvider for UinputProvider {
    fn kind(&self) -> ProviderKind {
        ProviderKind::Uinput
    }

    fn mouse_move(&mut self, position: DesktopPoint) {
        self.pending.move_to(position);
    }

    fn move_by(&mut self, delta: RelativeMotion) {
        self.pending.move_by(delta);
    }

    fn relative_support(&self) -> RelativeSupport {
        match &self.relative {
            Ok(_) => RelativeSupport::Available,
            Err(reason) => RelativeSupport::Unavailable(reason.clone()),
        }
    }

    fn send_button(&mut self, button: PointerButton, down: bool) {
        self.pending.press(button, down);
    }

    fn release_buttons(&mut self) {
        self.pending.release();
    }

    fn wheel(&mut self, delta: WheelDelta) {
        self.pending.scroll(delta);
    }

    fn set_desktop_extent(&mut self, extent: DesktopExtent) {
        self.desktop_extent = Some(extent);
    }

    fn set_desktop_origin(&mut self, origin: DesktopPoint) {
        self.desktop_origin = origin;
    }

    fn set_modifiers(&mut self, modifiers: KeyModifiers) -> Result<(), ProviderError> {
        for (key, down) in self.modifiers.changes(modifiers) {
            self.send_key(key, down)?;
        }
        self.modifiers = modifiers;
        Ok(())
    }

    fn send_key(&mut self, key: VirtualKey, down: bool) -> Result<(), ProviderError> {
        self.keyboard.emit(&[
            event(EV_KEY, key.evdev_code(), i32::from(down)),
            event(EV_SYN, SYN_REPORT, 0),
        ])
    }

    /// Raw keycodes are interpreted using the host's configured layout. This
    /// provider cannot upload a keymap; only [`crate::hid::wl_virtual`] can.
    fn set_keymap(&mut self, _keymap: &XkbKeymap) -> Result<(), ProviderError> {
        Ok(())
    }

    fn commit(&mut self) -> Result<(), ProviderError> {
        let batch = self.pending.take();

        if let Some(delta) = batch.relative
            && let Ok(device) = &mut self.relative
        {
            let (dx, dy) = whole_units(&mut self.relative_residue, delta);
            if dx != 0 || dy != 0 {
                device.emit(&[
                    event(EV_REL, REL_X, dx),
                    event(EV_REL, REL_Y, dy),
                    event(EV_SYN, SYN_REPORT, 0),
                ])?;
            }
        }

        for change in batch.buttons {
            self.place(change.position)?;
            self.mouse.emit(&[
                event(EV_KEY, change.button.evdev_code(), i32::from(change.down)),
                event(EV_SYN, SYN_REPORT, 0),
            ])?;
        }
        self.place(batch.position)?;

        if let Some(delta) = batch.wheel {
            let steps = |value: f64| (value * WHEEL_HI_RES_PER_DETENT).round() as i32;
            self.mouse.emit(&[
                event(EV_REL, REL_WHEEL_HI_RES, steps(delta.y)),
                event(EV_REL, REL_HWHEEL_HI_RES, steps(delta.x)),
                event(EV_SYN, SYN_REPORT, 0),
            ])?;
        }

        Ok(())
    }

    /// Tries to grab each device's event node. A device that cannot be
    /// probed, such as one whose node lunette may not read, counts as free,
    /// because nothing shows that it loops.
    fn injection_grab(&mut self) -> InjectionGrab {
        let devices = [
            Some(&self.keyboard),
            Some(&self.mouse),
            self.relative.as_ref().ok(),
        ];
        let mut grabbed = Vec::new();
        for device in devices.into_iter().flatten() {
            match device.grabbed_elsewhere() {
                Ok(true) => grabbed.push(device.product),
                Ok(false) => {}
                Err(error) => debug!(
                    device = device.product.name(),
                    %error,
                    "could not check whether another process grabs a uinput device"
                ),
            }
        }
        if grabbed.is_empty() {
            InjectionGrab::Free
        } else {
            InjectionGrab::Grabbed(grabbed)
        }
    }
}

/// Splits motion plus the residue left by earlier frames into whole device
/// units, keeping the fraction for the next frame so slow motion still moves.
fn whole_units(residue: &mut RelativeMotion, delta: RelativeMotion) -> (i32, i32) {
    let dx = residue.dx + delta.dx;
    let dy = residue.dy + delta.dy;
    let whole = |value: f64| {
        value
            .trunc()
            .clamp(f64::from(i32::MIN), f64::from(i32::MAX))
    };
    let (whole_x, whole_y) = (whole(dx), whole(dy));
    *residue = RelativeMotion {
        dx: dx - whole_x,
        dy: dy - whole_y,
    };
    // The clamp above keeps both in range.
    (whole_x as i32, whole_y as i32)
}

/// Checks and access guidance for when the uinput provider cannot be created.
///
/// The guidance includes the security risk of membership in the `input` group.
pub const ACCESS_ADVICE: &str = "check that the uinput module is loaded: lsmod | grep uinput. \
     check that the device is writable: ls -l /dev/uinput. \
     to grant access, either add a udev rule tagging the device uaccess, or add the \
     account to the input group and log out and back in. \
     note that the input group grants read access to every input device on the machine, \
     which is a keylogging surface; the udev rule does not";

/// The kernel's fixed normalised range for the absolute axes.
///
/// The value is arbitrary; it must never change. A device using the desktop's
/// logical extent as its range would have to be destroyed and recreated on
/// every hotplug, which would replace the host input device.
const MOUSE_EXTENT: f64 = 32768.0;

/// The `resolution` reported for the absolute axes, in units per millimetre.
///
/// Nonzero. A host that reads zero may classify the device as a touchpad
/// instead of a pointer.
const ABS_RESOLUTION: i32 = 10;

/// A uinput device the kernel has created, destroyed when it is dropped.
///
/// Distinct from [`OpenNode`], which is the descriptor before `UI_DEV_CREATE`
/// has been issued. Only this type has a `Drop`. A setup that fails partway
/// destroys nothing and returns the real error. `UI_DEV_DESTROY` against a node
/// with no device behind it fails; a warning about that failure would add a
/// misleading second line to the log.
struct UinputDevice {
    node: OpenNode,
    product: Product,
}

impl UinputDevice {
    /// Opens the device node, applies `declare`, and brings the device up.
    ///
    /// `declare` returns the absolute axes to configure, which have to be set
    /// after their `ABSBIT`s and before `UI_DEV_CREATE`.
    fn create(
        path: &Path,
        product: Product,
        declare: impl FnOnce(&OpenNode) -> Result<Vec<libc::uinput_abs_setup>, ProviderError>,
    ) -> Result<Self, ProviderError> {
        let name = product.name();
        let node = OpenNode::open(path, name)?;

        for axis in declare(&node)? {
            node.ioctl(UI_ABS_SETUP, "configure an absolute axis", &raw const axis)?;
        }

        let setup = libc::uinput_setup {
            id: libc::input_id {
                bustype: BUS_VIRTUAL,
                vendor: VENDOR,
                product: product.id(),
                version: 1,
            },
            name: device_name(name),
            ff_effects_max: 0,
        };
        node.ioctl(UI_DEV_SETUP, "name the device", &raw const setup)?;
        node.set_phys(product.phys())?;

        // SAFETY: `UI_DEV_CREATE` takes no argument, and the descriptor is
        // owned by `node` and open for the duration of the call.
        let created = unsafe { libc::ioctl(node.raw_fd(), UI_DEV_CREATE) };
        if created < 0 {
            return Err(node.last_error("create the device"));
        }

        Ok(Self { node, product })
    }

    /// Whether another process holds the grab of the device's event node.
    ///
    /// Tries the grab itself and lets go at once. Probing and injecting take
    /// the same lock, so no injected event arrives while the probe holds it.
    fn grabbed_elsewhere(&self) -> io::Result<bool> {
        let mut sysname = [0_u8; SYSNAME_BYTES];
        // SAFETY: `UI_GET_SYSNAME(len)` writes at most `len` bytes, the size
        // of `sysname`, which the request number encodes, and the descriptor
        // is open for the call.
        let answer = unsafe {
            libc::ioctl(
                self.node.raw_fd(),
                ui_get_sysname::<[u8; SYSNAME_BYTES]>().code(),
                sysname.as_mut_ptr(),
            )
        };
        if answer < 0 {
            return Err(io::Error::last_os_error());
        }
        let sysname = sysname.split(|byte| *byte == 0).next().unwrap_or_default();
        let directory = Path::new(SYS_INPUT).join(OsStr::from_bytes(sysname));
        let entries = fs::read_dir(&directory)?
            .filter_map(Result::ok)
            .map(|entry| entry.file_name());
        let Some(event) = event_node(entries) else {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("{} has no event node", directory.display()),
            ));
        };
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK)
            .open(Path::new(DEV_INPUT).join(event))?;
        let grab = |value: c_int| {
            // SAFETY: `EVIOCGRAB` takes its argument by value, and the
            // descriptor is open for the call.
            let answer = unsafe { libc::ioctl(file.as_raw_fd(), EVIOCGRAB.code(), value) };
            if answer < 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        };
        match grab(1) {
            // Closing the descriptor would drop the grab too.
            Ok(()) => grab(0).map(|()| false),
            Err(error) if error.raw_os_error() == Some(libc::EBUSY) => Ok(true),
            Err(error) => Err(error),
        }
    }

    /// Writes a complete event group ending with `EV_SYN`.
    ///
    /// `write_all` retries short writes. If an I/O error occurs after a partial
    /// write, the kernel may receive an incomplete group without its final
    /// `EV_SYN`; the error is returned to the provider.
    fn emit(&mut self, events: &[libc::input_event]) -> Result<(), ProviderError> {
        // SAFETY: `input_event` is a `repr(C)` plain-data structure with no
        // padding invariants and no pointers, so its bytes are a valid slice for
        // the lifetime of the borrow.
        let bytes = unsafe {
            slice::from_raw_parts(events.as_ptr().cast::<u8>(), mem::size_of_val(events))
        };
        self.node
            .file
            .file()
            .write_all(bytes)
            .map_err(|source| ProviderError::Io {
                operation: "write an event to",
                path: Some(self.node.path.clone()),
                source,
            })
    }
}

impl Drop for UinputDevice {
    fn drop(&mut self) {
        // SAFETY: `UI_DEV_DESTROY` takes no argument, and the descriptor is
        // still open; the `File` is dropped after this.
        let destroyed = unsafe { libc::ioctl(self.node.raw_fd(), UI_DEV_DESTROY) };
        if destroyed < 0 {
            // `Drop` cannot propagate a failed destroy ioctl, so report it before
            // the descriptor closes.
            warn!(
                device = %self.node.name,
                error = %io::Error::last_os_error(),
                "could not destroy the uinput device",
            );
        }
    }
}

/// An open `/dev/uinput` descriptor, before any device exists behind it.
///
/// Deliberately without a `Drop`. Closing the descriptor is all that is
/// needed; the file does it when the field is dropped. A crash closes it too,
/// which removes the device and so releases what it holds.
struct OpenNode {
    file: CrashClosedFile,
    path: PathBuf,
    name: String,
}

impl OpenNode {
    fn open(path: &Path, name: &str) -> Result<Self, ProviderError> {
        let file = OpenOptions::new()
            .write(true)
            .open(path)
            .map_err(|source| ProviderError::Io {
                operation: "open",
                path: Some(path.to_owned()),
                source,
            })?;

        Ok(Self {
            file: CrashClosedFile::new(file, Returns::Injection),
            path: path.to_owned(),
            name: name.to_owned(),
        })
    }

    /// Sets the physical path the device reports, which tells lunette's
    /// devices apart from every other program's.
    fn set_phys(&self, phys: &str) -> Result<(), ProviderError> {
        let mut text = phys.as_bytes().to_vec();
        text.push(0);
        // SAFETY: `UI_SET_PHYS` reads a NUL-terminated string through the
        // pointer, which `text` ends with, and the kernel copies it before the
        // call returns. The descriptor is open for the call.
        let result = unsafe { libc::ioctl(self.raw_fd(), UI_SET_PHYS.code(), text.as_ptr()) };
        if result < 0 {
            return Err(self.last_error("set the physical path"));
        }
        Ok(())
    }

    fn set_bit(
        &self,
        request: IntRequest,
        what: &'static str,
        bit: c_int,
    ) -> Result<(), ProviderError> {
        // SAFETY: `IntRequest` is constructed only for requests that take
        // their argument by value as an `int`, as every `UI_SET_*BIT` does, and
        // the descriptor is open for the duration of the call.
        let result = unsafe { libc::ioctl(self.raw_fd(), request.code(), bit) };
        if result < 0 {
            return Err(self.last_error(what));
        }
        Ok(())
    }

    fn ioctl<T>(
        &self,
        request: StructRequest<T>,
        what: &'static str,
        argument: *const T,
    ) -> Result<(), ProviderError> {
        // SAFETY: `StructRequest<T>` encodes `size_of::<T>()` in the request
        // number and is the only way to name one of these requests, so the
        // kernel reads exactly the bytes `argument` points at. The pointer is to
        // a live local of the caller's, and the descriptor is open for the
        // duration of the call.
        let result = unsafe { libc::ioctl(self.raw_fd(), request.code(), argument) };
        if result < 0 {
            return Err(self.last_error(what));
        }
        Ok(())
    }

    fn raw_fd(&self) -> RawFd {
        self.file.file().as_raw_fd()
    }

    fn last_error(&self, what: &'static str) -> ProviderError {
        ProviderError::Io {
            operation: what,
            path: Some(self.path.clone()),
            source: io::Error::last_os_error(),
        }
    }
}

/// The first `event` node among a device's sysfs entries.
fn event_node(entries: impl Iterator<Item = OsString>) -> Option<OsString> {
    entries
        .filter(|name| {
            name.as_bytes()
                .strip_prefix(b"event")
                .is_some_and(|number| !number.is_empty() && number.iter().all(u8::is_ascii_digit))
        })
        .min()
}

/// Builds an event with a zeroed timestamp.
///
/// The kernel discards the timestamp supplied with a uinput write and stamps
/// the event itself, so filling it in has no observable effect.
const fn event(kind: u16, code: u16, value: i32) -> libc::input_event {
    libc::input_event {
        time: libc::timeval {
            tv_sec: 0,
            tv_usec: 0,
        },
        type_: kind,
        code,
        value,
    }
}

/// One absolute axis over the fixed normalised range.
const fn absolute_axis(code: u16) -> libc::uinput_abs_setup {
    libc::uinput_abs_setup {
        code,
        absinfo: libc::input_absinfo {
            value: 0,
            minimum: 0,
            maximum: MOUSE_EXTENT as i32,
            fuzz: 0,
            flat: 0,
            resolution: ABS_RESOLUTION,
        },
    }
}

/// The device name as the fixed-size NUL-padded field the kernel requires.
///
/// The name is truncated when it does not fit; it is not rejected. The name is
/// a label in `libinput list-devices`, and nothing depends on its exact text,
/// so a long prefix is a cosmetic problem. The truncation stops one byte short
/// of the field so the NUL survives.
fn device_name(name: &str) -> [libc::c_char; libc::UINPUT_MAX_NAME_SIZE] {
    let mut field = [0; libc::UINPUT_MAX_NAME_SIZE];
    for (slot, byte) in field
        .iter_mut()
        .zip(name.bytes().take(libc::UINPUT_MAX_NAME_SIZE - 1))
    {
        *slot = byte as libc::c_char;
    }
    field
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    // The cast is needed when `c_char` is signed.
    #[allow(clippy::unnecessary_cast)]
    fn rendered(field: &[libc::c_char]) -> String {
        field
            .iter()
            .take_while(|byte| **byte != 0)
            .map(|byte| *byte as u8 as char)
            .collect()
    }

    #[test]
    fn a_device_name_is_nul_terminated() {
        let field = device_name("lunette Mouse");

        assert_eq!(rendered(&field), "lunette Mouse");
        assert_eq!(field[13], 0);
    }

    #[test]
    fn a_name_too_long_for_the_field_is_truncated_with_its_terminator_intact() {
        let field = device_name(&"x".repeat(200));

        assert_eq!(rendered(&field).len(), libc::UINPUT_MAX_NAME_SIZE - 1);
        assert_eq!(field[libc::UINPUT_MAX_NAME_SIZE - 1], 0);
    }

    #[test]
    fn a_devices_event_node_is_found_among_its_sysfs_entries() {
        let entries = |names: &[&str]| {
            names
                .iter()
                .map(OsString::from)
                .collect::<Vec<_>>()
                .into_iter()
        };
        assert_eq!(
            event_node(entries(&[
                "capabilities",
                "event12",
                "mouse3",
                "name",
                "power"
            ])),
            Some(OsString::from("event12"))
        );
        assert_eq!(event_node(entries(&["events", "event", "name"])), None);
    }

    #[test]
    fn fractions_of_relative_motion_carry_into_later_frames() {
        let mut residue = RelativeMotion::ZERO;
        let quarter = RelativeMotion {
            dx: 0.25,
            dy: -0.75,
        };

        assert_eq!(whole_units(&mut residue, quarter), (0, 0));
        assert_eq!(whole_units(&mut residue, quarter), (0, -1));
        assert_eq!(whole_units(&mut residue, quarter), (0, -1));
        assert_eq!(whole_units(&mut residue, quarter), (1, -1));
        assert_eq!(residue, RelativeMotion::ZERO);
    }

    #[test]
    fn whole_relative_motion_passes_through_and_keeps_its_sign() {
        let mut residue = RelativeMotion::ZERO;

        assert_eq!(
            whole_units(&mut residue, RelativeMotion { dx: -7.0, dy: 12.0 }),
            (-7, 12)
        );
    }
}
