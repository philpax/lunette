//! The ledger's bookkeeping, exercised without a graphics device.
//!
//! The generic type parameter on [`TextureLedger`] lets a texture here be an
//! integer or a counter. The rotation, the frame check, the dead-handle rule,
//! the retirement schedule, and the stabilising copy are production code
//! paths. The texture itself is a stand-in.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

use std::{
    cell::{Cell, RefCell},
    rc::Rc,
};

#[cfg(target_os = "linux")]
use lunette_protocol::ImportedImage;
use lunette_protocol::PixelFormat as ShmFormat;
use pretty_assertions::assert_eq;

use super::*;

/// Stands in for a LÖVR texture. The ledger never dereferences what it
/// holds, so the stand-in needs no texture behaviour.
type FakeTexture = u32;

fn surface(raw: u64) -> SurfaceId {
    SurfaceId::new(raw).expect("non-zero")
}

fn image(raw: u64) -> ImageHandle {
    ImageHandle::new(raw).expect("non-zero")
}

fn frame(raw: u64) -> FrameGeneration {
    let mut generation = FrameGeneration::INITIAL;
    for _ in 0..raw {
        generation = generation.next();
    }
    generation
}

fn description(width: u32, height: u32) -> TextureDescription {
    TextureDescription {
        size: PixelSize::new(width, height),
        alpha: Alpha::Present,
    }
}

fn ledger() -> TextureLedger<FakeTexture> {
    TextureLedger::new()
}

/// An imported texture handed back with no stabilised copy alongside it.
/// Every change to a surface nobody has stabilised produces this release.
fn released(imported: Option<FakeTexture>) -> Released<FakeTexture> {
    Released {
        imported,
        stable: None,
    }
}

#[test]
fn a_handle_from_this_frame_resolves() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(64, 32));

    let reference = TextureRef::new(surface(1), frame(3));
    assert_eq!(ledger.lookup(reference, frame(3)), Ok(&7));
}

#[test]
fn a_handle_from_an_earlier_frame_is_refused() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(64, 32));

    let reference = TextureRef::new(surface(1), frame(3));
    assert_eq!(
        ledger.lookup(reference, frame(4)),
        Err(TextureUnavailable::Stale {
            obtained: frame(3),
            current: frame(4),
        }),
        "the texture rotates as the client cycles buffers, so a cached handle is not merely \
         stale bookkeeping"
    );
}

#[test]
fn a_handle_to_an_unknown_surface_resolves_to_nothing() {
    assert_eq!(
        ledger().lookup(TextureRef::new(surface(1), frame(1)), frame(1)),
        Err(TextureUnavailable::Unknown)
    );
}

#[test]
fn installing_a_texture_returns_the_one_it_replaces() {
    let mut ledger = ledger();

    assert_eq!(
        ledger.install(surface(1), 1, description(64, 32)),
        released(None)
    );
    assert_eq!(
        ledger.install(surface(1), 2, description(64, 32)),
        released(Some(1)),
        "the previous texture is handed back so its reference can be dropped"
    );
    assert_eq!(
        ledger.lookup(TextureRef::new(surface(1), frame(0)), frame(0)),
        Ok(&2)
    );
}

#[test]
fn surfaces_do_not_replace_each_others_textures() {
    let mut ledger = ledger();
    assert_eq!(
        ledger.install(surface(1), 1, description(64, 32)),
        released(None)
    );
    assert_eq!(
        ledger.install(surface(2), 2, description(64, 32)),
        released(None)
    );

    assert_eq!(
        ledger.lookup(TextureRef::new(surface(1), frame(0)), frame(0)),
        Ok(&1)
    );
    assert_eq!(
        ledger.lookup(TextureRef::new(surface(2), frame(0)), frame(0)),
        Ok(&2)
    );
}

#[test]
fn a_dead_surface_keeps_its_last_known_description() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(1280, 720));

    assert_eq!(ledger.mark_dead(surface(1)), released(Some(7)));
    assert_eq!(
        ledger.describe(surface(1)),
        Some(description(1280, 720)),
        "a handle whose client has exited reads its last-known values rather than nothing"
    );
}

#[test]
fn a_dead_surface_reports_death_rather_than_staleness() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(64, 32));
    ledger.mark_dead(surface(1));

    assert_eq!(
        ledger.lookup(TextureRef::new(surface(1), frame(1)), frame(9)),
        Err(TextureUnavailable::Dead),
        "a handle to an exited client is both dead and stale, and death is the answer that \
         does not raise"
    );
}

