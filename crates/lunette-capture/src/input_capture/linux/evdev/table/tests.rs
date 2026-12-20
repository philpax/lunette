use std::time::{Duration, Instant};

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    event::{ButtonCode, CapturedEvent, Held, KeyAction, KeyCode},
    linux::{
        clock::MonotonicTime,
        evdev::{
            device::DeviceInfo,
            fake::{
                BTN_LEFT, FakeDevice, KEY_A, KEY_RIGHTCTRL, dropped, keyboard, motion, mouse, name,
                opened, press,
            },
        },
    },
};

struct Harness {
    table: Table<FakeDevice>,
    reports: Vec<SourceReport>,
    clock: ClockReference,
}

impl Harness {
    fn new() -> Self {
        Self {
            table: Table::new(),
            reports: Vec::new(),
            clock: ClockReference::new(
                Instant::now(),
                MonotonicTime::new(Duration::from_secs(100)),
            ),
        }
    }

    /// A captured report of an event the fake stamped with nothing, which
    /// converts to the clock's instant.
    fn captured(&self, event: CapturedEvent) -> SourceReport {
        SourceReport::Captured(TimedEvent::new(event, self.clock.instant()))
    }

    fn observed(&self, event: CapturedEvent) -> SourceReport {
        SourceReport::Observed(TimedEvent::new(event, self.clock.instant()))
    }

    fn read(&mut self, key: DeviceKey) -> Read {
        self.table.read(key, &self.clock, &mut self.reports)
    }

    fn remove(&mut self, key: DeviceKey) -> Option<Removed<FakeDevice>> {
        self.table.remove(key, &self.clock, &mut self.reports)
    }

    fn plug(&mut self, node: &str, info: &DeviceInfo) -> (DeviceKey, FakeDevice) {
        let device = FakeDevice::default();
        let key = self.table.insert(name(node), opened(&device, info));
        (key, device)
    }

    fn input(&mut self, key: DeviceKey, device: &FakeDevice, events: &[RawEvent]) -> Read {
        device.emit(events);
        self.read(key)
    }

    fn reports(&mut self) -> Vec<SourceReport> {
        std::mem::take(&mut self.reports)
    }
}

fn key(code: u16, action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    }
}

const LEFT: CapturedEvent = CapturedEvent::Button {
    button: ButtonCode::LEFT,
    pressed: true,
};

#[test]
fn a_grab_takes_every_device_and_tags_their_events_captured() {
    let mut harness = Harness::new();
    let (keyboard_key, keyboard) = harness.plug("event3", &keyboard());
    let (mouse_key, mouse) = harness.plug("event7", &mouse());

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(keyboard.grabbed() && mouse.grabbed());

    harness.input(keyboard_key, &keyboard, &press(KEY_A, true));
    harness.input(mouse_key, &mouse, &motion(4));
    assert_eq!(
        harness.reports(),
        [
            harness.captured(key(KEY_A, KeyAction::Press)),
            harness.captured(CapturedEvent::Motion { dx: 4.0, dy: 0.0 }),
        ]
    );
}

#[test]
fn input_while_capture_is_inactive_is_observed() {
    let mut harness = Harness::new();
    let (mouse_key, mouse) = harness.plug("event7", &mouse());
    harness.input(mouse_key, &mouse, &press(BTN_LEFT, true));
    assert_eq!(harness.reports(), [harness.observed(LEFT)]);
}

#[test]
fn a_device_another_process_grabs_is_left_to_it() {
    let mut harness = Harness::new();
    let (physical_key, physical) = harness.plug("event3", &keyboard());
    physical.state().busy = true;
    let (remapped_key, remapped) = harness.plug("event20", &keyboard());

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(remapped.grabbed());
    assert!(!physical.grabbed());

    // The remapper reads the physical keyboard and types on its own device.
    harness.input(remapped_key, &remapped, &press(KEY_A, true));
    assert_eq!(
        harness.reports(),
        [harness.captured(key(KEY_A, KeyAction::Press))]
    );
    assert_eq!(harness.read(physical_key), Read::Done);
    assert_eq!(harness.reports(), []);
}

#[test]
fn a_busy_device_that_starts_delivering_joins_active_capture() {
    let mut harness = Harness::new();
    let (_, keyboard_device) = harness.plug("event3", &keyboard());
    let (physical_key, physical) = harness.plug("event4", &keyboard());
    physical.state().busy = true;
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(keyboard_device.grabbed());

    // The other process let go, so its events reach every reader again.
    physical.state().busy = false;
    harness.input(physical_key, &physical, &press(KEY_A, true));
    assert!(!physical.grabbed(), "a key is still held");
    harness.input(physical_key, &physical, &press(KEY_A, false));
    assert!(physical.grabbed());
    assert_eq!(
        harness.reports(),
        [
            harness.observed(key(KEY_A, KeyAction::Press)),
            harness.observed(key(KEY_A, KeyAction::Release)),
        ]
    );
}

