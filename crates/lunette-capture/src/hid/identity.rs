//! The identity of the uinput devices lunette creates for host injection.
//!
//! Host input capture excludes every device with this identity, including the
//! devices of another running lunette instance: captured input that reaches a
//! host sink is injected again through these devices, and capturing them would
//! feed it back into capture. The creator and the exclusion read the same
//! constants, so they cannot drift apart.
//!
//! The devices report the virtual bus and vendor zero, which no physical
//! device reports, so they never borrow an identifier assigned to someone
//! else's hardware. A device is lunette's only when its name and its physical
//! path both match, which no other program sets by accident.

/// `BUS_USB`, the bus type a USB device reports.
pub const BUS_USB: u16 = 0x03;

/// `BUS_VIRTUAL`, the bus type the created devices report.
pub const BUS_VIRTUAL: u16 = 0x06;

/// The vendor identifier the created devices report. Zero is assigned to no
/// vendor.
pub const VENDOR: u16 = 0x0000;

/// The product identifier of each device lunette creates.
///
/// Shared by every instance, and arbitrary under the virtual bus and vendor
/// zero, so a host rule that names them matches all of lunette's injection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u16)]
pub enum Product {
    Keyboard = 0x6c01,
    /// The absolute pointer that pointer mapping drives.
    Mouse = 0x6c02,
    /// The relative pointer that relative mouse mode drives.
    RelativeMouse = 0x6c03,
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

    /// The physical path the device reports, which `EVIOCGPHYS` reads.
    #[must_use]
    pub const fn phys(self) -> &'static str {
        match self {
            Self::Keyboard => "lunette/injection/keyboard",
            Self::Mouse => "lunette/injection/mouse",
            Self::RelativeMouse => "lunette/injection/relative-mouse",
        }
    }
}

/// What an event device reports about itself.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeviceIdentity {
    pub name: String,
    /// The physical path, empty for a device that reports none.
    pub phys: String,
    pub bustype: u16,
    pub vendor: u16,
    pub product: u16,
}

/// Whether a device is one that a lunette instance created for injection.
///
/// The bus, the vendor, the product, the name, and the physical path must all
/// match, so a device that shares only some of them is still captured.
#[must_use]
pub fn is_lunette_device(identity: &DeviceIdentity) -> bool {
    identity.bustype == BUS_VIRTUAL
        && identity.vendor == VENDOR
        && Product::ALL.iter().any(|product| {
            product.id() == identity.product
                && product.name() == identity.name
                && product.phys() == identity.phys
        })
}

/// Whether another process holds the grab of a device lunette injects
/// through.
///
/// A key remapper that grabs every keyboard takes lunette's own devices and
/// types their input again on a device of its own, which capture takes, so
/// injected input would return to capture rather than reach the host desktop.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum InjectionGrab {
    /// Nothing else grabs the devices, or the provider creates none.
    #[default]
    Free,
    /// These devices are grabbed by another process.
    Grabbed(Vec<Product>),
}

#[cfg(test)]
mod tests {
    use super::*;

    fn identity(product: Product) -> DeviceIdentity {
        DeviceIdentity {
            name: product.name().to_owned(),
            phys: product.phys().to_owned(),
            bustype: BUS_VIRTUAL,
            vendor: VENDOR,
            product: product.id(),
        }
    }

    #[test]
    fn every_device_lunette_creates_is_recognised() {
        for product in Product::ALL {
            assert!(is_lunette_device(&identity(product)), "{product:?}");
        }
    }

    #[test]
    fn a_device_sharing_only_part_of_the_identity_is_not_recognised() {
        let keyboard = identity(Product::Keyboard);
        let variants = [
            DeviceIdentity {
                bustype: BUS_USB,
                ..keyboard.clone()
            },
            DeviceIdentity {
                vendor: 0x046d,
                ..keyboard.clone()
            },
            DeviceIdentity {
                product: 0x0042,
                ..keyboard.clone()
            },
            DeviceIdentity {
                name: "Virtual Keyboard".to_owned(),
                ..keyboard.clone()
            },
            DeviceIdentity {
                phys: String::new(),
                ..keyboard.clone()
            },
            DeviceIdentity {
                phys: Product::Mouse.phys().to_owned(),
                ..keyboard
            },
        ];
        for variant in variants {
            assert!(!is_lunette_device(&variant), "{variant:?}");
        }
    }

    #[test]
    fn every_product_has_its_own_id_name_and_path() {
        for (index, product) in Product::ALL.iter().enumerate() {
            for other in &Product::ALL[index + 1..] {
                assert_ne!(product.id(), other.id());
                assert_ne!(product.name(), other.name());
                assert_ne!(product.phys(), other.phys());
            }
        }
    }
}
