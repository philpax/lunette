//! Defines Lua key names for the evdev keycodes accepted by sinks.
//!
//! Named keys use [`VirtualKey`] for host sinks and window seats. Seats also accept raw keycodes.

use lunette_capture::hid::VirtualKey;
use lunette_luau::Type;
use lunette_protocol::KeyModifier;
use mlua::{FromLua, IntoLua, Lua, Value};

use crate::lua::declarations::{AliasSpec, Aliased, Typed};

/// Every key name and its evdev code, as `lunette.keyCodes()` answers it.
#[derive(Clone, Copy, Debug)]
pub struct KeyCodes;

impl IntoLua for KeyCodes {
    fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
        let codes = lua.create_table_with_capacity(0, VirtualKey::ALL.len())?;
        for key in VirtualKey::ALL {
            codes.set(key_name(*key), key.evdev_code())?;
        }
        Ok(Value::Table(codes))
    }
}

impl Typed for KeyCodes {
    fn luau() -> Type {
        Type::map(KeyName::luau(), Type::NUMBER)
    }
}

/// The name of one key, as a key of the table `lunette.keyCodes()` answers.
#[derive(Clone, Copy, Debug)]
pub struct KeyName;

impl Typed for KeyName {
    fn luau() -> Type {
        Type::Named("KeyName")
    }
}

impl Aliased for KeyName {
    const ALIAS: AliasSpec = AliasSpec {
        doc: "The name of a key `lunette.keyCodes()` answers with an evdev code for. Indexing the table with any other name is a type error.",
        name: Self::luau,
        definition: |_| Type::literals(&KEY_NAMES),
    };
}

/// One modifier a seat can hold, by its name in Lua.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ModifierName(pub KeyModifier);

impl FromLua for ModifierName {
    fn from_lua(value: Value, lua: &Lua) -> mlua::Result<Self> {
        let name = String::from_lua(value, lua)?;
        KeyModifier::from_name(&name).map(Self).ok_or_else(|| {
            mlua::Error::runtime(format!(
                "lunette: '{name}' is not a modifier; the modifiers are {}",
                KeyModifier::NAMES.join(", ")
            ))
        })
    }
}

impl IntoLua for ModifierName {
    fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
        self.0.as_str().into_lua(lua)
    }
}

impl Typed for ModifierName {
    fn luau() -> Type {
        Type::Named("ModifierName")
    }
}

impl Aliased for ModifierName {
    const ALIAS: AliasSpec = AliasSpec {
        doc: "The name of a modifier a seat can hold, as `lunette.modifierNames()` lists them. The runtime refuses anything else.",
        name: Self::luau,
        definition: |_| Type::literals(KeyModifier::NAMES),
    };
}

/// Every modifier a seat accepts, in the keymap's modifier order.
pub fn modifier_names() -> Vec<ModifierName> {
    KeyModifier::ALL.iter().copied().map(ModifierName).collect()
}

/// The modifiers a press toggles, which a keymap reports apart from depressed ones.
pub fn locking_modifier_names() -> Vec<ModifierName> {
    KeyModifier::ALL
        .iter()
        .copied()
        .filter(|modifier| modifier.is_lock())
        .map(ModifierName)
        .collect()
}

/// Every key name, in [`VirtualKey::ALL`]'s order.
static KEY_NAMES: [&str; VirtualKey::ALL.len()] = {
    let mut names = [""; VirtualKey::ALL.len()];
    let mut index = 0;
    while index < names.len() {
        names[index] = key_name(VirtualKey::ALL[index]);
        index += 1;
    }
    names
};