#[test]
fn a_grab_fails_when_every_device_is_busy_or_none_is_connected() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.table.grab().err().map(|error| error.kind().clone()),
        Some(SourceErrorKind::NoDevice)
    );

    let (_, keyboard) = harness.plug("event3", &keyboard());
    keyboard.state().busy = true;
    assert_eq!(
        harness.table.grab().err().map(|error| error.kind().clone()),
        Some(SourceErrorKind::Busy)
    );
    assert!(!keyboard.grabbed());
}

#[test]
fn a_device_that_fails_to_grab_leaves_the_others_grabbed() {
    let mut harness = Harness::new();
    let (_, broken) = harness.plug("event3", &keyboard());
    broken.state().broken = true;
    let (_, mouse) = harness.plug("event4", &mouse());

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(mouse.grabbed());

    harness.table.release();
    mouse.state().broken = true;
    let error = harness.table.grab().err();
    assert_eq!(
        error.as_ref().map(|error| error.kind().clone()),
        Some(SourceErrorKind::Device {
            device: "keyboard".to_owned()
        })
    );
    assert!(
        error.as_ref().and_then(std::error::Error::source).is_some(),
        "the device's failure is the error's source"
    );
}

#[test]
fn a_held_key_grabs_nothing_and_answers_what_is_held() {
    let mut harness = Harness::new();
    let (_, keyboard) = harness.plug("event3", &keyboard());
    let (_, mouse) = harness.plug("event4", &mouse());
    keyboard.state().held.set(KEY_A, true);
    mouse.state().held.set(BTN_LEFT, true);

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Held(vec![
            Held::Key(KeyCode::new(KEY_A)),
            Held::Button(ButtonCode::LEFT),
        ]))
    );
    assert_eq!(keyboard.state().grabs, 0, "a retry withholds nothing");
    assert_eq!(mouse.state().grabs, 0);
    mouse.state().held.set(BTN_LEFT, false);

    keyboard.state().held.set(KEY_A, false);
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(keyboard.grabbed() && mouse.grabbed());
}

#[test]
fn a_resting_finger_on_a_touch_mouse_does_not_hold_up_the_grab() {
    let mut harness = Harness::new();
    let (_, mouse) = harness.plug("event4", &mouse());
    // `BTN_TOOL_FINGER` and `BTN_TOUCH`.
    mouse.state().held = KeyBits::from_codes([0x145, 0x14a]);

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(mouse.grabbed());
}

#[test]
fn a_press_that_races_the_grab_releases_every_device_and_names_it() {
    let mut harness = Harness::new();
    let (_, keyboard) = harness.plug("event3", &keyboard());
    let (_, mouse) = harness.plug("event4", &mouse());
    keyboard.state().press_on_grab = Some(KEY_RIGHTCTRL);

    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Held(vec![Held::Key(KeyCode::RIGHT_CTRL)]))
    );
    assert!(!keyboard.grabbed() && !mouse.grabbed());
}

#[test]
fn a_release_returns_every_device_and_repeats_harmlessly() {
    let mut harness = Harness::new();
    let (keyboard_key, keyboard) = harness.plug("event3", &keyboard());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    harness.table.release();
    harness.table.release();
    assert!(!keyboard.grabbed());
    harness.input(keyboard_key, &keyboard, &press(KEY_RIGHTCTRL, true));
    assert_eq!(
        harness.reports(),
        [harness.observed(key(KEY_RIGHTCTRL, KeyAction::Press))]
    );
}

#[test]
fn a_device_that_will_not_let_go_is_taken_out_to_be_opened_again() {
    let mut harness = Harness::new();
    let (keyboard_key, keyboard) = harness.plug("event3", &keyboard());
    let (_, mouse) = harness.plug("event4", &mouse());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    keyboard.state().stuck = true;

    harness.table.release();
    assert!(!mouse.grabbed());
    assert!(keyboard.grabbed(), "the release failed");
    assert!(harness.table.needs_reopen());

    let reopened = harness
        .table
        .take_reopens(&harness.clock, &mut harness.reports);
    assert_eq!(
        reopened.iter().map(|(key, _)| *key).collect::<Vec<_>>(),
        [keyboard_key]
    );
    drop(reopened);
    assert!(!keyboard.grabbed(), "closing the device dropped its grab");
    assert_eq!(keyboard.state().closed_grabbed, 1);
    assert!(!harness.table.needs_reopen());
    assert!(!harness.table.contains(&name("event3")));
}

#[test]
fn closing_the_table_drops_a_device_that_will_not_let_go() {
    let mut harness = Harness::new();
    let (_, keyboard) = harness.plug("event3", &keyboard());
    let (_, mouse) = harness.plug("event4", &mouse());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    keyboard.state().stuck = true;

    harness
        .table
        .close(SourceError::new(SourceErrorKind::Stopped));
    assert!(!mouse.grabbed());
    assert!(
        !keyboard.grabbed(),
        "no thread is left to open the device again, so closing it drops the grab"
    );
    assert_eq!(keyboard.state().closed_grabbed, 1);
    assert!(!harness.table.needs_reopen());
    assert!(!harness.table.contains(&name("event3")));
    assert!(
        harness.table.contains(&name("event4")),
        "a device that let go stays"
    );
}

