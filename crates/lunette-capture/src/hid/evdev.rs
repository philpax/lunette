//! Linux-only: the parts of `linux/input.h` and `linux/uinput.h` lunette uses.
//!
//! `libc` carries the structures `input_event`, `input_id`, `input_absinfo`,
//! `uinput_setup`, and `uinput_abs_setup`. It does not carry the event-type
//! constants or the ioctl request numbers. Those are written out here against
//! the kernel headers, for the uinput devices that inject host input and for
//! the event devices that host input capture reads and grabs.
//!
//! The deliberate choice is to handroll this, not to take `input-linux`.
//! `input-linux` 0.6.0 pulls `nix` 0.26, and its `input-linux-sys` 0.8 pulls
//! `nix` 0.26 as well, so the pair puts two copies of `nix` in the tree. The
//! part of it lunette would use is this file's worth of constants plus a
//! wrapper over `ioctl`. The rest of its surface is not wanted: its device
//! reading and event decoding would replace capture's own, which has to tag
//! each event with the device's grab and resynchronise key state after a
//! dropped buffer. The whole problem is visible here, which is the condition
//! the house rules put on handrolling something. The `evdev` crate 0.13 is not
//! taken for capture for the same reasons: it pulls `nix` 0.29 and `bitvec`,
//! neither otherwise in the tree, its device type owns reading and decoding,
//! and capture needs only the requests below.
//!
//! Nothing in this file is `unsafe`; it is constants and one arithmetic helper.
//! The calls that use them are in the uinput provider of `lunette-host-backends`
//! and in host input capture's evdev source.

use std::{ffi::c_ulong, marker::PhantomData};

// The ioctl request encoding below is Linux's asm-generic one, which covers
// x86, arm, arm64, riscv, and loongarch. Alpha, MIPS, PowerPC, and SPARC use a
// different bit layout for the direction field, so the numbers this produces
// would be wrong there, not merely unsupported.
#[cfg(any(
    target_arch = "mips",
    target_arch = "mips32r6",
    target_arch = "mips64",
    target_arch = "mips64r6",
    target_arch = "powerpc",
    target_arch = "powerpc64",
    target_arch = "sparc",
    target_arch = "sparc64"
))]
compile_error!(
    "the uinput and evdev ioctl requests here use Linux's asm-generic encoding, which this architecture does not use"
);

/// Synchronisation events. A zero-code `EV_SYN` ends an event group.
pub const EV_SYN: u16 = 0x00;
/// Key and button events.
pub const EV_KEY: u16 = 0x01;
/// Relative axis events, which is how a wheel reports.
pub const EV_REL: u16 = 0x02;
/// Absolute axis events, which is how the device reports the pointer position.
pub const EV_ABS: u16 = 0x03;
/// Switch events, such as a laptop lid.
pub const EV_SW: u16 = 0x05;
/// `EV_CNT`, the number of event types a device's type bitmap holds.
pub const EV_CNT: u16 = 0x20;

/// `SYN_REPORT`, the code that ends an event group.
pub const SYN_REPORT: u16 = 0x00;
/// `SYN_DROPPED`: the client's buffer overflowed, so events were lost.
pub const SYN_DROPPED: u16 = 0x03;

/// `KEY_CNT`, the number of key and button codes a key bitmap holds.
pub const KEY_CNT: u16 = 0x300;

pub const ABS_X: u16 = 0x00;
pub const ABS_Y: u16 = 0x01;
/// `ABS_CNT`, the number of absolute axes an axis bitmap holds.
pub const ABS_CNT: u16 = 0x40;

/// `REL_X`, relative motion rightward.
pub const REL_X: u16 = 0x00;
/// `REL_Y`, relative motion downward.
pub const REL_Y: u16 = 0x01;
/// `REL_HWHEEL`, in detents.
pub const REL_HWHEEL: u16 = 0x06;
/// `REL_WHEEL`, in detents.
pub const REL_WHEEL: u16 = 0x08;

