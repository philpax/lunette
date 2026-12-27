// SPDX-License-Identifier: GPL-3.0-only

//! Converts `wlx-capture`'s frames into lunette's.

use std::os::fd::BorrowedFd;

use lunette_capture::{
    FrameTransform,
    stream::{CaptureFormat, CapturedFrame, FrameError, FrameSize, MAX_PLANES, ReportedPlane},
};
use smallvec::SmallVec;
use wlx_capture::frame::{FrameFormat, FramePlane, Transform, WlxFrame};

/// Converts a frame during the callback that lends it, duplicating its descriptors.
///
/// # Errors
///
/// Returns an error when the frame type or layout is not representable by the importer.
pub(crate) fn captured_frame(frame: &WlxFrame) -> Result<CapturedFrame, FrameError> {
    match frame {
        WlxFrame::Dmabuf(frame) => {
            let format = capture_format(&frame.format)?;
            let planes: SmallVec<[_; MAX_PLANES]> = frame
                .planes
                .get(..frame.num_planes)
                .ok_or(FrameError::TooManyPlanes {
                    planes: frame.num_planes,
                })?
                .iter()
                .map(reported_plane)
                .collect();
            CapturedFrame::from_dmabuf(format, &planes)
        }
        WlxFrame::MemFd(frame) => CapturedFrame::from_shared_memory(
            capture_format(&frame.format)?,
            reported_plane(&frame.plane),
        ),
        WlxFrame::Implicit(_) => Err(FrameError::Implicit),
        WlxFrame::MemPtr(_) => Err(FrameError::SharedMemory {
            kind: "a mapped pointer",
        }),
    }
}

pub(crate) const fn frame_transform(transform: Transform) -> FrameTransform {
    match transform {
        Transform::Undefined => FrameTransform::Undefined,
        Transform::Normal => FrameTransform::Normal,
        Transform::Rotated90 => FrameTransform::Rotated90,
        Transform::Rotated180 => FrameTransform::Rotated180,
        Transform::Rotated270 => FrameTransform::Rotated270,
        Transform::Flipped => FrameTransform::Flipped,
        Transform::Flipped90 => FrameTransform::Flipped90,
        Transform::Flipped180 => FrameTransform::Flipped180,
        Transform::Flipped270 => FrameTransform::Flipped270,
    }
}

fn capture_format(format: &FrameFormat) -> Result<CaptureFormat, FrameError> {
    Ok(CaptureFormat {
        size: FrameSize::new(format.width, format.height).ok_or(FrameError::EmptyFrame {
            width: format.width,
            height: format.height,
        })?,
        fourcc: format.drm_format.code,
        modifier: format.drm_format.modifier,
        transform: frame_transform(format.transform),
    })
}