#[test]
fn a_device_arriving_during_capture_is_grabbed_on_arrival() {
    let mut harness = Harness::new();
    let (_, before) = harness.plug("event3", &keyboard());
    let (_, inactive) = harness.plug("event5", &mouse());
    assert!(!inactive.grabbed());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(before.grabbed());

    let (arrived_key, arrived) = harness.plug("event9", &mouse());
    assert!(arrived.grabbed());
    harness.input(arrived_key, &arrived, &motion(2));
    assert_eq!(
        harness.reports(),
        [harness.captured(CapturedEvent::Motion { dx: 2.0, dy: 0.0 })]
    );
}

#[test]
fn a_device_arriving_with_a_key_held_joins_capture_after_its_release() {
    let mut harness = Harness::new();
    harness.plug("event3", &keyboard());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    let device = FakeDevice::default();
    device.state().held.set(KEY_A, true);
    let arrived_key = harness
        .table
        .insert(name("event9"), opened(&device, &keyboard()));
    assert!(!device.grabbed());

    harness.input(arrived_key, &device, &press(KEY_A, false));
    assert!(device.grabbed());
    assert_eq!(
        harness.reports(),
        [harness.observed(key(KEY_A, KeyAction::Release))]
    );
}

#[test]
fn an_unplugged_device_releases_what_it_held_and_capture_stays_active() {
    let mut harness = Harness::new();
    let (unplugged_key, unplugged) = harness.plug("event3", &keyboard());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    harness.input(unplugged_key, &unplugged, &press(KEY_A, true));
    harness.reports();

    unplugged.state().gone = true;
    assert_eq!(harness.read(unplugged_key), Read::Gone);
    let removed = harness.remove(unplugged_key);
    assert_eq!(removed.map(|removed| removed.node), Some(name("event3")));
    assert_eq!(
        harness.reports(),
        [harness.captured(key(KEY_A, KeyAction::Release))]
    );

    // A replugged keyboard is grabbed on arrival.
    let (_, replugged) = harness.plug("event3", &keyboard());
    assert!(replugged.grabbed());
}

#[test]
fn a_removed_node_is_found_by_its_name() {
    let mut harness = Harness::new();
    let (key, _) = harness.plug("event3", &keyboard());
    assert!(harness.table.contains(&name("event3")));
    let removed = harness
        .table
        .remove_node(&name("event3"), &harness.clock, &mut harness.reports);
    assert_eq!(removed.map(|(removed, _)| removed), Some(key));
    assert!(!harness.table.contains(&name("event3")));
    assert!(
        harness
            .table
            .remove_node(&name("event3"), &harness.clock, &mut harness.reports)
            .is_none()
    );
}

#[test]
fn pruning_removes_only_devices_that_are_gone() {
    let mut harness = Harness::new();
    let (gone_key, gone) = harness.plug("event3", &keyboard());
    let (_, present) = harness.plug("event4", &mouse());
    gone.state().gone = true;
    let pruned: Vec<DeviceKey> = harness
        .table
        .prune(&harness.clock, &mut harness.reports)
        .into_iter()
        .map(|(key, _)| key)
        .collect();
    assert_eq!(pruned, [gone_key]);
    assert!(harness.table.contains(&name("event4")));
    drop(present);
}

#[test]
fn a_dropped_buffer_resynchronises_from_the_device() {
    let mut harness = Harness::new();
    let (keyboard_key, keyboard) = harness.plug("event3", &keyboard());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    harness.input(keyboard_key, &keyboard, &press(KEY_A, true));
    harness.reports();

    // The release and a new press were lost with the buffer.
    keyboard.state().held = KeyBits::from_codes([KEY_RIGHTCTRL]);
    harness.input(
        keyboard_key,
        &keyboard,
        &[dropped(), press(KEY_A, false)[1]],
    );
    assert_eq!(
        harness.reports(),
        [
            harness.captured(key(KEY_A, KeyAction::Release)),
            harness.captured(key(KEY_RIGHTCTRL, KeyAction::Press)),
        ]
    );
}

#[test]
fn a_closed_table_refuses_to_grab() {
    let mut harness = Harness::new();
    let (_, keyboard) = harness.plug("event3", &keyboard());
    assert_eq!(
        harness.table.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    harness
        .table
        .close(SourceError::new(SourceErrorKind::Stopped));
    assert!(!keyboard.grabbed());
    assert_eq!(
        harness.table.grab().err().map(|error| error.kind().clone()),
        Some(SourceErrorKind::Stopped)
    );
}
