//! Linux-only: the seam between the compositor's client buffers and the graphics
//! device that imports them.

use smithay::backend::allocator::{Format, dmabuf::Dmabuf};

use crate::{ImportedImage, PixelBuffer, PixelFormat, PixelSize};

/// Imports committed client buffers without coupling the compositor to graphics APIs.
///
/// Implementations run on the compositor thread. They may create images and allocate
/// memory, but must not submit queue work because the frame thread owns the queue.
/// This seam also lets compositor tests run without a graphics device.
pub trait BufferImporter: Send + std::fmt::Debug {
    /// Imports a client's dmabuf.
    ///
    /// The `Dmabuf` owns its file descriptors and closes them on drop. An
    /// implementation that transfers a descriptor to the graphics API must duplicate it.
    fn import_dmabuf(&mut self, dmabuf: &Dmabuf) -> Result<ImportedImage, ImportFailed>;

    /// Copies a client's shared-memory buffer into tightly packed pixels.
    ///
    /// The compositor copies `pixels` from the client's pool mapping before this
    /// call and does not pass the mapping to the importer. The slice does not
    /// outlive this call, and the frame thread uploads the returned pixels
    /// because it owns the graphics queue.
    fn import_shm(&mut self, pixels: &[u8], layout: ShmLayout)
    -> Result<PixelBuffer, ImportFailed>;

    /// Whether the importer can accept dmabuf objects from the client.
    ///
    /// A graphics restart returns `false` while no device is available. The dmabuf
    /// protocol must still acknowledge buffer creation: rejecting the import there
    /// disconnects the client, while rejecting the buffer at commit lets it redraw.
    fn accepts_imports(&self) -> bool;

    /// Drops cached imports whose client buffers are no longer alive.
    ///
    /// Implementations with weak cache keys must sweep after dispatch and when a
    /// surface releases content, because dropping a `wl_buffer` does not sweep the cache.
    fn sweep(&mut self);
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ImportFailed {
    message: String,
}

impl ImportFailed {
    #[must_use]
    pub fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
        }
    }
}

impl std::fmt::Display for ImportFailed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "import: {}", self.message)
    }
}

impl std::error::Error for ImportFailed {}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ShmLayout {
    pub size: PixelSize,
    /// Bytes per row, including any client padding.
    pub stride: u32,
    pub format: PixelFormat,
}

/// What lunette can accept over `zwp_linux_dmabuf_v1`.
///
/// Both fields come from the graphics device, which this crate does not have,
/// so they arrive as a parameter. Without a device (in a test, or on a machine
/// whose driver lacks the import extensions), the global is still advertised
/// with no formats, and clients fall back to `wl_shm`.
#[derive(Clone, Debug, Default)]
pub struct DmabufSupport {
    /// The DRM render node for these formats. Version 4 feedback requires it.
    pub main_device: Option<RenderNode>,
    pub formats: Vec<Format>,
}

/// A DRM render node, as the `st_rdev` of its device file.
///
/// Wrapping `libc::dev_t` prevents confusing a device number with its major or
/// minor component.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct RenderNode(libc::dev_t);

impl RenderNode {
    /// Builds a device number from the major and minor a Vulkan
    /// `VkPhysicalDeviceDrmPropertiesEXT` reports.
    #[must_use]
    pub fn from_major_minor(major: u32, minor: u32) -> Self {
        Self(libc::makedev(major, minor))
    }

    #[must_use]
    pub const fn get(self) -> libc::dev_t {
        self.0
    }
}
