//! Linux-only: the D-Bus signals that release capture, and the match rules
//! that subscribe to them.
//!
//! logind reports sleep on its manager object, and the lock request and the
//! session's activity on the session object, all on the system bus. The
//! freedesktop and GNOME screen savers report their activation on the session
//! bus, which covers a desktop whose locker does not set logind's lock hint.
//! Any session-bus client can emit a signal on a screen saver's interface, so
//! the watcher follows which unique name owns each screen saver's well-known
//! name and counts a signal only from that owner. Classification is pure, so
//! each mapping is tested with messages built offline.

use std::collections::BTreeMap;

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

/// The bus driver, which alone sends `NameOwnerChanged`, and its interface.
pub(crate) const BUS: &str = "org.freedesktop.DBus";
const BUS_PATH: &str = "/org/freedesktop/DBus";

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

/// The well-known names whose owners the session bus watcher follows: each
/// screen saver's, which is also its interface.
pub(crate) const FOLLOWED: [&str; 2] = [SCREEN_SAVERS[0].0, SCREEN_SAVERS[1].0];

/// A match rule, and what the watcher misses without it.
#[derive(Debug)]
pub(crate) struct Subscription {
    pub(crate) rule: MatchRule<'static>,
    /// The first argument a matching signal carries, which the bus filters
    /// on and the match rule type cannot express.
    pub(crate) arg0: Option<&'static str>,
    pub(crate) covers: &'static str,
}

impl Subscription {
    /// The rule as the bus reads it.
    pub(crate) fn match_str(&self) -> String {
        let rule = self.rule.match_str();
        match self.arg0 {
            Some(arg0) => format!("{rule},arg0='{arg0}'"),
            None => rule,
        }
    }
}

/// The unique name that owns each followed well-known name.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Owners(BTreeMap<&'static str, String>);

impl Owners {
    /// Records the owner of a followed name, or that it has none.
    pub(crate) fn set(&mut self, name: &'static str, owner: Option<String>) {
        match owner {
            Some(owner) if !owner.is_empty() => {
                self.0.insert(name, owner);
            }
            _ => {
                self.0.remove(name);
            }
        }
    }

    /// Follows a change of a followed name's owner, which only the bus driver
    /// reports.
    pub(crate) fn follow(&mut self, message: &Message) {
        if message.msg_type() != MessageType::Signal
            || message.interface().as_deref() != Some(BUS)
            || message.member().as_deref() != Some("NameOwnerChanged")
            || message.sender().as_deref() != Some(BUS)
        {
            return;
        }
        let Ok((name, _, owner)) = message.read3::<&str, &str, &str>() else {
            return;
        };
        if let Some(followed) = FOLLOWED.iter().find(|followed| **followed == name) {
            self.set(followed, Some(owner.to_owned()));
        }
    }

    /// Whether the message comes from the unique name that owns `name`.
    fn sent(&self, message: &Message, name: &str) -> bool {
        match (message.sender(), self.0.get(name)) {
            (Some(sender), Some(owner)) => *sender == **owner,
            _ => false,
        }
    }
}

/// The system-bus subscriptions: logind's sleep signal and, once the session
/// is resolved, its lock request and property changes.
pub(crate) fn system_subscriptions(session: Option<&Path<'static>>) -> Vec<Subscription> {
    let mut subscriptions = vec![Subscription {
        rule: MatchRule::new_signal(LOGIND_MANAGER, "PrepareForSleep")
            .with_sender(LOGIND)
            .with_path(LOGIND_PATH),
        arg0: None,
        covers: "logind's sleep signal",
    }];
    if let Some(session) = session {
        subscriptions.push(Subscription {
            rule: MatchRule::new_signal(LOGIND_SESSION, "Lock")
                .with_sender(LOGIND)
                .with_path(session.clone()),
            arg0: None,
            covers: "the session's lock request",
        });
        subscriptions.push(Subscription {
            rule: MatchRule::new_signal(PROPERTIES, "PropertiesChanged")
                .with_sender(LOGIND)
                .with_path(session.clone()),
            arg0: None,
            covers: "the session's activity and lock hint",
        });
    }
    subscriptions
}

/// The session-bus subscriptions: the activation of each screen saver, and
/// the changes of the owner of each screen saver's name.
///
/// The activation names its screen saver's well-known name as the sender, so
/// the bus delivers only what that name's owner emits, and no path, because
/// KDE Plasma emits on `/ScreenSaver` as well as on the specified path. A
/// signal addressed to the watcher's connection bypasses match rules, so
/// [`classify`] checks the sender as well.
pub(crate) fn session_bus_subscriptions() -> Vec<Subscription> {
    SCREEN_SAVERS
        .iter()
        .flat_map(|&(interface, covers)| {
            [
                Subscription {
                    rule: MatchRule::new_signal(interface, "ActiveChanged").with_sender(interface),
                    arg0: None,
                    covers,
                },
                Subscription {
                    rule: MatchRule::new_signal(BUS, "NameOwnerChanged")
                        .with_sender(BUS)
                        .with_path(BUS_PATH),
                    arg0: Some(interface),
                    covers,
                },
            ]
        })
        .collect()
}

