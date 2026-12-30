//! Linux-only: what the host session's D-Bus signals say about whether it can
//! spare its input, and the match rules that subscribe to them.
//!
//! logind reports sleep on its manager object, and the lock request, the lock
//! hint, and the session's activity on the session object, all on the system
//! bus. The freedesktop and GNOME screen savers report their activation on the
//! session bus, which covers a desktop whose locker does not set logind's lock
//! hint. Any session-bus client can emit a signal on a screen saver's
//! interface, so the watcher follows which unique name owns each screen
//! saver's well-known name and counts a signal only from that owner. Reading a
//! message is pure, so each mapping is tested with messages built offline.
//!
//! The lock hint, the activity, and a screen saver's activation are levels,
//! which refuse a start for as long as they hold. The lock request is not: the
//! locker that answers it may never tell logind when the user unlocks.

use std::collections::{BTreeMap, BTreeSet};

use dbus::{
    Message, MessageType, Path,
    arg::{PropMap, prop_cast},
    message::MatchRule,
};

use crate::input_capture::state::{HostCondition, HostReport};

/// logind's bus name.
pub(crate) const LOGIND: &str = "org.freedesktop.login1";
/// The path of logind's manager object.
pub(crate) const LOGIND_PATH: &str = "/org/freedesktop/login1";
pub(crate) const LOGIND_MANAGER: &str = "org.freedesktop.login1.Manager";
pub(crate) const LOGIND_SESSION: &str = "org.freedesktop.login1.Session";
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

/// The host session as its signals describe it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct HostSession {
    /// The logind session whose signals count.
    pub(crate) path: Option<Path<'static>>,
    /// logind's `LockedHint` of the session.
    pub(crate) hinted: bool,
    /// Whether logind says that the session is not the active one.
    pub(crate) inactive: bool,
    /// The unique name that owns each screen saver's well-known name.
    owners: BTreeMap<&'static str, String>,
    /// The screen savers that are active.
    savers: BTreeSet<&'static str>,
}

impl HostSession {
    pub(crate) fn condition(&self) -> HostCondition {
        HostCondition {
            locked: self.hinted || !self.savers.is_empty(),
            inactive: self.inactive,
        }
    }

    /// Records who owns a screen saver's name, and whether it is active.
    pub(crate) fn set_saver(&mut self, name: &'static str, owner: String, active: bool) {
        self.savers.remove(name);
        self.owners.remove(name);
        if !owner.is_empty() {
            self.owners.insert(name, owner);
            if active {
                self.savers.insert(name);
            }
        }
    }

    /// Follows one message, and answers what the worker needs to know of it:
    /// a request to lock, the host going to sleep, or a changed condition.
    pub(crate) fn receive(&mut self, message: &Message) -> Option<HostReport> {
        if message.msg_type() != MessageType::Signal {
            return None;
        }
        let before = self.condition();
        let interface = message.interface()?;
        let member = message.member()?;
        match (&*interface, &*member) {
            (LOGIND_MANAGER, "PrepareForSleep") => {
                return message
                    .read1::<bool>()
                    .ok()?
                    .then_some(HostReport::Sleeping);
            }
            (LOGIND_SESSION, "Lock") => {
                return self.is_own(message).then_some(HostReport::LockRequested);
            }
            (PROPERTIES, "PropertiesChanged") if self.is_own(message) => {
                self.properties_changed(message)?;
            }
            (BUS, "NameOwnerChanged") => self.owner_changed(message)?,
            (interface, "ActiveChanged") => self.saver_changed(interface, message)?,
            _ => return None,
        }
        let condition = self.condition();
        (condition != before).then_some(HostReport::Condition(condition))
    }

    /// Whether the signal comes from the session object the watcher follows.
    fn is_own(&self, message: &Message) -> bool {
        match (message.path(), &self.path) {
            (Some(path), Some(own)) => path == *own,
            _ => false,
        }
    }