#[test]
fn marking_a_surface_dead_twice_yields_the_texture_once() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(64, 32));

    assert_eq!(ledger.mark_dead(surface(1)), released(Some(7)));
    assert_eq!(
        ledger.mark_dead(surface(1)),
        released(None),
        "a second call must not hand out a reference that has already been dropped"
    );
}

#[test]
fn marking_an_unknown_surface_dead_does_nothing() {
    let mut ledger = ledger();
    assert_eq!(ledger.mark_dead(surface(4)), released(None));
    assert_eq!(
        ledger.lookup(TextureRef::new(surface(4), frame(0)), frame(0)),
        Err(TextureUnavailable::Unknown)
    );
    assert_eq!(ledger.describe(surface(4)), None);
}

#[test]
fn forgetting_a_surface_removes_it_entirely() {
    let mut ledger = ledger();
    ledger.install(surface(1), 7, description(64, 32));

    assert_eq!(ledger.forget(surface(1)), released(Some(7)));
    assert_eq!(ledger.describe(surface(1)), None);
    assert_eq!(ledger.forget(surface(1)), released(None));
}

#[test]
fn a_retired_image_is_not_destroyed_in_the_frame_it_was_retired() {
    let mut ledger = ledger();
    ledger.retire_image(image(1), frame(5));

    assert_eq!(
        ledger.collect_due_images(frame(5)),
        Vec::new(),
        "LÖVR retires the view at the end of this tick, so the image is still named by a \
         recorded command buffer"
    );
}

#[test]
fn a_retired_image_is_destroyed_once_its_deferral_has_elapsed() {
    let mut ledger = ledger();
    ledger.retire_image(image(1), frame(5));
    ledger.retire_image(image(2), frame(6));

    assert_eq!(ledger.collect_due_images(frame(6)), Vec::new());
    assert_eq!(
        ledger.collect_due_images(frame(7)),
        vec![image(1)],
        "an image whose deferral has not elapsed stays pending"
    );
    assert_eq!(ledger.collect_due_images(frame(8)), vec![image(2)]);
    assert_eq!(
        ledger.collect_due_images(frame(9)),
        Vec::new(),
        "an image is collected exactly once, or it is freed twice"
    );
}

// The format table owns the alpha mapping; this pins that the description follows it.
#[cfg(target_os = "linux")]
#[test]
fn an_imported_image_is_described_with_its_formats_alpha_and_size() {
    for (format, alpha) in [
        (smithay::backend::allocator::Fourcc::Xrgb8888, Alpha::Opaque),
        (
            smithay::backend::allocator::Fourcc::Argb8888,
            Alpha::Present,
        ),
    ] {
        let buffer = ImportedBuffer::Image(ImportedImage {
            image: image(1),
            size: PixelSize::new(8, 4),
            format,
            modifier: smithay::backend::allocator::Modifier::Linear,
            residence: lunette_protocol::MemoryResidence::Local,
        });

        assert_eq!(
            describe(&buffer),
            TextureDescription {
                size: PixelSize::new(8, 4),
                alpha,
            },
            "{format:?}"
        );
    }
}

#[test]
fn an_uploaded_buffer_always_carries_alpha_because_the_repack_forced_it() {
    for format in [ShmFormat::Argb8888, ShmFormat::Xrgb8888] {
        let pixels =
            PixelBuffer::new(PixelSize::new(1, 1), format, vec![1, 2, 3, 255]).expect("one pixel");

        assert_eq!(
            describe(&ImportedBuffer::Pixels(pixels)),
            TextureDescription {
                size: PixelSize::new(1, 1),
                alpha: Alpha::Present,
            }
        );
    }
}

impl CopyableTexture for FakeTexture {
    fn allocate_copy(&self) -> Option<Self> {
        None
    }

    fn copy_to(&self, _: &Self) -> bool {
        false
    }
}

/// Stands in for a texture that can be copied into.
///
/// Identity is the number, the property the stabilising copy provides, so
/// equality is the number alone. Every texture descended from one source
/// shares a log of the copies made between them. A test reads the log to
/// see the copies the ledger made.
#[derive(Clone, Debug)]
struct CountingTexture {
    id: u32,
    remote: bool,
    shared: Rc<Shared>,
}