/// `REL_WHEEL_HI_RES`, in 120ths of a detent.
///
/// The device declares the high-resolution axes, not `REL_WHEEL`. A host
/// that understands them scrolls smoothly, and one that does not still
/// receives the low-resolution events the kernel synthesises from them.
pub const REL_WHEEL_HI_RES: u16 = 0x0b;
/// `REL_HWHEEL_HI_RES`, in 120ths of a detent.
pub const REL_HWHEEL_HI_RES: u16 = 0x0c;

/// `REL_CNT`, the number of relative axes an axis bitmap holds.
pub const REL_CNT: u16 = 0x10;

/// `LED_NUML`, the Num Lock LED.
pub const LED_NUML: u16 = 0x00;
/// `LED_CAPSL`, the Caps Lock LED.
pub const LED_CAPSL: u16 = 0x01;
/// `LED_CNT`, the number of LEDs an LED bitmap holds.
pub const LED_CNT: u16 = 0x10;

/// How many units one wheel detent is, on the high-resolution axes.
pub const WHEEL_HI_RES_PER_DETENT: f64 = 120.0;

/// A request whose argument the kernel reads from a pointer to `T`.
///
/// The request number encodes `size_of::<T>()`, so the request and the type of
/// its argument are one fact, not two that have to be kept agreeing.
/// Carrying the type in the request is what lets the uinput provider's
/// generic `ioctl` say something true about the bytes the kernel reads: a call
/// site cannot pair `UI_DEV_SETUP` with a `uinput_abs_setup`, because the types
/// do not match.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StructRequest<T> {
    code: c_ulong,
    /// The argument type, in a form that neither owns a `T` nor constrains
    /// variance in a way a plain `PhantomData<T>` would.
    argument: PhantomData<fn(&T)>,
}

impl<T> StructRequest<T> {
    #[must_use]
    pub const fn code(self) -> c_ulong {
        self.code
    }
}

/// A request whose result the kernel writes through a pointer to `T`.
///
/// As with [`StructRequest`], the request number encodes `size_of::<T>()`, so
/// the kernel writes at most the bytes a `T` holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReadRequest<T> {
    code: c_ulong,
    /// The result type, written through a `&mut T`.
    result: PhantomData<fn(&mut T)>,
}

impl<T> ReadRequest<T> {
    #[must_use]
    pub const fn code(self) -> c_ulong {
        self.code
    }
}

/// A request whose argument is one `int` passed by value: a `UI_SET_*BIT`
/// request, or `EVIOCGRAB`.
///
/// A separate type from [`StructRequest`] because the calling convention
/// differs: the kernel reads the value out of the argument register, not
/// through a pointer, so the two must not be interchangeable at a call site.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct IntRequest(c_ulong);

impl IntRequest {
    #[must_use]
    pub const fn code(self) -> c_ulong {
        self.0
    }
}

/// A request whose argument is a pointer to a NUL-terminated string, which
/// the kernel copies: `UI_SET_PHYS`.
///
/// A type of its own, because the kernel reads the string the pointer names,
/// not a structure of the size the request encodes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StringRequest(c_ulong);

impl StringRequest {
    #[must_use]
    pub const fn code(self) -> c_ulong {
        self.0
    }
}

/// `UI_DEV_CREATE`: creates the configured device.
pub const UI_DEV_CREATE: c_ulong = io(UINPUT_IOCTL_TYPE, 1);
/// `UI_DEV_DESTROY`: removes it again.
pub const UI_DEV_DESTROY: c_ulong = io(UINPUT_IOCTL_TYPE, 2);
/// `UI_DEV_SETUP`: names the device and gives it a bus identity.
pub const UI_DEV_SETUP: StructRequest<libc::uinput_setup> = iow(UINPUT_IOCTL_TYPE, 3);
/// `UI_ABS_SETUP`: declares one absolute axis's range.
pub const UI_ABS_SETUP: StructRequest<libc::uinput_abs_setup> = iow(UINPUT_IOCTL_TYPE, 4);
/// `UI_SET_EVBIT`: declares that the device emits an event type at all.
pub const UI_SET_EVBIT: IntRequest = iow_int(UINPUT_IOCTL_TYPE, 100);
/// `UI_SET_KEYBIT`: declares one key or button the device can emit.
pub const UI_SET_KEYBIT: IntRequest = iow_int(UINPUT_IOCTL_TYPE, 101);
/// `UI_SET_RELBIT`: declares one relative axis.
pub const UI_SET_RELBIT: IntRequest = iow_int(UINPUT_IOCTL_TYPE, 102);
/// `UI_SET_ABSBIT`: declares one absolute axis.
pub const UI_SET_ABSBIT: IntRequest = iow_int(UINPUT_IOCTL_TYPE, 103);
/// `UI_SET_PHYS`: the device's physical path, which `EVIOCGPHYS` reports.
pub const UI_SET_PHYS: StringRequest = StringRequest(ioc(
    IOC_DIR_WRITE,
    UINPUT_IOCTL_TYPE,
    108,
    size_of::<*const libc::c_char>(),
));