    fn properties_changed(&mut self, message: &Message) -> Option<()> {
        let (interface, changed): (&str, PropMap) = message.read2().ok()?;
        if interface != LOGIND_SESSION {
            return None;
        }
        if let Some(active) = prop_cast::<bool>(&changed, "Active") {
            self.inactive = !active;
        }
        if let Some(hinted) = prop_cast::<bool>(&changed, "LockedHint") {
            self.hinted = *hinted;
        }
        Some(())
    }

    /// Follows a change of a screen saver's owner, which only the bus driver
    /// reports. A screen saver that left is no longer active, and a new owner
    /// says when it is.
    fn owner_changed(&mut self, message: &Message) -> Option<()> {
        if message.sender().as_deref() != Some(BUS) {
            return None;
        }
        let (name, _, owner) = message.read3::<&str, &str, &str>().ok()?;
        self.set_saver(followed(name)?, owner.to_owned(), false);
        Some(())
    }

    /// Follows a screen saver's activation, which counts only from the unique
    /// name that owns its well-known name.
    fn saver_changed(&mut self, interface: &str, message: &Message) -> Option<()> {
        let name = followed(interface)?;
        let owner = self.owners.get(name)?.clone();
        if *message.sender()? != *owner {
            return None;
        }
        self.set_saver(name, owner, message.read1::<bool>().ok()?);
        Some(())
    }
}

