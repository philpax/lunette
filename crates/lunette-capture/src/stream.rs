//! Linux-only: the captured frame and the queue that carries it from a backend's callback to the main
//! thread.
//!
//! The main thread performs every Vulkan import, so this crate does not depend on a graphics API.

use std::{
    collections::VecDeque,
    error::Error,
    fmt,
    num::{NonZeroU32, NonZeroUsize},
    os::fd::{AsFd, BorrowedFd, OwnedFd},
};

// Re-exported so callers can provide importer formats without naming the crate.
pub use drm_fourcc::{DrmFormat, DrmFourcc, DrmModifier};
use parking_lot::Mutex;
use smallvec::SmallVec;

pub use crate::FrameTransform;

/// The maximum number of planes a dmabuf has.
pub const MAX_PLANES: usize = 4;

/// A captured frame ready for import or upload.
///
/// It crosses the thread boundary without a graphics dependency.
#[derive(Debug)]
pub enum CapturedFrame {
    /// Dmabuf planes, imported as an image.
    Dmabuf {
        format: CaptureFormat,
        planes: SmallVec<[CapturedPlane; MAX_PLANES]>,
    },
    /// Packed shared-memory pixels, owned independently of the capture callback.
    ///
    /// The format is little-endian `Argb8888` or `Xrgb8888` with no row padding, and an `Xrgb8888` frame has its unused byte set opaque.
    Pixels {
        format: CaptureFormat,
        pixels: Vec<u8>,
    },
}

impl CapturedFrame {
    #[must_use]
    pub const fn format(&self) -> CaptureFormat {
        match self {
            Self::Dmabuf { format, .. } | Self::Pixels { format, .. } => *format,
        }
    }

    /// The dmabuf planes, or `None` for a shared-memory frame.
    #[must_use]
    pub fn planes(&self) -> Option<&[CapturedPlane]> {
        match self {
            Self::Dmabuf { planes, .. } => Some(planes),
            Self::Pixels { .. } => None,
        }
    }

    /// Builds a frame from an exported destination whose descriptor stays live for the call.
    ///
    /// # Errors
    ///
    /// Returns [`FrameError::DuplicateDescriptor`] if the descriptor cannot be retained.
    pub fn from_exported(
        format: CaptureFormat,
        descriptor: BorrowedFd<'_>,
        offset: u32,
        stride: u32,
    ) -> Result<Self, FrameError> {
        let descriptor = descriptor
            .try_clone_to_owned()
            .map_err(|cause| FrameError::DuplicateDescriptor { plane: 0, cause })?;
        Ok(Self::Dmabuf {
            format,
            planes: [CapturedPlane {
                descriptor,
                offset,
                stride,
            }]
            .into_iter()
            .collect(),
        })
    }

    /// Copies shared-memory pixels out of a backend's buffer, converting them to
    /// the layout [`Self::Pixels`] states in the same pass.
    ///
    /// # Errors
    ///
    /// Returns an error when the format or layout is not a packed 32-bit one, or
    /// when the descriptor holds fewer pixels than the layout describes.
    pub fn from_shared_memory(
        mut format: CaptureFormat,
        plane: ReportedPlane<'_>,
    ) -> Result<Self, FrameError> {
        let stride = plane.unsigned_stride(0)?;
        let packing = Packing::of(format.fourcc).ok_or(UNSUPPORTED_SHARED_MEMORY)?;
        let length = pixel_length(format.size, stride)?;
        let descriptor = plane.duplicate(0)?;
        let file = std::fs::File::from(descriptor);
        let mut source = vec![0; length];
        std::os::unix::fs::FileExt::read_exact_at(&file, &mut source, u64::from(plane.offset))
            .map_err(FrameError::ReadPixels)?;
        let row = format.size.width() as usize * 4;
        let mut pixels = Vec::with_capacity(row * format.size.height() as usize);
        for line in source.chunks_exact(stride as usize) {
            for &[blue, green, red, alpha] in line[..row].as_chunks::<4>().0 {
                let (blue, red) = if packing.swap {
                    (red, blue)
                } else {
                    (blue, red)
                };
                let alpha = if packing.opaque { u8::MAX } else { alpha };
                pixels.extend_from_slice(&[blue, green, red, alpha]);
            }
        }
        format.fourcc = packing.fourcc;
        Ok(Self::Pixels { format, pixels })
    }