/// `UI_GET_SYSNAME(sizeof(T))`: the created device's name under
/// `/sys/class/input`, such as `input42`.
#[must_use]
pub const fn ui_get_sysname<T>() -> ReadRequest<T> {
    ior(UINPUT_IOCTL_TYPE, 44)
}

/// `EVIOCGID`: the device's bus, vendor, product, and version.
pub const EVIOCGID: ReadRequest<libc::input_id> = ior(EVDEV_IOCTL_TYPE, 0x02);
/// `EVIOCGRAB`: a nonzero argument withholds the device's events from every
/// other reader, and zero returns them.
pub const EVIOCGRAB: IntRequest = iow_int(EVDEV_IOCTL_TYPE, 0x90);

/// `EVIOCGNAME(sizeof(T))`: the device's name, written into a byte buffer.
#[must_use]
pub const fn eviocgname<T>() -> ReadRequest<T> {
    ior(EVDEV_IOCTL_TYPE, 0x06)
}

/// `EVIOCGPHYS(sizeof(T))`: the device's physical path, written into a byte
/// buffer.
#[must_use]
pub const fn eviocgphys<T>() -> ReadRequest<T> {
    ior(EVDEV_IOCTL_TYPE, 0x07)
}

/// `EVIOCGKEY(sizeof(T))`: the bitmap of the keys and buttons held now.
#[must_use]
pub const fn eviocgkey<T>() -> ReadRequest<T> {
    ior(EVDEV_IOCTL_TYPE, 0x18)
}

/// `EVIOCGLED(sizeof(T))`: the bitmap of the LEDs lit now.
#[must_use]
pub const fn eviocgled<T>() -> ReadRequest<T> {
    ior(EVDEV_IOCTL_TYPE, 0x19)
}

/// `EVIOCGBIT(event_type, sizeof(T))`: the bitmap of the codes a device
/// reports for one event type, or of the event types themselves for zero.
#[must_use]
pub const fn eviocgbit<T>(event_type: u16) -> ReadRequest<T> {
    ior(EVDEV_IOCTL_TYPE, 0x20 + event_type as u32)
}

/// The `'U'` in `_IOW('U', ...)`, which is what makes these requests uinput's.
const UINPUT_IOCTL_TYPE: u32 = b'U' as u32;
/// The `'E'` in `_IOR('E', ...)`, which is what makes these requests evdev's.
const EVDEV_IOCTL_TYPE: u32 = b'E' as u32;

const IOC_NR_SHIFT: u32 = 0;
const IOC_TYPE_SHIFT: u32 = 8;
const IOC_SIZE_SHIFT: u32 = 16;
const IOC_DIR_SHIFT: u32 = 30;
/// `_IOC_WRITE`: the kernel reads the argument from userspace.
const IOC_DIR_WRITE: u32 = 1;
/// `_IOC_READ`: the kernel writes the result to userspace.
const IOC_DIR_READ: u32 = 2;

/// `_IO(kind, nr)`: a request that carries no argument.
const fn io(kind: u32, nr: u32) -> c_ulong {
    ioc(0, kind, nr, 0)
}

/// `_IOW(kind, nr, T)`: a request whose argument the kernel reads through a
/// pointer.
const fn iow<T>(kind: u32, nr: u32) -> StructRequest<T> {
    StructRequest {
        code: ioc(IOC_DIR_WRITE, kind, nr, size_of::<T>()),
        argument: PhantomData,
    }
}