#[derive(Debug, Default)]
struct Shared {
    /// The last identifier handed out by [`CopyableTexture::allocate_copy`].
    allocated: Cell<u32>,
    /// Every copy, as the source and the destination it is written into.
    copies: RefCell<Vec<(u32, u32)>>,
    /// Whether the device refuses to allocate or to copy.
    refuse: Cell<bool>,
}

impl CountingTexture {
    fn new(id: u32) -> Self {
        Self {
            id,
            remote: false,
            shared: Rc::new(Shared {
                allocated: Cell::new(1000),
                ..Shared::default()
            }),
        }
    }

    /// A buffer that a client rendered on another GPU.
    fn remote(id: u32) -> Self {
        Self {
            remote: true,
            ..Self::new(id)
        }
    }

    /// Another source recorded in the same log, standing in for the next buffer
    /// a client commits.
    fn rotated(&self, id: u32) -> Self {
        Self {
            id,
            remote: self.remote,
            shared: Rc::clone(&self.shared),
        }
    }

    fn copies(&self) -> Vec<(u32, u32)> {
        self.shared.copies.borrow().clone()
    }

    fn refuse(&self) {
        self.shared.refuse.set(true);
    }
}

impl PartialEq for CountingTexture {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
    }
}

impl Eq for CountingTexture {}

impl CopyableTexture for CountingTexture {
    fn is_remote(&self) -> bool {
        self.remote
    }

    fn allocate_copy(&self) -> Option<Self> {
        if self.shared.refuse.get() {
            return None;
        }

        let id = self.shared.allocated.get() + 1;
        self.shared.allocated.set(id);
        Some(Self {
            remote: false,
            ..self.rotated(id)
        })
    }

    fn copy_to(&self, destination: &Self) -> bool {
        if self.shared.refuse.get() {
            return false;
        }

        self.shared
            .copies
            .borrow_mut()
            .push((self.id, destination.id));
        true
    }
}

/// A ledger holding one stabilised surface, with the source that fills it.
fn stabilized() -> (TextureLedger<CountingTexture>, CountingTexture, u32) {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::new(1);
    ledger.install(surface(1), source.clone(), description(64, 32));

    let stable = ledger
        .stabilize(TextureRef::new(surface(1), frame(1)), frame(1))
        .expect("the first stabilise allocates")
        .id;

    (ledger, source, stable)
}

#[test]
fn stabilizing_allocates_a_texture_and_fills_it_from_the_client_buffer() {
    let (_, source, stable) = stabilized();

    assert_ne!(stable, source.id, "the copy is lunette's, not the client's");
    assert_eq!(
        source.copies(),
        vec![(source.id, stable)],
        "the first call returns something current rather than something empty"
    );
}

#[test]
fn stabilizing_twice_returns_the_same_texture_rather_than_allocating_again() {
    let (mut ledger, source, stable) = stabilized();

    let again = ledger
        .stabilize(TextureRef::new(surface(1), frame(1)), frame(1))
        .expect("the surface is still there")
        .id;

    assert_eq!(again, stable);
    assert_eq!(
        source.copies().len(),
        1,
        "an undamaged surface costs nothing, which is what makes an idle window free"
    );
}

#[test]
fn a_stabilised_texture_keeps_its_identity_as_the_client_cycles_its_buffers() {
    let (mut ledger, source, stable) = stabilized();

    for rotation in 2..=4 {
        let next = source.rotated(rotation);
        assert_eq!(
            ledger.install(surface(1), next, description(64, 32)),
            Released {
                imported: Some(source.rotated(rotation - 1)),
                stable: None,
            },
            "surviving the rotation is the whole reason to have asked for a copy"
        );
        ledger.refresh_copies();
    }

    let after = ledger
        .stabilize(TextureRef::new(surface(1), frame(1)), frame(1))
        .expect("the surface is still there")
        .id;

    assert_eq!(after, stable);
    assert_eq!(
        source.copies(),
        vec![(1, stable), (2, stable), (3, stable), (4, stable)],
        "every buffer the client committed was copied into the one stable texture"
    );
}

#[test]
fn refreshing_twice_without_damage_copies_once() {
    let (mut ledger, source, _) = stabilized();
    ledger.install(surface(1), source.rotated(2), description(64, 32));

    ledger.refresh_copies();
    ledger.refresh_copies();

    assert_eq!(
        source.copies().len(),
        2,
        "one for the stabilise, one for the damage"
    );
}

