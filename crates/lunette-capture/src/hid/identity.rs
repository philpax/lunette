//! The identity of the uinput devices lunette creates for host injection.
//!
//! Host input capture excludes every device with this identity, including the
//! devices of another running lunette instance: captured input that reaches a
//! host sink is injected again through these devices, and capturing them would
//! feed it back into capture. The creator and the exclusion read the same
//! constants, so they cannot drift apart.

/// `BUS_USB`, the bus type a virtual device conventionally reports.
pub const BUS_USB: u16 = 0x03;

/// The vendor identifier the created devices report.
///
/// Arbitrary, and shared by every device so that a host rule matching lunette's
/// input matches all of it.
pub const VENDOR: u16 = 0x1d6b;

/// The product identifier of each device lunette creates.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u16)]
pub enum Product {
    Keyboard = 0x0001,
    /// The absolute pointer that pointer mapping drives.
    Mouse = 0x0002,
    /// The relative pointer that mirror passthrough drives.
    RelativeMouse = 0x0003,
}

impl Product {
    pub const ALL: [Self; 3] = [Self::Keyboard, Self::Mouse, Self::RelativeMouse];

    #[must_use]
    pub const fn id(self) -> u16 {
        self as u16
    }

    /// The name the host reports in `libinput list-devices`.
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::Keyboard => "lunette Keyboard",
            Self::Mouse => "lunette Mouse",
            Self::RelativeMouse => "lunette Relative Mouse",
        }
    }
}

/// What an event device reports about itself.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeviceIdentity {
    pub name: String,
    pub bustype: u16,
    pub vendor: u16,
    pub product: u16,
}

/// Whether a device is one that a lunette instance created for injection.
///
/// The name, vendor, and product must all match, so a physical device that
/// happens to share the vendor identifier is still captured.
#[must_use]
pub fn is_lunette_device(identity: &DeviceIdentity) -> bool {
    identity.vendor == VENDOR
        && Product::ALL
            .iter()
            .any(|product| product.id() == identity.product && product.name() == identity.name)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn identity(name: &str, vendor: u16, product: u16) -> DeviceIdentity {
        DeviceIdentity {
            name: name.to_owned(),
            bustype: BUS_USB,
            vendor,
            product,
        }
    }

    #[test]
    fn every_device_lunette_creates_is_recognised() {
        for product in Product::ALL {
            assert!(
                is_lunette_device(&identity(product.name(), VENDOR, product.id())),
                "{product:?}"
            );
        }
    }

    #[test]
    fn a_device_sharing_only_the_vendor_is_not_recognised() {
        assert!(!is_lunette_device(&identity(
            "Linux Foundation 2.0 root hub",
            VENDOR,
            0x0002
        )));
        assert!(!is_lunette_device(&identity(
            "lunette Keyboard",
            VENDOR,
            0x0042
        )));
        assert!(!is_lunette_device(&identity(
            "lunette Keyboard",
            0x046d,
            Product::Keyboard.id()
        )));
    }
}
