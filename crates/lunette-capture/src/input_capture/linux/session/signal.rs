//! Linux-only: the D-Bus signals that release capture, and the match rules
//! that subscribe to them.
//!
//! logind reports sleep on its manager object, and the lock request and the
//! session's activity on the session object, all on the system bus. The
//! freedesktop and GNOME screen savers report their activation on the session
//! bus, which covers a desktop whose locker does not set logind's lock hint.
//! Classification is pure, so each mapping is tested with messages built
//! offline.

use dbus::{
    Message, MessageType, Path,
    arg::{PropMap, prop_cast},
    message::MatchRule,
};

use crate::input_capture::state::HostReport;

/// logind's bus name.
pub(crate) const LOGIND: &str = "org.freedesktop.login1";
/// The path of logind's manager object.
pub(crate) const LOGIND_PATH: &str = "/org/freedesktop/login1";
pub(crate) const LOGIND_MANAGER: &str = "org.freedesktop.login1.Manager";
const LOGIND_SESSION: &str = "org.freedesktop.login1.Session";
const PROPERTIES: &str = "org.freedesktop.DBus.Properties";

/// The screen saver interfaces whose `ActiveChanged` signal reports a locked
/// or blanked screen, with what goes unwatched without each.
const SCREEN_SAVERS: [(&str, &str); 2] = [
    (
        "org.freedesktop.ScreenSaver",
        "the freedesktop screen saver's activation",
    ),
    (
        "org.gnome.ScreenSaver",
        "the GNOME screen saver's activation",
    ),
];

/// A match rule, and what the watcher misses without it.
#[derive(Debug)]
pub(crate) struct Subscription {
    pub(crate) rule: MatchRule<'static>,
    pub(crate) covers: &'static str,
}

/// The system-bus subscriptions: logind's sleep signal and, once the session
/// is resolved, its lock request and property changes.
pub(crate) fn system_subscriptions(session: Option<&Path<'static>>) -> Vec<Subscription> {
    let mut subscriptions = vec![Subscription {
        rule: MatchRule::new_signal(LOGIND_MANAGER, "PrepareForSleep")
            .with_sender(LOGIND)
            .with_path(LOGIND_PATH),
        covers: "logind's sleep signal",
    }];
    if let Some(session) = session {
        subscriptions.push(Subscription {
            rule: MatchRule::new_signal(LOGIND_SESSION, "Lock")
                .with_sender(LOGIND)
                .with_path(session.clone()),
            covers: "the session's lock request",
        });
        subscriptions.push(Subscription {
            rule: MatchRule::new_signal(PROPERTIES, "PropertiesChanged")
                .with_sender(LOGIND)
                .with_path(session.clone()),
            covers: "the session's activity and lock hint",
        });
    }
    subscriptions
}

/// The session-bus subscriptions: the activation of each screen saver.
///
/// They name no sender, because whichever process implements the interface
/// owns the name, and no path, because KDE Plasma emits on `/ScreenSaver` as
/// well as on the specified path.
pub(crate) fn session_bus_subscriptions() -> Vec<Subscription> {
    SCREEN_SAVERS
        .iter()
        .map(|&(interface, covers)| Subscription {
            rule: MatchRule::new_signal(interface, "ActiveChanged"),
            covers,
        })
        .collect()
}

/// The host report a signal carries, if any.
///
/// `session` is the path of the logind session the watcher follows, and
/// signals from other sessions are ignored. When one property change both
/// deactivates and locks the session, the deactivation is reported: either
/// releases capture, and the lost seat is the stronger condition.
pub(crate) fn classify(message: &Message, session: Option<&Path<'_>>) -> Option<HostReport> {
    if message.msg_type() != MessageType::Signal {
        return None;
    }
    let interface = message.interface()?;
    let member = message.member()?;
    match (&*interface, &*member) {
        (LOGIND_MANAGER, "PrepareForSleep") => message
            .read1::<bool>()
            .ok()?
            .then_some(HostReport::Sleeping),
        (LOGIND_SESSION, "Lock") => from_session(message, session).then_some(HostReport::Locked),
        (PROPERTIES, "PropertiesChanged") if from_session(message, session) => {
            session_change(message)
        }
        (interface, "ActiveChanged")
            if SCREEN_SAVERS
                .iter()
                .any(|&(screen_saver, _)| screen_saver == interface) =>
        {
            message.read1::<bool>().ok()?.then_some(HostReport::Locked)
        }
        _ => None,
    }
}