#[cfg(windows)]
#[test]
fn refreshing_pixels_in_place_updates_the_commit_and_the_stable_copy() {
    let (mut ledger, source, stable) = stabilized();
    let id = surface(1);
    let size = description(64, 32);
    let (_, before) = ledger.source(id).expect("the initial upload is installed");

    assert!(!ledger.update_pixels(id, description(32, 64), |_| panic!(
        "the texture has a different size"
    )));
    assert!(!ledger.update_pixels(id, size, |_| false));
    assert_eq!(ledger.source(id).map(|(_, commit)| commit), Some(before));

    assert!(ledger.update_pixels(id, size, |texture| texture.id == source.id));
    assert!(ledger.source(id).is_some_and(|(_, commit)| commit > before));
    ledger.refresh_copies();
    ledger.refresh_copies();
    assert_eq!(
        source.copies(),
        vec![(source.id, stable), (source.id, stable)]
    );
}

#[test]
fn a_surface_nobody_stabilised_is_not_copied() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::new(1);
    ledger.install(surface(1), source.clone(), description(64, 32));

    ledger.refresh_copies();

    assert!(
        source.copies().is_empty(),
        "the zero-copy default is what the copy is opted out of"
    );
}

/// The texture that a consumer draws, by its number.
fn drawn(ledger: &TextureLedger<CountingTexture>) -> u32 {
    ledger
        .lookup(TextureRef::new(surface(1), frame(1)), frame(1))
        .expect("the surface has a texture")
        .id
}

#[test]
fn a_remote_buffer_is_drawn_from_a_copy_made_once_for_each_commit() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::remote(1);
    ledger.install(surface(1), source.clone(), description(64, 32));
    ledger.refresh_copies();
    ledger.refresh_copies();
    let copy = drawn(&ledger);
    assert_ne!(copy, source.id, "nothing samples the client's buffer");
    assert_eq!(
        source.copies(),
        vec![(1, copy)],
        "an idle window crosses the bus once"
    );

    ledger.install(surface(1), source.rotated(2), description(64, 32));
    ledger.refresh_copies();
    assert_eq!(drawn(&ledger), copy, "the copy outlives the rotation");
    assert_eq!(source.copies(), vec![(1, copy), (2, copy)]);
}

#[test]
fn a_remote_buffer_of_another_size_gets_another_copy() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::remote(1);
    ledger.install(surface(1), source.clone(), description(64, 32));
    ledger.refresh_copies();
    let first = drawn(&ledger);

    let released = ledger.install(surface(1), source.rotated(2), description(128, 64));
    assert_eq!(released.stable.map(|texture| texture.id), Some(first));
    ledger.refresh_copies();
    let second = drawn(&ledger);
    assert!(second != first && second != 2, "a new copy took its place");
}

#[test]
fn a_remote_buffer_that_cannot_be_copied_is_drawn_itself() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::remote(1);
    ledger.install(surface(1), source.clone(), description(64, 32));
    ledger.refresh_copies();
    source.refuse();
    ledger.install(surface(1), source.rotated(2), description(64, 32));
    ledger.refresh_copies();
    assert_eq!(drawn(&ledger), 2, "slow and current, not fast and stale");
}

#[test]
fn a_client_that_moves_to_the_local_gpu_is_drawn_without_copies() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::remote(1);
    ledger.install(surface(1), source.clone(), description(64, 32));
    ledger.refresh_copies();
    let local = CountingTexture {
        remote: false,
        ..source.rotated(2)
    };
    ledger.install(surface(1), local, description(64, 32));
    ledger.refresh_copies();
    assert_eq!(drawn(&ledger), 2);
    assert_eq!(
        source.copies().len(),
        1,
        "only the remote buffer was copied"
    );
}

#[test]
fn a_resize_releases_the_copy_because_a_texture_cannot_follow_one() {
    let (mut ledger, source, stable) = stabilized();

    assert_eq!(
        ledger.install(surface(1), source.rotated(2), description(128, 64)),
        Released {
            imported: Some(source.rotated(1)),
            stable: Some(source.rotated(stable)),
        },
        "a LÖVR texture's dimensions are fixed at creation, so the copy cannot be kept"
    );

    let after = ledger
        .stabilize(TextureRef::new(surface(1), frame(1)), frame(1))
        .expect("a copy of the new shape is allocated")
        .id;
    assert_ne!(after, stable);
}