/// Names are explicit, so renaming a Rust variant does not change the Lua API.
const fn key_name(key: VirtualKey) -> &'static str {
    match key {
        VirtualKey::Escape => "escape",
        VirtualKey::Digit1 => "digit1",
        VirtualKey::Digit2 => "digit2",
        VirtualKey::Digit3 => "digit3",
        VirtualKey::Digit4 => "digit4",
        VirtualKey::Digit5 => "digit5",
        VirtualKey::Digit6 => "digit6",
        VirtualKey::Digit7 => "digit7",
        VirtualKey::Digit8 => "digit8",
        VirtualKey::Digit9 => "digit9",
        VirtualKey::Digit0 => "digit0",
        VirtualKey::Minus => "minus",
        VirtualKey::Equal => "equal",
        VirtualKey::Backspace => "backspace",
        VirtualKey::Tab => "tab",
        VirtualKey::Q => "q",
        VirtualKey::W => "w",
        VirtualKey::E => "e",
        VirtualKey::R => "r",
        VirtualKey::T => "t",
        VirtualKey::Y => "y",
        VirtualKey::U => "u",
        VirtualKey::I => "i",
        VirtualKey::O => "o",
        VirtualKey::P => "p",
        VirtualKey::LeftBrace => "leftBrace",
        VirtualKey::RightBrace => "rightBrace",
        VirtualKey::Enter => "enter",
        VirtualKey::LeftCtrl => "leftCtrl",
        VirtualKey::A => "a",
        VirtualKey::S => "s",
        VirtualKey::D => "d",
        VirtualKey::F => "f",
        VirtualKey::G => "g",
        VirtualKey::H => "h",
        VirtualKey::J => "j",
        VirtualKey::K => "k",
        VirtualKey::L => "l",
        VirtualKey::Semicolon => "semicolon",
        VirtualKey::Apostrophe => "apostrophe",
        VirtualKey::Grave => "grave",
        VirtualKey::LeftShift => "leftShift",
        VirtualKey::Backslash => "backslash",
        VirtualKey::Z => "z",
        VirtualKey::X => "x",
        VirtualKey::C => "c",
        VirtualKey::V => "v",
        VirtualKey::B => "b",
        VirtualKey::N => "n",
        VirtualKey::M => "m",
        VirtualKey::Comma => "comma",
        VirtualKey::Dot => "dot",
        VirtualKey::Slash => "slash",
        VirtualKey::RightShift => "rightShift",
        VirtualKey::KeypadAsterisk => "keypadAsterisk",
        VirtualKey::LeftAlt => "leftAlt",
        VirtualKey::Space => "space",
        VirtualKey::CapsLock => "capsLock",
        VirtualKey::F1 => "f1",
        VirtualKey::F2 => "f2",
        VirtualKey::F3 => "f3",
        VirtualKey::F4 => "f4",
        VirtualKey::F5 => "f5",
        VirtualKey::F6 => "f6",
        VirtualKey::F7 => "f7",
        VirtualKey::F8 => "f8",
        VirtualKey::F9 => "f9",
        VirtualKey::F10 => "f10",
        VirtualKey::NumLock => "numLock",
        VirtualKey::ScrollLock => "scrollLock",
        VirtualKey::Keypad7 => "keypad7",
        VirtualKey::Keypad8 => "keypad8",
        VirtualKey::Keypad9 => "keypad9",
        VirtualKey::KeypadMinus => "keypadMinus",
        VirtualKey::Keypad4 => "keypad4",
        VirtualKey::Keypad5 => "keypad5",
        VirtualKey::Keypad6 => "keypad6",
        VirtualKey::KeypadPlus => "keypadPlus",
        VirtualKey::Keypad1 => "keypad1",
        VirtualKey::Keypad2 => "keypad2",
        VirtualKey::Keypad3 => "keypad3",
        VirtualKey::Keypad0 => "keypad0",
        VirtualKey::KeypadDot => "keypadDot",
        VirtualKey::ZenkakuHankaku => "zenkakuHankaku",
        VirtualKey::IntlBackslash => "intlBackslash",
        VirtualKey::F11 => "f11",
        VirtualKey::F12 => "f12",
        VirtualKey::IntlRo => "intlRo",
        VirtualKey::Katakana => "katakana",
        VirtualKey::Hiragana => "hiragana",
        VirtualKey::Henkan => "henkan",
        VirtualKey::KatakanaHiragana => "katakanaHiragana",
        VirtualKey::Muhenkan => "muhenkan",
        VirtualKey::KeypadJpComma => "keypadJpComma",
        VirtualKey::KeypadEnter => "keypadEnter",
        VirtualKey::RightCtrl => "rightCtrl",
        VirtualKey::KeypadSlash => "keypadSlash",
        VirtualKey::SysRq => "sysRq",
        VirtualKey::RightAlt => "rightAlt",
        VirtualKey::Home => "home",
        VirtualKey::Up => "up",
        VirtualKey::PageUp => "pageUp",
        VirtualKey::Left => "left",
        VirtualKey::Right => "right",
        VirtualKey::End => "end",
        VirtualKey::Down => "down",
        VirtualKey::PageDown => "pageDown",
        VirtualKey::Insert => "insert",
        VirtualKey::Delete => "delete",
        VirtualKey::Mute => "mute",
        VirtualKey::VolumeDown => "volumeDown",
        VirtualKey::VolumeUp => "volumeUp",
        VirtualKey::Power => "power",
        VirtualKey::KeypadEqual => "keypadEqual",
        VirtualKey::Pause => "pause",
        VirtualKey::KeypadComma => "keypadComma",
        VirtualKey::Hangeul => "hangeul",
        VirtualKey::Hanja => "hanja",
        VirtualKey::IntlYen => "intlYen",
        VirtualKey::LeftMeta => "leftMeta",
        VirtualKey::RightMeta => "rightMeta",
        VirtualKey::Compose => "compose",
        VirtualKey::Stop => "stop",
        VirtualKey::Again => "again",
        VirtualKey::Undo => "undo",
        VirtualKey::Copy => "copy",
        VirtualKey::Paste => "paste",
        VirtualKey::Find => "find",
        VirtualKey::Cut => "cut",
        VirtualKey::Help => "help",
        VirtualKey::Menu => "menu",
        VirtualKey::Calculator => "calculator",
        VirtualKey::Sleep => "sleep",
        VirtualKey::Mail => "mail",
        VirtualKey::Bookmarks => "bookmarks",
        VirtualKey::Computer => "computer",
        VirtualKey::Back => "back",
        VirtualKey::Forward => "forward",
        VirtualKey::NextSong => "nextSong",
        VirtualKey::PlayPause => "playPause",
        VirtualKey::PreviousSong => "previousSong",
        VirtualKey::StopCd => "stopCd",
        VirtualKey::Record => "record",
        VirtualKey::Rewind => "rewind",
        VirtualKey::HomePage => "homePage",
        VirtualKey::Refresh => "refresh",
        VirtualKey::ScrollUp => "scrollUp",
        VirtualKey::ScrollDown => "scrollDown",
        VirtualKey::F13 => "f13",
        VirtualKey::F14 => "f14",
        VirtualKey::F15 => "f15",
        VirtualKey::F16 => "f16",
        VirtualKey::F17 => "f17",
        VirtualKey::F18 => "f18",
        VirtualKey::F19 => "f19",
        VirtualKey::F20 => "f20",
        VirtualKey::F21 => "f21",
        VirtualKey::F22 => "f22",
        VirtualKey::F23 => "f23",
        VirtualKey::F24 => "f24",
        VirtualKey::Search => "search",
        VirtualKey::BrightnessDown => "brightnessDown",
        VirtualKey::BrightnessUp => "brightnessUp",
        VirtualKey::Media => "media",
        VirtualKey::SwitchVideoMode => "switchVideoMode",
        VirtualKey::LineFeed => "lineFeed",
        VirtualKey::Macro => "macro",
        VirtualKey::KeypadPlusMinus => "keypadPlusMinus",
        VirtualKey::Scale => "scale",
        VirtualKey::Props => "props",
        VirtualKey::Front => "front",
        VirtualKey::Open => "open",
        VirtualKey::Setup => "setup",
        VirtualKey::WakeUp => "wakeUp",
        VirtualKey::File => "file",
        VirtualKey::SendFile => "sendFile",
        VirtualKey::DeleteFile => "deleteFile",
        VirtualKey::Transfer => "transfer",
        VirtualKey::Program1 => "program1",
        VirtualKey::Program2 => "program2",
        VirtualKey::Www => "www",
        VirtualKey::MsDos => "msDos",
        VirtualKey::ScreenLock => "screenLock",
        VirtualKey::RotateDisplay => "rotateDisplay",
        VirtualKey::CycleWindows => "cycleWindows",
        VirtualKey::CloseCd => "closeCd",
        VirtualKey::EjectCd => "ejectCd",
        VirtualKey::EjectCloseCd => "ejectCloseCd",
        VirtualKey::Phone => "phone",
        VirtualKey::Iso => "iso",
        VirtualKey::Config => "config",
        VirtualKey::Exit => "exit",
        VirtualKey::Move => "move",
        VirtualKey::Edit => "edit",
        VirtualKey::KeypadLeftParen => "keypadLeftParen",
        VirtualKey::KeypadRightParen => "keypadRightParen",
        VirtualKey::New => "new",
        VirtualKey::Redo => "redo",
        VirtualKey::PlayCd => "playCd",
        VirtualKey::PauseCd => "pauseCd",
        VirtualKey::Program3 => "program3",
        VirtualKey::Program4 => "program4",
        VirtualKey::AllApplications => "allApplications",
        VirtualKey::Suspend => "suspend",
        VirtualKey::Close => "close",
        VirtualKey::Play => "play",
        VirtualKey::FastForward => "fastForward",
        VirtualKey::BassBoost => "bassBoost",
        VirtualKey::Print => "print",
        VirtualKey::Hp => "hp",
        VirtualKey::Camera => "camera",
        VirtualKey::Sound => "sound",
        VirtualKey::Question => "question",
        VirtualKey::Email => "email",
        VirtualKey::Chat => "chat",
        VirtualKey::Connect => "connect",
        VirtualKey::Finance => "finance",
        VirtualKey::Sport => "sport",
        VirtualKey::Shop => "shop",
        VirtualKey::AltErase => "altErase",
        VirtualKey::Cancel => "cancel",
        VirtualKey::KeyboardLightToggle => "keyboardLightToggle",
        VirtualKey::KeyboardLightDown => "keyboardLightDown",
        VirtualKey::KeyboardLightUp => "keyboardLightUp",
        VirtualKey::Send => "send",
        VirtualKey::Reply => "reply",
        VirtualKey::ForwardMail => "forwardMail",
        VirtualKey::Save => "save",
        VirtualKey::Documents => "documents",
        VirtualKey::Battery => "battery",
        VirtualKey::Bluetooth => "bluetooth",
        VirtualKey::Wlan => "wlan",
        VirtualKey::Uwb => "uwb",
        VirtualKey::VideoNext => "videoNext",
        VirtualKey::VideoPrevious => "videoPrevious",
        VirtualKey::BrightnessCycle => "brightnessCycle",
        VirtualKey::BrightnessAuto => "brightnessAuto",
        VirtualKey::DisplayOff => "displayOff",
        VirtualKey::Wwan => "wwan",
        VirtualKey::RfKill => "rfKill",
        VirtualKey::MicMute => "micMute",
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use super::*;

    #[test]
    fn a_name_answers_its_key_s_evdev_code() {
        let lua = Lua::new();
        let value = KeyCodes.into_lua(&lua).expect("the table builds");
        let codes = value.as_table().expect("the codes are a table");
        for (name, key) in [
            ("escape", VirtualKey::Escape),
            ("leftShift", VirtualKey::LeftShift),
            ("capsLock", VirtualKey::CapsLock),
            ("keypadEnter", VirtualKey::KeypadEnter),
            ("f12", VirtualKey::F12),
        ] {
            let code: u16 = codes.get(name).expect("the name is a key");
            assert_eq!(code, key.evdev_code(), "{name}");
        }
        assert_eq!(codes.pairs::<String, u16>().count(), VirtualKey::ALL.len());
    }

    #[test]
    fn the_locking_modifiers_are_the_keymap_locks() {
        let names: Vec<&str> = locking_modifier_names()
            .iter()
            .map(|modifier| modifier.0.as_str())
            .collect();
        assert_eq!(names, ["capsLock", "numLock"]);
    }
}
