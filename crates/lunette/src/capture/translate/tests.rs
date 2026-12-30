use pretty_assertions::assert_eq;

use super::*;

const A: KeyCode = KeyCode::new(30);
const ENTER: KeyCode = KeyCode::new(28);
const ISO_EXTRA: KeyCode = KeyCode::new(86);

/// A keymap stand-in: `a` types `a`, or `A` with Shift or Caps Lock, or `æ`
/// with AltGr; Enter types a carriage return; the ISO key types `<`.
fn text(key: KeyCode, modifiers: &ModifierState) -> Option<String> {
    let upper =
        modifiers.contains(&KeyModifier::Shift) != modifiers.contains(&KeyModifier::CapsLock);
    match key {
        A if modifiers.contains(&KeyModifier::Mod5) => Some("æ".to_owned()),
        A if upper => Some("A".to_owned()),
        A => Some("a".to_owned()),
        ENTER => Some("\r".to_owned()),
        ISO_EXTRA => Some("<".to_owned()),
        _ => None,
    }
}

fn press(keyboard: &mut CaptureKeyboard, key: KeyCode) -> Vec<CapturedInput> {
    keyboard.translate(
        CapturedEvent::Key {
            key,
            action: KeyAction::Press,
        },
        &text,
    )
}

fn release(keyboard: &mut CaptureKeyboard, key: KeyCode) -> Vec<CapturedInput> {
    keyboard.translate(
        CapturedEvent::Key {
            key,
            action: KeyAction::Release,
        },
        &text,
    )
}

fn typed(inputs: &[CapturedInput]) -> String {
    inputs
        .iter()
        .filter_map(|input| match input {
            CapturedInput::Text { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect()
}

#[test]
fn a_letter_reports_its_key_and_its_text() {
    let mut keyboard = CaptureKeyboard::default();

    assert_eq!(
        press(&mut keyboard, A),
        [
            CapturedInput::KeyPressed {
                key: "a".into(),
                scancode: scancode(A),
                repeat: false,
                modifiers: Modifiers::default(),
            },
            CapturedInput::Text {
                text: "a".to_owned(),
                code: u32::from('a'),
                modifiers: Modifiers::default(),
            },
        ]
    );
    assert_eq!(
        release(&mut keyboard, A),
        [CapturedInput::KeyReleased {
            key: "a".into(),
            scancode: scancode(A),
            modifiers: Modifiers::default(),
        }]
    );
}

#[test]
fn shift_and_caps_lock_select_the_level_and_appear_in_the_modifiers() {
    let mut keyboard = CaptureKeyboard::default();
    press(&mut keyboard, KeyCode::LEFT_SHIFT);
    let shifted = press(&mut keyboard, A);
    assert_eq!(typed(&shifted), "A");
    assert!(matches!(
        shifted[0],
        CapturedInput::KeyPressed {
            modifiers: Modifiers { shift: true, .. },
            ..
        }
    ));
    release(&mut keyboard, A);
    release(&mut keyboard, KeyCode::LEFT_SHIFT);

    press(&mut keyboard, KeyCode::CAPS_LOCK);
    release(&mut keyboard, KeyCode::CAPS_LOCK);
    assert_eq!(typed(&press(&mut keyboard, A)), "A");
}

#[test]
fn a_command_chord_types_nothing_but_altgr_types_its_level() {
    let mut keyboard = CaptureKeyboard::default();
    press(&mut keyboard, KeyCode::LEFT_CTRL);
    let chord = press(&mut keyboard, A);
    assert_eq!(typed(&chord), "");
    assert_eq!(chord.len(), 1, "the key itself is still reported");
    release(&mut keyboard, A);
    release(&mut keyboard, KeyCode::LEFT_CTRL);

    press(&mut keyboard, KeyCode::RIGHT_ALT);
    assert_eq!(typed(&press(&mut keyboard, A)), "æ");
}

#[test]
fn control_characters_are_not_text() {
    let mut keyboard = CaptureKeyboard::default();

    assert_eq!(typed(&press(&mut keyboard, ENTER)), "");
}

#[test]
fn a_key_lovr_does_not_name_reports_its_code_and_types() {
    let mut keyboard = CaptureKeyboard::default();

    assert_eq!(
        press(&mut keyboard, ISO_EXTRA),
        [
            CapturedInput::KeyPressed {
                key: "evdev:86".into(),
                scancode: scancode(ISO_EXTRA),
                repeat: false,
                modifiers: Modifiers::default(),
            },
            CapturedInput::Text {
                text: "<".to_owned(),
                code: u32::from('<'),
                modifiers: Modifiers::default(),
            }
        ]
    );
    assert_eq!(
        release(&mut keyboard, ISO_EXTRA),
        [CapturedInput::KeyReleased {
            key: "evdev:86".into(),
            scancode: scancode(ISO_EXTRA),
            modifiers: Modifiers::default(),
        }]
    );
}

#[test]
fn a_power_key_reaches_nothing() {
    const POWER: KeyCode = KeyCode::new(116);
    let mut keyboard = CaptureKeyboard::default();

    assert_eq!(press(&mut keyboard, POWER), []);
    assert_eq!(release(&mut keyboard, POWER), []);
}

#[test]
fn a_repeat_reports_a_repeated_press_and_types_again() {
    let mut keyboard = CaptureKeyboard::default();
    press(&mut keyboard, A);

    let repeated = keyboard.translate(
        CapturedEvent::Key {
            key: A,
            action: KeyAction::Repeat,
        },
        &text,
    );
    assert!(matches!(
        repeated[0],
        CapturedInput::KeyPressed { repeat: true, .. }
    ));
    assert_eq!(typed(&repeated), "a");
}

#[test]
fn motion_accumulates_into_a_position_and_buttons_take_lovr_numbers() {
    let mut keyboard = CaptureKeyboard::default();
    keyboard.translate(CapturedEvent::Motion { dx: 3.0, dy: 4.0 }, &text);

    assert_eq!(
        keyboard.translate(CapturedEvent::Motion { dx: -1.0, dy: 1.0 }, &text),
        [CapturedInput::MouseMoved {
            x: 2.0,
            y: 5.0,
            dx: -1.0,
            dy: 1.0,
        }]
    );
    for (button, number) in [
        (ButtonCode::LEFT, 1),
        (ButtonCode::RIGHT, 2),
        (ButtonCode::MIDDLE, 3),
        (ButtonCode::SIDE, 4),
        (ButtonCode::EXTRA, 5),
    ] {
        assert_eq!(
            keyboard.translate(
                CapturedEvent::Button {
                    button,
                    pressed: true,
                },
                &text
            ),
            [CapturedInput::MousePressed {
                x: 2.0,
                y: 5.0,
                button: number,
            }]
        );
    }
}

#[test]
fn the_lock_keys_start_as_the_source_found_them() {
    let mut keyboard = CaptureKeyboard::new(Locks {
        caps: true,
        num: false,
    });
    assert_eq!(typed(&press(&mut keyboard, A)), "A");
    assert!(keyboard.modifiers().caps_lock);

    release(&mut keyboard, A);
    press(&mut keyboard, KeyCode::CAPS_LOCK);
    assert_eq!(typed(&press(&mut keyboard, A)), "a");
}