    /// Builds a frame from parts for tests that do not run PipeWire.
    #[cfg(any(test, feature = "test-fakes"))]
    #[must_use]
    pub fn from_parts(
        format: CaptureFormat,
        planes: impl IntoIterator<Item = (OwnedFd, u32, u32)>,
    ) -> Self {
        Self::Dmabuf {
            format,
            planes: planes
                .into_iter()
                .map(|(descriptor, offset, stride)| CapturedPlane {
                    descriptor,
                    offset,
                    stride,
                })
                .collect(),
        }
    }

    /// Takes ownership of a dmabuf's planes by duplicating their descriptors.
    ///
    /// # Errors
    ///
    /// Returns an error when the plane count or a plane's layout is not
    /// representable by the importer.
    pub fn from_dmabuf(
        format: CaptureFormat,
        planes: &[ReportedPlane<'_>],
    ) -> Result<Self, FrameError> {
        if planes.is_empty() {
            return Err(FrameError::NoPlanes);
        }
        if planes.len() > MAX_PLANES {
            return Err(FrameError::TooManyPlanes {
                planes: planes.len(),
            });
        }

        let planes = planes
            .iter()
            .enumerate()
            .map(|(index, plane)| {
                Ok(CapturedPlane {
                    stride: plane.unsigned_stride(index)?,
                    descriptor: plane.duplicate(index)?,
                    offset: plane.offset,
                })
            })
            .collect::<Result<_, _>>()?;

        Ok(Self::Dmabuf { format, planes })
    }
}

/// One plane as a capture backend reports it, before validation.
///
/// The backend owns the descriptor, which stays valid only for its callback.
#[derive(Clone, Copy, Debug)]
pub struct ReportedPlane<'fd> {
    pub descriptor: Option<BorrowedFd<'fd>>,
    pub offset: u32,
    pub stride: i32,
}

impl ReportedPlane<'_> {
    /// Vulkan's row pitch is unsigned, so a negative stride cannot describe the
    /// bottom-up layout without misrepresenting the buffer.
    fn unsigned_stride(&self, index: usize) -> Result<u32, FrameError> {
        u32::try_from(self.stride).map_err(|_| FrameError::NegativeStride {
            plane: index,
            stride: self.stride,
        })
    }

    fn duplicate(&self, index: usize) -> Result<OwnedFd, FrameError> {
        self.descriptor
            .ok_or(FrameError::MissingDescriptor { plane: index })?
            .try_clone_to_owned()
            .map_err(|cause| FrameError::DuplicateDescriptor {
                plane: index,
                cause,
            })
    }
}

const UNSUPPORTED_SHARED_MEMORY: FrameError = FrameError::SharedMemory {
    kind: "an unsupported shared-memory layout",
};

/// How a shared-memory format converts to the packed layout.
struct Packing {
    fourcc: DrmFourcc,
    /// Whether the red and blue bytes trade places.
    swap: bool,
    /// Whether the fourth byte is padding to be set opaque.
    opaque: bool,
}

impl Packing {
    const fn of(fourcc: DrmFourcc) -> Option<Self> {
        let (fourcc, swap, opaque) = match fourcc {
            DrmFourcc::Argb8888 => (DrmFourcc::Argb8888, false, false),
            DrmFourcc::Xrgb8888 => (DrmFourcc::Xrgb8888, false, true),
            DrmFourcc::Abgr8888 => (DrmFourcc::Argb8888, true, false),
            DrmFourcc::Xbgr8888 => (DrmFourcc::Xrgb8888, true, true),
            _ => return None,
        };
        Some(Self {
            fourcc,
            swap,
            opaque,
        })
    }
}

/// The bytes a shared-memory frame occupies from its offset.
fn pixel_length(size: FrameSize, stride: u32) -> Result<usize, FrameError> {
    let row = size
        .width()
        .checked_mul(4)
        .ok_or(UNSUPPORTED_SHARED_MEMORY)?;
    if stride < row {
        return Err(UNSUPPORTED_SHARED_MEMORY);
    }
    let length = usize::try_from(stride)
        .ok()
        .and_then(|stride| stride.checked_mul(size.height() as usize))
        .ok_or(UNSUPPORTED_SHARED_MEMORY)?;
    if length > isize::MAX as usize {
        return Err(UNSUPPORTED_SHARED_MEMORY);
    }
    Ok(length)
}