#[test]
fn a_dead_surface_hands_back_its_copy_and_refuses_to_stabilise_again() {
    let (mut ledger, source, stable) = stabilized();

    assert_eq!(
        ledger.mark_dead(surface(1)),
        Released {
            imported: Some(source.rotated(1)),
            stable: Some(source.rotated(stable)),
        },
        "every method of a dead handle answers false before it could reach the copy, so keeping \
         it would only leak it"
    );
    assert_eq!(
        ledger.stabilize(TextureRef::new(surface(1), frame(1)), frame(1)),
        Err(TextureUnavailable::Dead)
    );

    ledger.refresh_copies();
    assert_eq!(source.copies().len(), 1, "a dead surface is not redrawn");
}

#[test]
fn a_barrier_names_every_live_texture_and_its_stabilised_copy() {
    let (mut ledger, source, stable) = stabilized();
    ledger.install(surface(2), source.rotated(2), description(64, 32));

    let mut named: Vec<u32> = ledger.textures().map(|texture| texture.id).collect();
    named.sort_unstable();

    assert_eq!(named, vec![1, 2, stable]);
}

#[test]
fn a_barrier_names_no_texture_of_a_dead_or_forgotten_surface() {
    let (mut ledger, source, _) = stabilized();
    ledger.install(surface(2), source.rotated(2), description(64, 32));
    ledger
        .stabilize(TextureRef::new(surface(2), frame(1)), frame(1))
        .expect("a live surface can be stabilised");

    ledger.mark_dead(surface(1));
    ledger.forget(surface(2));

    assert_eq!(
        ledger.textures().count(),
        0,
        "a texture already handed back must not be named in a barrier"
    );
}

#[test]
fn teardown_hands_back_every_texture_once() {
    let (mut ledger, source, stable) = stabilized();
    ledger.install(surface(2), source.rotated(2), description(64, 32));

    let mut taken: Vec<u32> = ledger
        .take_all()
        .into_iter()
        .map(|texture| texture.id)
        .collect();
    taken.sort_unstable();

    assert_eq!(taken, vec![1, 2, stable]);
    assert!(
        ledger.take_all().is_empty(),
        "a second teardown has nothing left to release"
    );
    assert_eq!(
        ledger.lookup(TextureRef::new(surface(1), frame(1)), frame(1)),
        Err(TextureUnavailable::Unknown)
    );
}

#[test]
fn forgetting_a_surface_hands_back_its_copy_too() {
    let (mut ledger, source, stable) = stabilized();

    assert_eq!(
        ledger.forget(surface(1)),
        Released {
            imported: Some(source.rotated(1)),
            stable: Some(source.rotated(stable)),
        }
    );
}

#[test]
fn stabilizing_through_a_handle_from_another_frame_is_refused() {
    let (mut ledger, _, _) = stabilized();

    assert_eq!(
        ledger.stabilize(TextureRef::new(surface(1), frame(1)), frame(2)),
        Err(TextureUnavailable::Stale {
            obtained: frame(1),
            current: frame(2),
        })
    );
}

#[test]
fn stabilizing_a_surface_that_has_committed_nothing_resolves_to_nothing() {
    let mut ledger: TextureLedger<CountingTexture> = TextureLedger::new();

    assert_eq!(
        ledger.stabilize(TextureRef::new(surface(1), frame(1)), frame(1)),
        Err(TextureUnavailable::Unknown)
    );
}

#[test]
fn a_device_that_refuses_the_copy_is_reported_rather_than_left_stale() {
    let mut ledger = TextureLedger::new();
    let source = CountingTexture::new(1);
    ledger.install(surface(1), source.clone(), description(64, 32));
    source.refuse();

    assert_eq!(
        ledger.stabilize(TextureRef::new(surface(1), frame(1)), frame(1)),
        Err(TextureUnavailable::CopyFailed),
        "a refused allocation is the device saying no, not a race with a client"
    );
}

#[test]
fn a_copy_that_is_refused_leaves_the_surface_damaged_so_the_next_frame_retries() {
    let (mut ledger, source, stable) = stabilized();
    ledger.install(surface(1), source.rotated(2), description(64, 32));
    source.refuse();

    ledger.refresh_copies();
    assert_eq!(source.copies(), vec![(1, stable)]);

    // The device recovers; the surface is still damaged, so the copy is made.
    source.shared.refuse.set(false);
    ledger.refresh_copies();
    assert_eq!(source.copies(), vec![(1, stable), (2, stable)]);
}