/// The host report a signal carries, if any.
///
/// `session` is the path of the logind session the watcher follows, and
/// signals from other sessions are ignored. A screen saver's signal counts
/// only from the owner of its name in `owners`. When one property change both
/// deactivates and locks the session, the deactivation is reported: either
/// releases capture, and the lost seat is the stronger condition.
pub(crate) fn classify(
    message: &Message,
    session: Option<&Path<'_>>,
    owners: &Owners,
) -> Option<HostReport> {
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
                .any(|&(screen_saver, _)| screen_saver == interface)
                && owners.sent(message, interface) =>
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

    /// The unique name of the process that owns both screen savers' names.
    const SCREEN_SAVER: &str = ":1.42";

    fn owners() -> Owners {
        let mut owners = Owners::default();
        for name in FOLLOWED {
            owners.set(name, Some(SCREEN_SAVER.to_owned()));
        }
        owners
    }

    fn active_changed(path: &str, interface: &str, active: bool) -> Message {
        from(
            SCREEN_SAVER,
            signal(path, interface, "ActiveChanged").append1(active),
        )
    }

    fn from(sender: &str, mut message: Message) -> Message {
        message.set_sender(Some(sender.into()));
        message
    }

    fn name_owner_changed(name: &str, old: &str, new: &str) -> Message {
        signal(BUS_PATH, BUS, "NameOwnerChanged").append3(name, old, new)
    }

    fn classified(message: &Message) -> Option<HostReport> {
        classify(message, Some(&session()), &owners())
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
            classify(&prepare_for_sleep(true), None, &owners()),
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
        assert_eq!(classify(&lock(SESSION), None, &owners()), None);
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
        assert_eq!(classify(&message, None, &owners()), None);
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
    fn a_screen_saver_signal_from_another_process_is_ignored() {
        for (interface, _) in SCREEN_SAVERS {
            let message = from(
                ":1.99",
                signal("/org/freedesktop/ScreenSaver", interface, "ActiveChanged").append1(true),
            );
            assert_eq!(classified(&message), None, "{interface}");
            let unsent =
                signal("/org/freedesktop/ScreenSaver", interface, "ActiveChanged").append1(true);
            assert_eq!(classified(&unsent), None, "{interface}");
        }
    }

    #[test]
    fn a_screen_saver_signal_while_nothing_owns_its_name_is_ignored() {
        let message = active_changed("/org/gnome/ScreenSaver", "org.gnome.ScreenSaver", true);
        assert_eq!(classify(&message, None, &Owners::default()), None);
    }

    #[test]
    fn the_owner_follows_the_bus_drivers_name_owner_changes_only() {
        let mut owners = Owners::default();
        let locker = |owners: &Owners, sender: &str| {
            let message = from(
                sender,
                signal(
                    "/org/gnome/ScreenSaver",
                    "org.gnome.ScreenSaver",
                    "ActiveChanged",
                )
                .append1(true),
            );
            classify(&message, None, owners)
        };

        owners.follow(&from(
            BUS,
            name_owner_changed("org.gnome.ScreenSaver", "", ":1.7"),
        ));
        assert_eq!(locker(&owners, ":1.7"), Some(HostReport::Locked));

        // A client cannot claim a name by emitting the driver's signal.
        owners.follow(&from(
            ":1.99",
            name_owner_changed("org.gnome.ScreenSaver", ":1.7", ":1.99"),
        ));
        assert_eq!(locker(&owners, ":1.99"), None);

        // Another name's change is not followed.
        owners.follow(&from(
            BUS,
            name_owner_changed("org.example.Locker", "", ":1.99"),
        ));
        assert_eq!(locker(&owners, ":1.99"), None);

        owners.follow(&from(
            BUS,
            name_owner_changed("org.gnome.ScreenSaver", ":1.7", ""),
        ));
        assert_eq!(locker(&owners, ":1.7"), None);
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
            let owner = from(BUS, name_owner_changed(interface, "", ":1.7"));
            assert!(admitted(&session_bus, &owner), "{interface}");
        }
        let followed: Vec<_> = session_bus
            .iter()
            .filter_map(|subscription| subscription.arg0)
            .collect();
        assert_eq!(followed, FOLLOWED);
        assert!(
            session_bus
                .iter()
                .filter(|subscription| subscription.arg0.is_none())
                .all(|subscription| subscription.match_str().contains("sender=")),
            "the bus delivers a screen saver's activation from its owner alone"
        );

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
