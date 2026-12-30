//! Linux-only: checks [`VirtualKey`] codes against pinned xkeyboard-config data.
//!
//! Physical key names check evdev codes with the XKB offset of eight. Media and
//! launcher keys use keysyms because xkeyboard-config does not assign them
//! physical names. The checked-in keymap pins the data version across distributions.

#![cfg(target_os = "linux")]

use lunette_capture::hid::VirtualKey;
use xkbcommon::xkb;

use crate::Expected::{Kernel, Keysym, Name};

#[test]
fn every_key_is_named_by_the_evdev_keycodes_or_its_keysym() {
    let context = xkb::Context::new(xkb::CONTEXT_NO_DEFAULT_INCLUDES);
    let Some(keymap) = xkb::Keymap::new_from_string(
        &context,
        KEYMAP.to_owned(),
        xkb::KEYMAP_FORMAT_TEXT_V1,
        xkb::KEYMAP_COMPILE_NO_FLAGS,
    ) else {
        panic!("the pinned us keymap compiles");
    };

    let mut checked = Vec::new();
    let mut wrong = Vec::new();
    for (key, expected) in EXPECTED {
        checked.push(*key);
        let code = u32::from(key.evdev_code()) + XKB_OFFSET;
        let matches = match expected {
            Name(name) => keymap
                .key_by_name(*name)
                .is_some_and(|found| found.raw() == code),
            Keysym(symbol) => keymap
                .key_get_syms_by_level(xkb::Keycode::new(code), 0, 0)
                .iter()
                .any(|found| xkb::keysym_get_name(*found) == *symbol),
            Kernel(name) => KERNEL_KEYS
                .lines()
                .any(|line| line == format!("{name} {}", key.evdev_code())),
        };
        if !matches {
            wrong.push(format!("{key:?} is not {expected:?}"));
        }
    }

    assert!(wrong.is_empty(), "{wrong:#?}");
    assert_eq!(
        checked,
        VirtualKey::ALL,
        "every key is checked, in declaration order"
    );
}

/// The US layout compiled from xkeyboard-config 2.48 evdev rules.
const KEYMAP: &str = include_str!("fixtures/evdev-us.xkb");

/// The names and codes of the keys below 249 in Linux 7.0's
/// `input-event-codes.h`.
const KERNEL_KEYS: &str = include_str!("fixtures/linux-keys.txt");

/// XKB keycodes exceed evdev codes by eight.
const XKB_OFFSET: u32 = 8;