fn reported_plane(plane: &FramePlane) -> ReportedPlane<'_> {
    ReportedPlane {
        // SAFETY: upstream holds the descriptor throughout the callback that lends the frame, and
        // the borrow does not outlive the frame.
        descriptor: plane.fd.map(|raw| unsafe { BorrowedFd::borrow_raw(raw) }),
        offset: plane.offset,
        stride: plane.stride,
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use std::os::fd::{AsRawFd, OwnedFd};

    use pretty_assertions::assert_eq;
    use wlx_capture::{
        DrmFormat, DrmFourcc, DrmModifier,
        frame::{DmabufFrame, MemPtrFrame},
    };

    use super::*;

    /// Creates descriptors for tests without touching the filesystem.
    fn pipe() -> (OwnedFd, OwnedFd) {
        let (read, write) = std::io::pipe().expect("a pipe can be created");
        (OwnedFd::from(read), OwnedFd::from(write))
    }

    fn format() -> FrameFormat {
        FrameFormat {
            width: 1920,
            height: 1080,
            drm_format: DrmFormat {
                code: DrmFourcc::Argb8888,
                modifier: DrmModifier::Linear,
            },
            transform: Transform::Undefined,
        }
    }

    /// Creates a dmabuf frame whose raw descriptors remain valid during conversion.
    fn dmabuf_frame(planes: usize) -> (DmabufFrame, Vec<OwnedFd>) {
        let mut owned = Vec::new();
        let mut frame = DmabufFrame {
            format: format(),
            num_planes: planes,
            planes: Default::default(),
            mouse: None,
        };

        for (index, plane) in frame.planes.iter_mut().enumerate().take(planes) {
            let (read, write) = pipe();
            *plane = FramePlane {
                fd: Some(read.as_raw_fd()),
                offset: u32::try_from(index).expect("a small plane index") * 4096,
                stride: 7680,
            };
            owned.push(read);
            owned.push(write);
        }

        (frame, owned)
    }

    #[test]
    fn a_dmabuf_frame_converts_with_every_plane_intact() {
        let (frame, _owners) = dmabuf_frame(3);

        let captured =
            captured_frame(&WlxFrame::Dmabuf(frame)).expect("a well-formed dmabuf frame");

        let planes = captured.planes().expect("a dmabuf frame has planes");
        assert_eq!(
            planes
                .iter()
                .map(|plane| (plane.offset(), plane.stride()))
                .collect::<Vec<_>>(),
            vec![(0, 7680), (4096, 7680), (8192, 7680)],
        );
        assert_eq!(
            captured.format().size,
            FrameSize::new(1920, 1080).expect("non-zero")
        );
        assert_eq!(captured.format().fourcc, DrmFourcc::Argb8888);
        assert_eq!(captured.format().modifier, DrmModifier::Linear);
    }

    #[test]
    fn a_converted_frame_holds_its_own_descriptors() {
        let (frame, owners) = dmabuf_frame(1);
        let borrowed = frame.planes[0].fd.expect("the plane has a descriptor");

        let captured =
            captured_frame(&WlxFrame::Dmabuf(frame)).expect("a well-formed dmabuf frame");

        assert_ne!(
            captured.planes().expect("a dmabuf frame has planes")[0]
                .descriptor()
                .as_raw_fd(),
            borrowed,
            "the frame kept the callback's own descriptor number, which PipeWire may close",
        );
        drop(owners);
    }

    #[test]
    fn a_stream_that_reports_no_transform_leaves_the_frame_undefined() {
        let (frame, _owners) = dmabuf_frame(1);

        let captured =
            captured_frame(&WlxFrame::Dmabuf(frame)).expect("a well-formed dmabuf frame");

        assert_eq!(captured.format().transform, FrameTransform::Undefined);
    }

    #[test]
    fn every_transform_the_stream_can_report_is_carried_across() {
        for (reported, expected) in [
            (Transform::Rotated90, FrameTransform::Rotated90),
            (Transform::Rotated180, FrameTransform::Rotated180),
            (Transform::Rotated270, FrameTransform::Rotated270),
            (Transform::Flipped, FrameTransform::Flipped),
            (Transform::Flipped90, FrameTransform::Flipped90),
            (Transform::Flipped180, FrameTransform::Flipped180),
            (Transform::Flipped270, FrameTransform::Flipped270),
        ] {
            let (mut frame, _owners) = dmabuf_frame(1);
            frame.format.transform = reported;

            let captured =
                captured_frame(&WlxFrame::Dmabuf(frame)).expect("a well-formed dmabuf frame");

            assert_eq!(captured.format().transform, expected, "{reported:?}");
        }
    }

    #[test]
    fn an_implicit_frame_is_rejected_rather_than_ignored() {
        let error = captured_frame(&WlxFrame::Implicit(Transform::Normal))
            .expect_err("generic conversion cannot identify the exporter's buffer");

        assert!(matches!(error, FrameError::Implicit), "{error}");
    }

    #[test]
    fn a_shared_memory_frame_is_rejected_by_name() {
        let error = captured_frame(&WlxFrame::MemPtr(MemPtrFrame {
            format: format(),
            ptr: 0,
            size: 0,
            mouse: None,
        }))
        .expect_err("safe conversion does not dereference arbitrary mapped pointers");

        assert!(
            matches!(error, FrameError::SharedMemory { kind } if kind.contains("mapped pointer")),
            "the diagnosis has to name which shared-memory path arrived: {error}",
        );
    }

    #[test]
    fn a_frame_with_no_pixels_in_it_is_rejected() {
        let (mut frame, _owners) = dmabuf_frame(1);
        frame.format.height = 0;

        assert!(matches!(
            captured_frame(&WlxFrame::Dmabuf(frame)),
            Err(FrameError::EmptyFrame {
                width: 1920,
                height: 0,
            }),
        ));
    }

    #[test]
    fn a_plane_count_past_the_reported_planes_is_rejected_rather_than_indexed() {
        let (mut frame, _owners) = dmabuf_frame(1);
        frame.num_planes = MAX_PLANES + 1;

        assert!(matches!(
            captured_frame(&WlxFrame::Dmabuf(frame)),
            Err(FrameError::TooManyPlanes { planes: 5 }),
        ));
    }
}
