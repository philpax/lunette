//! The captured keys that act on the whole host desktop.
//!
//! Volume, playback, brightness, radios, and the keys that open an application
//! belong to the desktop wherever the user types, so they go straight to the
//! host rather than through Lua to whatever has the keyboard.

use lunette_capture::{hid::VirtualKey, input_capture::KeyCode};

const DESKTOP_KEYS: &[VirtualKey] = &[
    VirtualKey::Mute,
    VirtualKey::VolumeDown,
    VirtualKey::VolumeUp,
    VirtualKey::MicMute,
    VirtualKey::BassBoost,
    VirtualKey::PlayPause,
    VirtualKey::Play,
    VirtualKey::PlayCd,
    VirtualKey::PauseCd,
    VirtualKey::StopCd,
    VirtualKey::NextSong,
    VirtualKey::PreviousSong,
    VirtualKey::Rewind,
    VirtualKey::FastForward,
    VirtualKey::Record,
    VirtualKey::CloseCd,
    VirtualKey::EjectCd,
    VirtualKey::EjectCloseCd,
    VirtualKey::BrightnessDown,
    VirtualKey::BrightnessUp,
    VirtualKey::BrightnessCycle,
    VirtualKey::BrightnessAuto,
    VirtualKey::DisplayOff,
    VirtualKey::SwitchVideoMode,
    VirtualKey::VideoNext,
    VirtualKey::VideoPrevious,
    VirtualKey::RotateDisplay,
    VirtualKey::KeyboardLightToggle,
    VirtualKey::KeyboardLightDown,
    VirtualKey::KeyboardLightUp,
    VirtualKey::Bluetooth,
    VirtualKey::Wlan,
    VirtualKey::Wwan,
    VirtualKey::Uwb,
    VirtualKey::RfKill,
    VirtualKey::Battery,
    VirtualKey::ScreenLock,
    VirtualKey::CycleWindows,
    VirtualKey::AllApplications,
    VirtualKey::Calculator,
    VirtualKey::Mail,
    VirtualKey::Email,
    VirtualKey::Www,
    VirtualKey::Computer,
    VirtualKey::File,
    VirtualKey::Documents,
    VirtualKey::Config,
    VirtualKey::Media,
    VirtualKey::Phone,
    VirtualKey::Camera,
    VirtualKey::Chat,
    VirtualKey::Program1,
    VirtualKey::Program2,
    VirtualKey::Program3,
    VirtualKey::Program4,
];

/// The host's name for a key that acts on the whole desktop, or `None` for a
/// key that goes to Lua.
pub(crate) fn desktop_key(key: KeyCode) -> Option<VirtualKey> {
    VirtualKey::from_evdev(key.get()).filter(|key| DESKTOP_KEYS.contains(key))
}