/// An owned descriptor and layout for one dmabuf plane.
#[derive(Debug)]
pub struct CapturedPlane {
    descriptor: OwnedFd,
    offset: u32,
    stride: u32,
}

impl CapturedPlane {
    #[must_use]
    pub fn descriptor(&self) -> BorrowedFd<'_> {
        self.descriptor.as_fd()
    }

    #[must_use]
    pub const fn offset(&self) -> u32 {
        self.offset
    }

    #[must_use]
    pub const fn stride(&self) -> u32 {
        self.stride
    }
}

/// The format and transform required to import a captured frame.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct CaptureFormat {
    pub size: FrameSize,
    pub fourcc: DrmFourcc,
    pub modifier: DrmModifier,
    pub transform: FrameTransform,
}

/// A frame's non-empty dimensions.
///
/// An empty frame cannot produce an image, so the capture boundary rejects it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct FrameSize {
    width: NonZeroU32,
    height: NonZeroU32,
}

impl FrameSize {
    #[must_use]
    pub const fn new(width: u32, height: u32) -> Option<Self> {
        match (NonZeroU32::new(width), NonZeroU32::new(height)) {
            (Some(width), Some(height)) => Some(Self { width, height }),
            _ => None,
        }
    }

    #[must_use]
    pub const fn width(self) -> u32 {
        self.width.get()
    }

    #[must_use]
    pub const fn height(self) -> u32 {
        self.height.get()
    }
}

impl fmt::Display for FrameSize {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}x{}", self.width, self.height)
    }
}

/// A bounded queue that discards old entries and never blocks the producer.
///
/// PipeWire's process callback and the frame loop must not wait for each other.
#[derive(Debug)]
pub struct FrameQueue<T> {
    capacity: NonZeroUsize,
    inner: Mutex<QueueInner<T>>,
}

impl<T> FrameQueue<T> {
    #[must_use]
    pub fn new(capacity: NonZeroUsize) -> Self {
        Self {
            capacity,
            inner: Mutex::new(QueueInner {
                entries: VecDeque::with_capacity(capacity.get()),
                refused_before: false,
            }),
        }
    }

    /// Queues an entry and discards the oldest entry when full.
    pub fn push(&self, entry: T) -> Pushed {
        let mut inner = self.inner.lock();

        let pushed = if inner.entries.len() >= self.capacity.get() {
            inner.entries.pop_front();
            Pushed::DroppedOldest
        } else {
            Pushed::Accepted
        };

        inner.entries.push_back(entry);
        pushed
    }

    /// Returns the newest entry and discards older queued entries.
    #[must_use]
    pub fn take_latest(&self) -> Option<T> {
        let mut inner = self.inner.lock();
        let newest = inner.entries.pop_back()?;
        inner.entries.clear();
        Some(newest)
    }

    /// Records a conversion refusal and reports whether it is the first for this stream.
    pub fn record_refusal(&self) -> Refusal {
        let mut inner = self.inner.lock();
        if inner.refused_before {
            Refusal::Again
        } else {
            inner.refused_before = true;
            Refusal::First
        }
    }
}

/// The result of pushing an entry into the queue.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pushed {
    Accepted,
    /// The queue was full, so the oldest frame was discarded to retain the newest.
    DroppedOldest,
}

/// Whether a frame conversion refusal is the first for this stream.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refusal {
    First,
    Again,
}

/// Why a captured frame could not reach the importer.
#[derive(Debug)]
pub enum FrameError {
    /// The generic conversion has no exporter to identify the completed buffer.
    Implicit,
    /// The shared-memory frame has no supported descriptor-backed pixel layout.
    SharedMemory {
        kind: &'static str,
    },
    ReadPixels(std::io::Error),
    EmptyFrame {
        width: u32,
        height: u32,
    },
    NoPlanes,
    TooManyPlanes {
        planes: usize,
    },
    MissingDescriptor {
        plane: usize,
    },
    NegativeStride {
        plane: usize,
        stride: i32,
    },
    DuplicateDescriptor {
        plane: usize,
        cause: std::io::Error,
    },
}

