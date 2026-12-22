//! Commands from Windows monitor sinks, ordered with window commands.

use lunette_capture::{
    hid::{PanelPoint, RelativeMotion, WheelDelta},
    monitor::MonitorKey,
};
use lunette_compositor::protocol::{Command, Keycode, ModifierState, PointerButton, SeatId};

#[derive(Debug)]
pub(crate) enum WindowsCommand {
    Native(Command),
    Monitor {
        seat: SeatId,
        monitor: MonitorKey,
        input: MonitorInput,
    },
}

#[derive(Debug)]
pub(crate) enum MonitorInput {
    Point(PanelPoint),
    /// Raw relative motion for relative mouse mode.
    Relative(RelativeMotion),
    Button(PointerButton, bool),
    Leave,
    Wheel(WheelDelta),
    Key(Keycode, bool),
    Modifiers(ModifierState),
    Text(String),
}
