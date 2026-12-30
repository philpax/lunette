//! The vocabulary shared by lunette's frame loop, its compositor, and its host
//! desktop integration.
//!
//! The crate holds plain types and the traits that separate one part of lunette
//! from another. It opens no connection, starts no thread, and links no graphics
//! library. A crate that implements or consumes one of these seams depends on
//! this crate rather than on the crate at the other side of it.

mod cursor;
#[cfg(target_os = "linux")]
mod import;
mod input;
mod keymap;
mod messages;
mod pixels;
mod process;
#[cfg(target_os = "linux")]
pub mod selection;

pub use crate::{
    cursor::{CursorImage, SeatCursor},
    input::{
        InputDomain, KeyModifier, Keycode, Keysym, PointerButton, SURFACE_UNITS_PER_DETENT,
        ScrollAxis, ScrollDelta,
    },
    keymap::{
        KeyboardConfig, KeymapConfig, KeymapDefaults, KeymapText, LayoutName, RepeatDelay,
        RepeatPolicy, RepeatRate,
    },
    messages::{
        ADOPTED_PROCESS_ID_MIN, ChildKind, ChildSurface, Command, ContentType, DEFAULT_OUTPUT,
        DEFAULT_SEAT, DragIcon, DragId, DragSnapshot, EnumSet, Event, FramePacing, FrameRate,
        Generation, ImageHandle, ImportedBuffer, ModifierState, OutputId, OutputMode, OutputScale,
        OutputSnapshot, PROCESS_ID_MAX, PixelPoint, PixelSize, ProcessId, ProcessSnapshot,
        RefreshRate, ResizeRequest, SeatId, SeatSnapshot, SinkId, Snapshot, SourceCrop, Stacking,
        SurfaceId, SurfaceOffset, ToplevelState, ToplevelStates, WindowId, WindowSnapshot,
    },
    pixels::{PixelBuffer, PixelFormat},
    process::{
        Argv, AudioAttributionReply, AudioAttributionRequest, AudioAttributionRequestId,
        AudioNodeSerial, Pid, PipeWireGeneration, ProcessInspector, ProcessInstance,
        ProcessObservation, ProcessObservationFailure, ProcessOutcome, ProcessSignal, SignalNumber,
        SpawnRequest, Stream,
    },
};
#[cfg(target_os = "linux")]
pub use crate::{
    import::{BufferImporter, DmabufSupport, ImportFailed, RenderNode, ShmLayout},
    messages::{ImportedImage, MemoryResidence},
};