impl fmt::Display for FrameError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "capture: ")?;
        match self {
            Self::Implicit => f.write_str("the completed buffer requires its capture exporter"),
            Self::SharedMemory { kind } => {
                write!(f, "the stream delivered {kind}, which cannot be copied")
            }
            Self::ReadPixels(_) => f.write_str("the shared-memory pixels could not be read"),
            Self::EmptyFrame { width, height } => {
                write!(f, "a frame of {width}x{height} has no image in it")
            }
            Self::NoPlanes => f.write_str("the frame carries no planes"),
            Self::TooManyPlanes { planes } => write!(
                f,
                "the frame carries {planes} planes, and a dmabuf has at most {MAX_PLANES}"
            ),
            Self::MissingDescriptor { plane } => {
                write!(f, "plane {plane} carries no descriptor")
            }
            Self::NegativeStride { plane, stride } => write!(
                f,
                "plane {plane} has a stride of {stride}, so its rows run bottom-up and no image \
                 layout can describe it"
            ),
            Self::DuplicateDescriptor { plane, .. } => {
                write!(f, "plane {plane}'s descriptor could not be duplicated")
            }
        }
    }
}

impl Error for FrameError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::DuplicateDescriptor { cause, .. } | Self::ReadPixels(cause) => Some(cause),
            Self::Implicit
            | Self::SharedMemory { .. }
            | Self::EmptyFrame { .. }
            | Self::NoPlanes
            | Self::TooManyPlanes { .. }
            | Self::MissingDescriptor { .. }
            | Self::NegativeStride { .. } => None,
        }
    }
}

#[derive(Debug)]
struct QueueInner<T> {
    entries: VecDeque<T>,
    refused_before: bool,
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use std::{io::Write, os::fd::FromRawFd};

    use pretty_assertions::assert_eq;

    use super::*;

    fn queue(capacity: usize) -> FrameQueue<u32> {
        FrameQueue::new(NonZeroUsize::new(capacity).expect("a positive capacity"))
    }

    /// Creates descriptors for tests without touching the filesystem.
    fn pipe() -> (OwnedFd, OwnedFd) {
        let (read, write) = std::io::pipe().expect("a pipe can be created");
        (OwnedFd::from(read), OwnedFd::from(write))
    }

    fn format(width: u32, height: u32, fourcc: DrmFourcc) -> CaptureFormat {
        CaptureFormat {
            size: FrameSize::new(width, height).expect("non-zero"),
            fourcc,
            modifier: DrmModifier::Linear,
            transform: FrameTransform::Undefined,
        }
    }

    fn screen() -> CaptureFormat {
        format(1920, 1080, DrmFourcc::Argb8888)
    }