fn followed(name: &str) -> Option<&'static str> {
    FOLLOWED.into_iter().find(|followed| *followed == name)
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
/// [`HostSession::receive`] checks the sender as well.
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

    const UNLOCKED: HostCondition = HostCondition {
        locked: false,
        inactive: false,
    };
    const LOCKED: HostCondition = HostCondition {
        locked: true,
        inactive: false,
    };

    fn followed_session() -> HostSession {
        let mut host = HostSession {
            path: Some(session()),
            ..HostSession::default()
        };
        for name in FOLLOWED {
            host.set_saver(name, SCREEN_SAVER.to_owned(), false);
        }
        host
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

    fn name_owner_changed(name: &str, new: &str) -> Message {
        signal(BUS_PATH, BUS, "NameOwnerChanged").append3(name, "", new)
    }

    fn received(message: &Message) -> Option<HostReport> {
        followed_session().receive(message)
    }

    #[test]
    fn sleep_starting_is_reported_and_waking_is_not() {
        assert_eq!(
            received(&prepare_for_sleep(true)),
            Some(HostReport::Sleeping)
        );
        assert_eq!(received(&prepare_for_sleep(false)), None);
        assert_eq!(
            HostSession::default().receive(&prepare_for_sleep(true)),
            Some(HostReport::Sleeping),
            "without a resolved session too"
        );
    }

    #[test]
    fn a_lock_request_is_an_event_that_leaves_the_levels_alone() {
        let mut host = followed_session();
        assert_eq!(
            host.receive(&lock(SESSION)),
            Some(HostReport::LockRequested)
        );
        assert_eq!(host.condition(), UNLOCKED);
        assert_eq!(received(&lock(OTHER_SESSION)), None);
        assert_eq!(HostSession::default().receive(&lock(SESSION)), None);
        assert_eq!(received(&signal(SESSION, LOGIND_SESSION, "Unlock")), None);
    }

    #[test]
    fn the_lock_hint_and_the_activity_are_levels_that_hold_until_they_change() {
        let mut host = followed_session();
        assert_eq!(
            host.receive(&session_properties(&[("LockedHint", Box::new(true))])),
            Some(HostReport::Condition(LOCKED))
        );
        assert_eq!(
            host.receive(&session_properties(&[("IdleHint", Box::new(true))])),
            None,
            "an unrelated property changes nothing"
        );
        assert_eq!(
            host.receive(&session_properties(&[
                ("LockedHint", Box::new(true)),
                ("Active", Box::new(false)),
            ])),
            Some(HostReport::Condition(HostCondition {
                locked: true,
                inactive: true,
            }))
        );
        assert_eq!(
            host.receive(&session_properties(&[
                ("LockedHint", Box::new(false)),
                ("Active", Box::new(true)),
            ])),
            Some(HostReport::Condition(UNLOCKED))
        );
    }

    #[test]
    fn properties_of_another_session_or_interface_or_type_are_ignored() {
        let locked: &[(&str, Box<dyn RefArg>)] = &[("LockedHint", Box::new(true))];
        for message in [
            properties_changed(OTHER_SESSION, LOGIND_SESSION, locked),
            properties_changed(SESSION, "org.freedesktop.DBus.Peer", locked),
            session_properties(&[("Active", Box::new(0_u32))]),
        ] {
            assert_eq!(received(&message), None, "{message:?}");
        }
        assert_eq!(
            HostSession::default().receive(&session_properties(locked)),
            None,
            "without a resolved session"
        );
    }

    #[test]
    fn a_screen_saver_locks_the_host_until_it_deactivates() {
        for (interface, _) in SCREEN_SAVERS {
            let mut host = followed_session();
            for (active, condition) in [(true, LOCKED), (false, UNLOCKED)] {
                // KDE Plasma emits on a path other than the specified one.
                assert_eq!(
                    host.receive(&active_changed("/ScreenSaver", interface, active)),
                    Some(HostReport::Condition(condition)),
                    "{interface}"
                );
            }
        }
    }

    #[test]
    fn a_screen_saver_signal_counts_only_from_the_owner_of_its_name() {
        for (interface, _) in SCREEN_SAVERS {
            let unsent = || signal("/ScreenSaver", interface, "ActiveChanged").append1(true);
            assert_eq!(received(&unsent()), None, "{interface}");
            assert_eq!(received(&from(":1.99", unsent())), None, "{interface}");
        }
        let gnome = active_changed("/org/gnome/ScreenSaver", "org.gnome.ScreenSaver", true);
        assert_eq!(HostSession::default().receive(&gnome), None);
    }

    #[test]
    fn a_locked_screen_saver_that_leaves_the_bus_no_longer_locks() {
        const GNOME: &str = "org.gnome.ScreenSaver";
        let mut host = followed_session();
        host.receive(&active_changed("/ScreenSaver", GNOME, true));
        assert_eq!(host.condition(), LOCKED);

        // A client cannot claim a name by emitting the driver's signal, and
        // another name's change is not followed.
        host.receive(&from(":1.99", name_owner_changed(GNOME, ":1.99")));
        host.receive(&from(BUS, name_owner_changed("org.example.Locker", "")));
        assert_eq!(host.condition(), LOCKED);

        assert_eq!(
            host.receive(&from(BUS, name_owner_changed(GNOME, ""))),
            Some(HostReport::Condition(UNLOCKED))
        );
        host.receive(&from(BUS, name_owner_changed(GNOME, ":1.7")));
        let locked = signal("/ScreenSaver", GNOME, "ActiveChanged").append1(true);
        assert_eq!(
            host.receive(&from(":1.7", locked)),
            Some(HostReport::Condition(LOCKED)),
            "the new owner counts"
        );
    }

    #[test]
    fn unrelated_and_malformed_messages_are_ignored() {
        let call = Message::new_method_call(
            "org.freedesktop.ScreenSaver",
            "/org/freedesktop/ScreenSaver",
            "org.freedesktop.ScreenSaver",
            "ActiveChanged",
        )
        .expect("a valid method call")
        .append1(true);
        for message in [
            active_changed("/org/example/Saver", "org.example.ScreenSaver", true),
            signal(LOGIND_PATH, "org.example.Manager", "PrepareForSleep").append1(true),
            signal(LOGIND_PATH, LOGIND_MANAGER, "PrepareForSleep").append1("yes"),
            signal(LOGIND_PATH, LOGIND_MANAGER, "PrepareForSleep"),
            call,
        ] {
            assert_eq!(received(&message), None, "{message:?}");
        }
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
            assert!(received(message).is_some());
            assert!(admitted(&system, message), "{message:?}");
            assert!(!admitted(&session_bus, message), "{message:?}");
        }
        for (interface, _) in SCREEN_SAVERS {
            let message = active_changed("/org/freedesktop/ScreenSaver", interface, true);
            assert!(received(&message).is_some());
            assert!(admitted(&session_bus, &message), "{interface}");
            assert!(!admitted(&system, &message), "{interface}");
            let owner = from(BUS, name_owner_changed(interface, ":1.7"));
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