#[derive(Debug)]
enum Expected {
    Name(&'static str),

    Keysym(&'static str),

    Kernel(&'static str),
}

const EXPECTED: &[(VirtualKey, Expected)] = &[
    (VirtualKey::Escape, Name("ESC")),
    (VirtualKey::Digit1, Name("AE01")),
    (VirtualKey::Digit2, Name("AE02")),
    (VirtualKey::Digit3, Name("AE03")),
    (VirtualKey::Digit4, Name("AE04")),
    (VirtualKey::Digit5, Name("AE05")),
    (VirtualKey::Digit6, Name("AE06")),
    (VirtualKey::Digit7, Name("AE07")),
    (VirtualKey::Digit8, Name("AE08")),
    (VirtualKey::Digit9, Name("AE09")),
    (VirtualKey::Digit0, Name("AE10")),
    (VirtualKey::Minus, Name("AE11")),
    (VirtualKey::Equal, Name("AE12")),
    (VirtualKey::Backspace, Name("BKSP")),
    (VirtualKey::Tab, Name("TAB")),
    (VirtualKey::Q, Name("AD01")),
    (VirtualKey::W, Name("AD02")),
    (VirtualKey::E, Name("AD03")),
    (VirtualKey::R, Name("AD04")),
    (VirtualKey::T, Name("AD05")),
    (VirtualKey::Y, Name("AD06")),
    (VirtualKey::U, Name("AD07")),
    (VirtualKey::I, Name("AD08")),
    (VirtualKey::O, Name("AD09")),
    (VirtualKey::P, Name("AD10")),
    (VirtualKey::LeftBrace, Name("AD11")),
    (VirtualKey::RightBrace, Name("AD12")),
    (VirtualKey::Enter, Name("RTRN")),
    (VirtualKey::LeftCtrl, Name("LCTL")),
    (VirtualKey::A, Name("AC01")),
    (VirtualKey::S, Name("AC02")),
    (VirtualKey::D, Name("AC03")),
    (VirtualKey::F, Name("AC04")),
    (VirtualKey::G, Name("AC05")),
    (VirtualKey::H, Name("AC06")),
    (VirtualKey::J, Name("AC07")),
    (VirtualKey::K, Name("AC08")),
    (VirtualKey::L, Name("AC09")),
    (VirtualKey::Semicolon, Name("AC10")),
    (VirtualKey::Apostrophe, Name("AC11")),
    (VirtualKey::Grave, Name("TLDE")),
    (VirtualKey::LeftShift, Name("LFSH")),
    (VirtualKey::Backslash, Name("BKSL")),
    (VirtualKey::Z, Name("AB01")),
    (VirtualKey::X, Name("AB02")),
    (VirtualKey::C, Name("AB03")),
    (VirtualKey::V, Name("AB04")),
    (VirtualKey::B, Name("AB05")),
    (VirtualKey::N, Name("AB06")),
    (VirtualKey::M, Name("AB07")),
    (VirtualKey::Comma, Name("AB08")),
    (VirtualKey::Dot, Name("AB09")),
    (VirtualKey::Slash, Name("AB10")),
    (VirtualKey::RightShift, Name("RTSH")),
    (VirtualKey::KeypadAsterisk, Name("KPMU")),
    (VirtualKey::LeftAlt, Name("LALT")),
    (VirtualKey::Space, Name("SPCE")),
    (VirtualKey::CapsLock, Name("CAPS")),
    (VirtualKey::F1, Name("FK01")),
    (VirtualKey::F2, Name("FK02")),
    (VirtualKey::F3, Name("FK03")),
    (VirtualKey::F4, Name("FK04")),
    (VirtualKey::F5, Name("FK05")),
    (VirtualKey::F6, Name("FK06")),
    (VirtualKey::F7, Name("FK07")),
    (VirtualKey::F8, Name("FK08")),
    (VirtualKey::F9, Name("FK09")),
    (VirtualKey::F10, Name("FK10")),
    (VirtualKey::NumLock, Name("NMLK")),
    (VirtualKey::ScrollLock, Name("SCLK")),
    (VirtualKey::Keypad7, Name("KP7")),
    (VirtualKey::Keypad8, Name("KP8")),
    (VirtualKey::Keypad9, Name("KP9")),
    (VirtualKey::KeypadMinus, Name("KPSU")),
    (VirtualKey::Keypad4, Name("KP4")),
    (VirtualKey::Keypad5, Name("KP5")),
    (VirtualKey::Keypad6, Name("KP6")),
    (VirtualKey::KeypadPlus, Name("KPAD")),
    (VirtualKey::Keypad1, Name("KP1")),
    (VirtualKey::Keypad2, Name("KP2")),
    (VirtualKey::Keypad3, Name("KP3")),
    (VirtualKey::Keypad0, Name("KP0")),
    (VirtualKey::KeypadDot, Name("KPDL")),
    (VirtualKey::ZenkakuHankaku, Name("ZEHA")),
    (VirtualKey::IntlBackslash, Name("LSGT")),
    (VirtualKey::F11, Name("FK11")),
    (VirtualKey::F12, Name("FK12")),
    (VirtualKey::IntlRo, Name("AB11")),
    (VirtualKey::Katakana, Name("KATA")),
    (VirtualKey::Hiragana, Name("HIRA")),
    (VirtualKey::Henkan, Name("HENK")),
    (VirtualKey::KatakanaHiragana, Name("HKTG")),
    (VirtualKey::Muhenkan, Name("MUHE")),
    (VirtualKey::KeypadJpComma, Name("JPCM")),
    (VirtualKey::KeypadEnter, Name("KPEN")),
    (VirtualKey::RightCtrl, Name("RCTL")),
    (VirtualKey::KeypadSlash, Name("KPDV")),
    (VirtualKey::SysRq, Name("PRSC")),
    (VirtualKey::RightAlt, Name("RALT")),
    (VirtualKey::LineFeed, Kernel("KEY_LINEFEED")),
    (VirtualKey::Home, Name("HOME")),
    (VirtualKey::Up, Name("UP")),
    (VirtualKey::PageUp, Name("PGUP")),
    (VirtualKey::Left, Name("LEFT")),
    (VirtualKey::Right, Name("RGHT")),
    (VirtualKey::End, Name("END")),
    (VirtualKey::Down, Name("DOWN")),
    (VirtualKey::PageDown, Name("PGDN")),
    (VirtualKey::Insert, Name("INS")),
    (VirtualKey::Delete, Name("DELE")),
    (VirtualKey::Macro, Kernel("KEY_MACRO")),
    (VirtualKey::Mute, Name("MUTE")),
    (VirtualKey::VolumeDown, Name("VOL-")),
    (VirtualKey::VolumeUp, Name("VOL+")),
    (VirtualKey::Power, Name("POWR")),
    (VirtualKey::KeypadEqual, Name("KPEQ")),
    (VirtualKey::KeypadPlusMinus, Kernel("KEY_KPPLUSMINUS")),
    (VirtualKey::Pause, Name("PAUS")),
    (VirtualKey::Scale, Kernel("KEY_SCALE")),
    (VirtualKey::KeypadComma, Keysym("KP_Decimal")),
    (VirtualKey::Hangeul, Name("HNGL")),
    (VirtualKey::Hanja, Name("HJCV")),
    (VirtualKey::IntlYen, Name("AE13")),
    (VirtualKey::LeftMeta, Name("LWIN")),
    (VirtualKey::RightMeta, Name("RWIN")),
    (VirtualKey::Compose, Name("COMP")),
    (VirtualKey::Stop, Name("STOP")),
    (VirtualKey::Again, Name("AGAI")),
    (VirtualKey::Props, Kernel("KEY_PROPS")),
    (VirtualKey::Undo, Name("UNDO")),
    (VirtualKey::Front, Kernel("KEY_FRONT")),
    (VirtualKey::Copy, Name("COPY")),
    (VirtualKey::Open, Kernel("KEY_OPEN")),
    (VirtualKey::Paste, Name("PAST")),
    (VirtualKey::Find, Name("FIND")),
    (VirtualKey::Cut, Name("CUT")),
    (VirtualKey::Help, Name("HELP")),
    (VirtualKey::Menu, Keysym("XF86MenuKB")),
    (VirtualKey::Calculator, Keysym("XF86Calculator")),
    (VirtualKey::Setup, Kernel("KEY_SETUP")),
    (VirtualKey::Sleep, Keysym("XF86Sleep")),
    (VirtualKey::WakeUp, Kernel("KEY_WAKEUP")),
    (VirtualKey::File, Kernel("KEY_FILE")),
    (VirtualKey::SendFile, Kernel("KEY_SENDFILE")),
    (VirtualKey::DeleteFile, Kernel("KEY_DELETEFILE")),
    (VirtualKey::Transfer, Kernel("KEY_XFER")),
    (VirtualKey::Program1, Kernel("KEY_PROG1")),
    (VirtualKey::Program2, Kernel("KEY_PROG2")),
    (VirtualKey::Www, Kernel("KEY_WWW")),
    (VirtualKey::MsDos, Kernel("KEY_MSDOS")),
    (VirtualKey::ScreenLock, Kernel("KEY_COFFEE")),
    (VirtualKey::RotateDisplay, Kernel("KEY_ROTATE_DISPLAY")),
    (VirtualKey::CycleWindows, Kernel("KEY_CYCLEWINDOWS")),
    (VirtualKey::Mail, Keysym("XF86Mail")),
    (VirtualKey::Bookmarks, Keysym("XF86Favorites")),
    (VirtualKey::Computer, Keysym("XF86MyComputer")),
    (VirtualKey::Back, Keysym("XF86Back")),
    (VirtualKey::Forward, Keysym("XF86Forward")),
    (VirtualKey::CloseCd, Kernel("KEY_CLOSECD")),
    (VirtualKey::EjectCd, Kernel("KEY_EJECTCD")),
    (VirtualKey::EjectCloseCd, Kernel("KEY_EJECTCLOSECD")),
    (VirtualKey::NextSong, Keysym("XF86AudioNext")),
    (VirtualKey::PlayPause, Keysym("XF86AudioPlay")),
    (VirtualKey::PreviousSong, Keysym("XF86AudioPrev")),
    (VirtualKey::StopCd, Keysym("XF86AudioStop")),
    (VirtualKey::Record, Keysym("XF86AudioRecord")),
    (VirtualKey::Rewind, Keysym("XF86AudioRewind")),
    (VirtualKey::Phone, Kernel("KEY_PHONE")),
    (VirtualKey::Iso, Kernel("KEY_ISO")),
    (VirtualKey::Config, Kernel("KEY_CONFIG")),
    (VirtualKey::HomePage, Keysym("XF86HomePage")),
    (VirtualKey::Refresh, Keysym("XF86Reload")),
    (VirtualKey::Exit, Kernel("KEY_EXIT")),
    (VirtualKey::Move, Kernel("KEY_MOVE")),
    (VirtualKey::Edit, Kernel("KEY_EDIT")),
    (VirtualKey::ScrollUp, Keysym("XF86ScrollUp")),
    (VirtualKey::ScrollDown, Keysym("XF86ScrollDown")),
    (VirtualKey::KeypadLeftParen, Kernel("KEY_KPLEFTPAREN")),
    (VirtualKey::KeypadRightParen, Kernel("KEY_KPRIGHTPAREN")),
    (VirtualKey::New, Kernel("KEY_NEW")),
    (VirtualKey::Redo, Kernel("KEY_REDO")),
    (VirtualKey::F13, Name("FK13")),
    (VirtualKey::F14, Name("FK14")),
    (VirtualKey::F15, Name("FK15")),
    (VirtualKey::F16, Name("FK16")),
    (VirtualKey::F17, Name("FK17")),
    (VirtualKey::F18, Name("FK18")),
    (VirtualKey::F19, Name("FK19")),
    (VirtualKey::F20, Name("FK20")),
    (VirtualKey::F21, Name("FK21")),
    (VirtualKey::F22, Name("FK22")),
    (VirtualKey::F23, Name("FK23")),
    (VirtualKey::F24, Name("FK24")),
    (VirtualKey::PlayCd, Kernel("KEY_PLAYCD")),
    (VirtualKey::PauseCd, Kernel("KEY_PAUSECD")),
    (VirtualKey::Program3, Kernel("KEY_PROG3")),
    (VirtualKey::Program4, Kernel("KEY_PROG4")),
    (VirtualKey::AllApplications, Kernel("KEY_ALL_APPLICATIONS")),
    (VirtualKey::Suspend, Kernel("KEY_SUSPEND")),
    (VirtualKey::Close, Kernel("KEY_CLOSE")),
    (VirtualKey::Play, Kernel("KEY_PLAY")),
    (VirtualKey::FastForward, Kernel("KEY_FASTFORWARD")),
    (VirtualKey::BassBoost, Kernel("KEY_BASSBOOST")),
    (VirtualKey::Print, Kernel("KEY_PRINT")),
    (VirtualKey::Hp, Kernel("KEY_HP")),
    (VirtualKey::Camera, Kernel("KEY_CAMERA")),
    (VirtualKey::Sound, Kernel("KEY_SOUND")),
    (VirtualKey::Question, Kernel("KEY_QUESTION")),
    (VirtualKey::Email, Kernel("KEY_EMAIL")),
    (VirtualKey::Chat, Kernel("KEY_CHAT")),
    (VirtualKey::Search, Keysym("XF86Search")),
    (VirtualKey::Connect, Kernel("KEY_CONNECT")),
    (VirtualKey::Finance, Kernel("KEY_FINANCE")),
    (VirtualKey::Sport, Kernel("KEY_SPORT")),
    (VirtualKey::Shop, Kernel("KEY_SHOP")),
    (VirtualKey::AltErase, Kernel("KEY_ALTERASE")),
    (VirtualKey::Cancel, Kernel("KEY_CANCEL")),
    (VirtualKey::BrightnessDown, Keysym("XF86MonBrightnessDown")),
    (VirtualKey::BrightnessUp, Keysym("XF86MonBrightnessUp")),
    (VirtualKey::Media, Keysym("XF86AudioMedia")),
    (VirtualKey::SwitchVideoMode, Keysym("XF86Display")),
    (
        VirtualKey::KeyboardLightToggle,
        Kernel("KEY_KBDILLUMTOGGLE"),
    ),
    (VirtualKey::KeyboardLightDown, Kernel("KEY_KBDILLUMDOWN")),
    (VirtualKey::KeyboardLightUp, Kernel("KEY_KBDILLUMUP")),
    (VirtualKey::Send, Kernel("KEY_SEND")),
    (VirtualKey::Reply, Kernel("KEY_REPLY")),
    (VirtualKey::ForwardMail, Kernel("KEY_FORWARDMAIL")),
    (VirtualKey::Save, Kernel("KEY_SAVE")),
    (VirtualKey::Documents, Kernel("KEY_DOCUMENTS")),
    (VirtualKey::Battery, Kernel("KEY_BATTERY")),
    (VirtualKey::Bluetooth, Kernel("KEY_BLUETOOTH")),
    (VirtualKey::Wlan, Kernel("KEY_WLAN")),
    (VirtualKey::Uwb, Kernel("KEY_UWB")),
    (VirtualKey::VideoNext, Kernel("KEY_VIDEO_NEXT")),
    (VirtualKey::VideoPrevious, Kernel("KEY_VIDEO_PREV")),
    (VirtualKey::BrightnessCycle, Kernel("KEY_BRIGHTNESS_CYCLE")),
    (VirtualKey::BrightnessAuto, Kernel("KEY_BRIGHTNESS_AUTO")),
    (VirtualKey::DisplayOff, Kernel("KEY_DISPLAY_OFF")),
    (VirtualKey::Wwan, Kernel("KEY_WWAN")),
    (VirtualKey::RfKill, Kernel("KEY_RFKILL")),
    (VirtualKey::MicMute, Kernel("KEY_MICMUTE")),
];