/// `_IOW(kind, nr, int)`: a request whose argument is one `int` by value.
const fn iow_int(kind: u32, nr: u32) -> IntRequest {
    IntRequest(ioc(IOC_DIR_WRITE, kind, nr, size_of::<libc::c_int>()))
}

/// `_IOR(kind, nr, T)`: a request whose result the kernel writes through a
/// pointer.
const fn ior<T>(kind: u32, nr: u32) -> ReadRequest<T> {
    ReadRequest {
        code: ioc(IOC_DIR_READ, kind, nr, size_of::<T>()),
        result: PhantomData,
    }
}

const fn ioc(dir: u32, kind: u32, nr: u32, size: usize) -> c_ulong {
    ((dir << IOC_DIR_SHIFT)
        | (kind << IOC_TYPE_SHIFT)
        | (nr << IOC_NR_SHIFT)
        | ((size as u32) << IOC_SIZE_SHIFT)) as c_ulong
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn the_argumentless_requests_match_the_kernel_headers() {
        // `_IO('U', 1)` and `_IO('U', 2)`. Every uinput example in the kernel
        // documentation shows these requests as these literals.
        assert_eq!(UI_DEV_CREATE, 0x5501);
        assert_eq!(UI_DEV_DESTROY, 0x5502);
    }

    #[test]
    fn the_integer_requests_match_the_kernel_headers() {
        // `_IOW('U', 100, int)`: direction 1 at bit 30, size 4 at bit 16,
        // 'U' at bit 8, and the number in the low byte.
        assert_eq!(UI_SET_EVBIT.code(), 0x4004_5564);
        assert_eq!(UI_SET_KEYBIT.code(), 0x4004_5565);
        assert_eq!(UI_SET_RELBIT.code(), 0x4004_5566);
        assert_eq!(UI_SET_ABSBIT.code(), 0x4004_5567);
    }

    #[test]
    fn the_uinput_name_requests_match_the_kernel_headers() {
        // `UI_GET_SYSNAME(64)` is `_IOC(_IOC_READ, 'U', 44, 64)`.
        assert_eq!(ui_get_sysname::<[u8; 64]>().code(), 0x8040_552c);
        // `UI_SET_PHYS` is `_IOW('U', 108, char *)`, whose size is a pointer's.
        #[cfg(target_pointer_width = "64")]
        assert_eq!(UI_SET_PHYS.code(), 0x4008_556c);
        #[cfg(target_pointer_width = "32")]
        assert_eq!(UI_SET_PHYS.code(), 0x4004_556c);
    }

    #[test]
    fn the_structure_requests_match_the_kernel_headers() {
        // `_IOW('U', 3, struct uinput_setup)` and
        // `_IOW('U', 4, struct uinput_abs_setup)`, whose structures are 92
        // and 28 bytes.
        assert_eq!(UI_DEV_SETUP.code(), 0x405c_5503);
        assert_eq!(UI_ABS_SETUP.code(), 0x401c_5504);
    }

    #[test]
    fn the_evdev_requests_match_the_kernel_headers() {
        // `_IOW('E', 0x90, int)` and `_IOR('E', 0x02, struct input_id)`, whose
        // structure is 8 bytes: direction 2 is the read direction.
        assert_eq!(EVIOCGRAB.code(), 0x4004_4590);
        assert_eq!(EVIOCGID.code(), 0x8008_4502);
        // `_IOW('E', 0xa0, int)`.
        // `EVIOCGNAME(256)`, the buffer size every evdev client uses, and
        // `EVIOCGPHYS(256)`.
        assert_eq!(eviocgname::<[u8; 256]>().code(), 0x8100_4506);
        assert_eq!(eviocgphys::<[u8; 256]>().code(), 0x8100_4507);
        // `EVIOCGKEY(96)` and `EVIOCGBIT(EV_KEY, 96)`: `KEY_CNT` bits are 96 bytes.
        assert_eq!(eviocgkey::<[u8; 96]>().code(), 0x8060_4518);
        assert_eq!(eviocgled::<[u8; 8]>().code(), 0x8008_4519);
        assert_eq!(eviocgbit::<[u8; 96]>(EV_KEY).code(), 0x8060_4521);
        assert_eq!(eviocgbit::<[u8; 4]>(0).code(), 0x8004_4520);
    }
}