    fn plane(descriptor: &OwnedFd, offset: u32, stride: i32) -> ReportedPlane<'_> {
        ReportedPlane {
            descriptor: Some(descriptor.as_fd()),
            offset,
            stride,
        }
    }

    fn memfd() -> std::fs::File {
        // SAFETY: the literal is NUL-terminated and the descriptor is owned on success.
        let raw = unsafe { libc::memfd_create(c"capture-test".as_ptr(), libc::MFD_CLOEXEC) };
        assert!(raw >= 0, "memfd_create succeeds");
        // SAFETY: memfd_create returned a new owned descriptor.
        unsafe { std::fs::File::from_raw_fd(raw) }
    }

    #[test]
    fn a_dmabuf_keeps_every_plane_in_order() {
        let (read, _write) = pipe();
        let captured = CapturedFrame::from_dmabuf(
            screen(),
            &[
                plane(&read, 0, 7680),
                plane(&read, 4096, 7680),
                plane(&read, 8192, 3840),
            ],
        )
        .expect("a well-formed dmabuf");

        assert_eq!(captured.format(), screen());
        assert_eq!(
            captured
                .planes()
                .expect("a dmabuf frame has planes")
                .iter()
                .map(|plane| (plane.offset(), plane.stride()))
                .collect::<Vec<_>>(),
            vec![(0, 7680), (4096, 7680), (8192, 3840)],
        );
    }

    #[test]
    fn a_dmabuf_without_a_representable_plane_count_is_rejected() {
        let (read, _write) = pipe();

        assert!(matches!(
            CapturedFrame::from_dmabuf(screen(), &[]),
            Err(FrameError::NoPlanes),
        ));
        assert!(matches!(
            CapturedFrame::from_dmabuf(screen(), &[plane(&read, 0, 7680); MAX_PLANES + 1]),
            Err(FrameError::TooManyPlanes { planes: 5 }),
        ));
    }

    #[test]
    fn a_plane_with_no_descriptor_is_rejected_rather_than_skipped() {
        let (read, _write) = pipe();
        let missing = ReportedPlane {
            descriptor: None,
            ..plane(&read, 0, 7680)
        };

        assert!(matches!(
            CapturedFrame::from_dmabuf(screen(), &[plane(&read, 0, 7680), missing]),
            Err(FrameError::MissingDescriptor { plane: 1 }),
        ));
    }

    #[test]
    fn a_bottom_up_plane_is_rejected_rather_than_widened() {
        let (read, _write) = pipe();

        assert!(matches!(
            CapturedFrame::from_dmabuf(screen(), &[plane(&read, 0, -7680)]),
            Err(FrameError::NegativeStride {
                plane: 0,
                stride: -7680,
            }),
        ));
    }

    #[test]
    fn a_rejected_frame_leaks_no_descriptor() {
        let (read, write) = pipe();
        let missing = ReportedPlane {
            descriptor: None,
            ..plane(&read, 0, 7680)
        };
        assert!(CapturedFrame::from_dmabuf(screen(), &[plane(&read, 0, 7680), missing]).is_err());

        drop(read);
        // A leaked duplicate would keep the read end open, and the write would succeed.
        let error = std::fs::File::from(write)
            .write_all(&[0])
            .expect_err("the read end is closed, so the write has no reader");
        assert_eq!(error.kind(), std::io::ErrorKind::BrokenPipe);
    }

    #[test]
    fn shared_memory_pixels_are_packed_and_converted() {
        let file = memfd();
        let bytes = [
            99, 99, 1, 2, 3, 4, 80, 80, 80, 80, 5, 6, 7, 8, 90, 90, 90, 90,
        ];
        std::os::unix::fs::FileExt::write_all_at(&file, &bytes, 0).expect("pixels can be written");
        let descriptor = OwnedFd::from(file);

        let frame = CapturedFrame::from_shared_memory(
            format(1, 2, DrmFourcc::Xbgr8888),
            plane(&descriptor, 2, 8),
        )
        .expect("padded shared memory is supported");
        drop(descriptor);

        let CapturedFrame::Pixels { format, pixels } = frame else {
            panic!("a shared-memory frame carries pixels");
        };
        assert_eq!(format.fourcc, DrmFourcc::Xrgb8888);
        assert_eq!(pixels, [3, 2, 1, 255, 7, 6, 5, 255]);
    }

    #[test]
    fn a_truncated_shared_memory_frame_reports_a_pixel_read_failure() {
        let descriptor = OwnedFd::from(memfd());
        let error = CapturedFrame::from_shared_memory(
            format(1, 1, DrmFourcc::Argb8888),
            plane(&descriptor, 0, 4),
        )
        .expect_err("the descriptor contains no pixels");
        assert!(matches!(error, FrameError::ReadPixels(_)));
    }

    #[test]
    fn a_full_queue_keeps_the_newest_and_taking_it_discards_the_rest() {
        let queue = queue(2);

        assert_eq!(queue.push(1), Pushed::Accepted);
        assert_eq!(queue.push(2), Pushed::Accepted);
        assert_eq!(queue.push(3), Pushed::DroppedOldest);
        let _ = queue.push(4);

        assert_eq!(queue.take_latest(), Some(4));
        assert_eq!(queue.take_latest(), None);
    }

    #[test]
    fn only_the_first_refusal_is_worth_saying_out_loud() {
        let queue = queue(2);

        assert_eq!(queue.record_refusal(), Refusal::First);
        assert_eq!(queue.record_refusal(), Refusal::Again);
        assert_eq!(queue.record_refusal(), Refusal::Again);
    }
}