/// Whether the signal comes from the session object the watcher follows.
fn from_session(message: &Message, session: Option<&Path<'_>>) -> bool {
    match (message.path(), session) {
        (Some(path), Some(session)) => *path == **session,
        _ => false,
    }
}

/// The report a change of the session's properties carries.
fn session_change(message: &Message) -> Option<HostReport> {
    let (interface, changed): (&str, PropMap) = message.read2().ok()?;
    if interface != LOGIND_SESSION {
        return None;
    }
    if prop_cast::<bool>(&changed, "Active") == Some(&false) {
        Some(HostReport::SessionInactive)
    } else if prop_cast::<bool>(&changed, "LockedHint") == Some(&true) {
        Some(HostReport::Locked)
    } else {
        None
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "tests may use expect, and every message here is built from valid names"
)]
mod tests {
    use dbus::arg::{RefArg, Variant};
    use pretty_assertions::assert_eq;

    use super::*;

    const SESSION: &str = "/org/freedesktop/login1/session/_32";
    const OTHER_SESSION: &str = "/org/freedesktop/login1/session/_33";

    fn session() -> Path<'static> {
        Path::from(SESSION)
    }

    fn signal(path: &str, interface: &str, member: &str) -> Message {
        Message::new_signal(path, interface, member).expect("a valid signal")
    }

    fn prepare_for_sleep(starting: bool) -> Message {
        signal(LOGIND_PATH, LOGIND_MANAGER, "PrepareForSleep").append1(starting)
    }

    fn lock(path: &str) -> Message {
        signal(path, LOGIND_SESSION, "Lock")
    }

    fn properties_changed(
        path: &str,
        interface: &str,
        changed: &[(&str, Box<dyn RefArg>)],
    ) -> Message {
        let mut map = PropMap::new();
        for (name, value) in changed {
            map.insert((*name).to_owned(), Variant(value.box_clone()));
        }
        signal(path, PROPERTIES, "PropertiesChanged").append3(interface, map, Vec::<String>::new())
    }

    fn session_properties(changed: &[(&str, Box<dyn RefArg>)]) -> Message {
        properties_changed(SESSION, LOGIND_SESSION, changed)
    }

    fn active_changed(path: &str, interface: &str, active: bool) -> Message {
        signal(path, interface, "ActiveChanged").append1(active)
    }

    fn classified(message: &Message) -> Option<HostReport> {
        classify(message, Some(&session()))
    }

    #[test]
    fn sleep_starting_reports_sleeping() {
        assert_eq!(
            classified(&prepare_for_sleep(true)),
            Some(HostReport::Sleeping)
        );
    }

    #[test]
    fn waking_from_sleep_is_ignored() {
        assert_eq!(classified(&prepare_for_sleep(false)), None);
    }

    #[test]
    fn sleep_is_reported_without_a_resolved_session() {
        assert_eq!(
            classify(&prepare_for_sleep(true), None),
            Some(HostReport::Sleeping)
        );
    }

    #[test]
    fn the_session_lock_request_reports_locked() {
        assert_eq!(classified(&lock(SESSION)), Some(HostReport::Locked));
    }

    #[test]
    fn another_session_lock_request_is_ignored() {
        assert_eq!(classified(&lock(OTHER_SESSION)), None);
    }

    #[test]
    fn a_lock_request_without_a_resolved_session_is_ignored() {
        assert_eq!(classify(&lock(SESSION), None), None);
    }

    #[test]
    fn the_session_unlock_request_is_ignored() {
        assert_eq!(classified(&signal(SESSION, LOGIND_SESSION, "Unlock")), None);
    }

    #[test]
    fn an_inactive_session_reports_session_inactive() {
        let message = session_properties(&[("Active", Box::new(false))]);
        assert_eq!(classified(&message), Some(HostReport::SessionInactive));
    }

    #[test]
    fn an_active_session_is_ignored() {
        let message = session_properties(&[("Active", Box::new(true))]);
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_set_lock_hint_reports_locked() {
        let message = session_properties(&[("LockedHint", Box::new(true))]);
        assert_eq!(classified(&message), Some(HostReport::Locked));
    }

    #[test]
    fn a_cleared_lock_hint_is_ignored() {
        let message = session_properties(&[("LockedHint", Box::new(false))]);
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn unrelated_session_properties_are_ignored() {
        let message = session_properties(&[
            ("IdleHint", Box::new(true)),
            ("IdleSinceHint", Box::new(1_u64)),
        ]);
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_property_with_an_unexpected_type_is_ignored() {
        let message = session_properties(&[("Active", Box::new(0_u32))]);
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn deactivation_takes_precedence_over_the_lock_hint() {
        let message =
            session_properties(&[("LockedHint", Box::new(true)), ("Active", Box::new(false))]);
        assert_eq!(classified(&message), Some(HostReport::SessionInactive));
    }

    #[test]
    fn another_session_property_change_is_ignored() {
        let message = properties_changed(
            OTHER_SESSION,
            LOGIND_SESSION,
            &[("Active", Box::new(false))],
        );
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_property_change_of_another_interface_is_ignored() {
        let message = properties_changed(
            SESSION,
            "org.freedesktop.DBus.Peer",
            &[("Active", Box::new(false))],
        );
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_property_change_without_a_resolved_session_is_ignored() {
        let message = session_properties(&[("Active", Box::new(false))]);
        assert_eq!(classify(&message, None), None);
    }

    #[test]
    fn each_screen_saver_activating_reports_locked() {
        for (interface, _) in SCREEN_SAVERS {
            let message = active_changed("/org/freedesktop/ScreenSaver", interface, true);
            assert_eq!(
                classified(&message),
                Some(HostReport::Locked),
                "{interface}"
            );
        }
    }

    #[test]
    fn a_screen_saver_on_any_path_reports_locked() {
        let message = active_changed("/ScreenSaver", "org.freedesktop.ScreenSaver", true);
        assert_eq!(classified(&message), Some(HostReport::Locked));
    }

    #[test]
    fn each_screen_saver_deactivating_is_ignored() {
        for (interface, _) in SCREEN_SAVERS {
            let message = active_changed("/org/freedesktop/ScreenSaver", interface, false);
            assert_eq!(classified(&message), None, "{interface}");
        }
    }

    #[test]
    fn an_unrelated_interface_is_ignored() {
        let message = active_changed("/org/example/Saver", "org.example.ScreenSaver", true);
        assert_eq!(classified(&message), None);
        let message = signal(LOGIND_PATH, "org.example.Manager", "PrepareForSleep").append1(true);
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_signal_with_unexpected_arguments_is_ignored() {
        let message = signal(LOGIND_PATH, LOGIND_MANAGER, "PrepareForSleep").append1("yes");
        assert_eq!(classified(&message), None);
        let message = signal(LOGIND_PATH, LOGIND_MANAGER, "PrepareForSleep");
        assert_eq!(classified(&message), None);
    }

    #[test]
    fn a_method_call_is_not_a_signal() {
        let message = Message::new_method_call(
            "org.freedesktop.ScreenSaver",
            "/org/freedesktop/ScreenSaver",
            "org.freedesktop.ScreenSaver",
            "ActiveChanged",
        )
        .expect("a valid method call")
        .append1(true);
        assert_eq!(classified(&message), None);
    }

    /// Every signal that releases capture reaches the watcher through a
    /// subscription on the bus that carries it, and none of another session.
    #[test]
    fn the_subscriptions_admit_every_reported_signal() {
        let system = system_subscriptions(Some(&session()));
        let session_bus = session_bus_subscriptions();
        let admitted = |subscriptions: &[Subscription], message: &Message| {
            subscriptions
                .iter()
                .any(|subscription| subscription.rule.matches(message))
        };

        let system_signals = [
            prepare_for_sleep(true),
            lock(SESSION),
            session_properties(&[("Active", Box::new(false))]),
            session_properties(&[("LockedHint", Box::new(true))]),
        ];
        for message in &system_signals {
            assert!(classified(message).is_some());
            assert!(admitted(&system, message), "{message:?}");
            assert!(!admitted(&session_bus, message), "{message:?}");
        }
        for (interface, _) in SCREEN_SAVERS {
            let message = active_changed("/org/freedesktop/ScreenSaver", interface, true);
            assert!(classified(&message).is_some());
            assert!(admitted(&session_bus, &message), "{interface}");
            assert!(!admitted(&system, &message), "{interface}");
        }

        assert!(!admitted(&system, &lock(OTHER_SESSION)));
    }

    #[test]
    fn without_a_session_only_sleep_is_subscribed() {
        let system = system_subscriptions(None);
        assert_eq!(system.len(), 1);
        assert!(system[0].rule.matches(&prepare_for_sleep(true)));
        assert!(!system[0].rule.matches(&lock(SESSION)));
    }
}
