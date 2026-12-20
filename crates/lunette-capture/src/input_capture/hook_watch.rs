//! Detects a low-level hook that Windows removed, by comparing what Raw Input
//! and the hook report.
//!
//! Windows removes a low-level hook that does not answer within its timeout
//! and gives the application no notice. Raw Input keeps reporting the same
//! input, so a hook that stays silent while Raw Input reports is gone. Windows
//! removes the keyboard and the mouse hook independently, so each device is
//! compared on its own.
//!
//! A Raw Input report counts as seen by the hook when the hook reported any
//! input from the same device within [`WINDOW`] before or after it. The window
//! absorbs the order in which the two deliveries of one event arrive, so an
//! ordering difference is never hook loss. Matching by presence rather than
//! event by event also tolerates the reports that only one side makes, such
//! as the escape sequence of the Pause key, which Raw Input reports in two
//! parts and the hook in one.
//!
//! Input during an interval in which User Interface Privilege Isolation
//! withholds it is excluded, whether one side missed it or both did. The
//! source notices a change of the foreground window shortly after it happens,
//! so each interval is widened by [`WINDOW`] at both ends.
//!
//! Every timestamp comes from the one thread that runs the hooks and reads Raw
//! Input, so the reports arrive in timestamp order.

use std::{
    collections::VecDeque,
    fmt,
    time::{Duration, Instant},
};

/// How far apart Raw Input and the hook may report the same input.
///
/// Both deliveries reach the same thread within milliseconds; the margin
/// covers that thread being descheduled under load. Hook loss is detected
/// within this long after the first input the hook missed, provided the hook
/// reported nothing from the same device in the window before it.
pub(crate) const WINDOW: Duration = Duration::from_millis(500);

/// A device whose low-level hook Windows can remove.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Device {
    Keyboard,
    Mouse,
}

impl Device {
    pub(crate) const fn hook_name(self) -> &'static str {
        match self {
            Self::Keyboard => "WH_KEYBOARD_LL",
            Self::Mouse => "WH_MOUSE_LL",
        }
    }

    const fn input_name(self) -> &'static str {
        match self {
            Self::Keyboard => "keyboard",
            Self::Mouse => "mouse",
        }
    }
}

/// Raw Input reported input from `device` that its hook did not.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct HookLoss {
    pub(crate) device: Device,
    /// When Raw Input reported the input that the hook missed.
    pub(crate) at: Instant,
}

impl fmt::Display for HookLoss {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "Windows removed the {} hook: Raw Input reported {} input that the hook did not within {} ms",
            self.device.hook_name(),
            self.device.input_name(),
            WINDOW.as_millis()
        )
    }
}

/// The comparison of both devices' Raw Input and hook reports.
#[derive(Debug, Default)]
pub(crate) struct HookWatch {
    keyboard: Lane,
    mouse: Lane,
    withheld: Withheld,
}

impl HookWatch {
    /// Raw Input reported input from `device` that was not injected.
    pub(crate) fn raw(&mut self, device: Device, at: Instant) {
        self.lane(device).raw(at);
    }

    /// The hook reported input from `device` that was not injected.
    pub(crate) fn hook(&mut self, device: Device, at: Instant) {
        self.lane(device).hook(at);
    }

    /// User Interface Privilege Isolation started or stopped withholding input.
    pub(crate) fn withheld(&mut self, withheld: bool, at: Instant) {
        self.withheld.set(withheld, at);
    }

    /// Decides on every Raw Input report older than the window. `now` is no
    /// earlier than any report given so far, so the hook can no longer
    /// account for such a report.
    ///
    /// A loss clears what the watch knew, because the source installs the
    /// hook again and compares afresh.
    pub(crate) fn check(&mut self, now: Instant) -> Option<HookLoss> {
        let withheld = &self.withheld;
        let loss = [
            (Device::Keyboard, &mut self.keyboard),
            (Device::Mouse, &mut self.mouse),
        ]
        .into_iter()
        .find_map(|(device, lane)| lane.decide(now, withheld).map(|at| HookLoss { device, at }));
        self.withheld.prune(now);
        if loss.is_some() {
            self.reset();
        }
        loss
    }

    /// Forgets every report, for when the comparison can no longer be
    /// trusted, such as after input was lost on its way to the watch.
    pub(crate) fn reset(&mut self) {
        self.keyboard = Lane::default();
        self.mouse = Lane::default();
        self.withheld.forget();
    }

    fn lane(&mut self, device: Device) -> &mut Lane {
        match device {
            Device::Keyboard => &mut self.keyboard,
            Device::Mouse => &mut self.mouse,
        }
    }
}

/// One device's reports.
#[derive(Debug, Default)]
struct Lane {
    last_hook: Option<Instant>,
    /// Raw Input reports that no hook report has accounted for yet, oldest first.
    unseen: VecDeque<Instant>,
}

impl Lane {
    fn raw(&mut self, at: Instant) {
        if self.last_hook.is_some_and(|hook| near(hook, at)) {
            return;
        }
        self.unseen.push_back(at);
    }

    fn hook(&mut self, at: Instant) {
        self.last_hook = Some(self.last_hook.map_or(at, |last| last.max(at)));
        // The reports are in timestamp order, so the ones this hook report
        // accounts for are the newest.
        while self.unseen.back().is_some_and(|&raw| near(raw, at)) {
            self.unseen.pop_back();
        }
    }

    /// Answers the time of the oldest decided report that the hook missed
    /// outside a withheld interval, dropping every decided report before it.
    fn decide(&mut self, now: Instant, withheld: &Withheld) -> Option<Instant> {
        while let Some(&raw) = self.unseen.front() {
            if now.saturating_duration_since(raw) <= WINDOW {
                return None;
            }
            self.unseen.pop_front();
            if !withheld.covers(raw) {
                return Some(raw);
            }
        }
        None
    }
}

/// When User Interface Privilege Isolation withheld input.
#[derive(Debug, Default)]
struct Withheld {
    /// Since when input is withheld, while it is.
    open: Option<Instant>,
    /// Ended intervals, oldest first, kept while they can cover an undecided report.
    closed: VecDeque<(Instant, Instant)>,
}

impl Withheld {
    fn set(&mut self, withheld: bool, at: Instant) {
        match (withheld, self.open) {
            (true, None) => self.open = Some(at),
            (false, Some(start)) => {
                self.open = None;
                self.closed.push_back((start, at));
            }
            (true, Some(_)) | (false, None) => {}
        }
    }

    /// Whether a report at `at` falls in an interval widened by the window.
    fn covers(&self, at: Instant) -> bool {
        let after_start = |start: Instant| start.saturating_duration_since(at) <= WINDOW;
        self.open.is_some_and(after_start)
            || self.closed.iter().any(|&(start, end)| {
                after_start(start) && at.saturating_duration_since(end) <= WINDOW
            })
    }

    /// Drops the intervals that no undecided report can fall in: an undecided
    /// report is at most a window old, and an interval covers a window past
    /// its end.
    fn prune(&mut self, now: Instant) {
        while self
            .closed
            .front()
            .is_some_and(|&(_, end)| now.saturating_duration_since(end) > WINDOW * 2)
        {
            self.closed.pop_front();
        }
    }

    /// Forgets the ended intervals and keeps an open one, which still withholds.
    fn forget(&mut self) {
        self.closed.clear();
    }
}

/// Whether two reports are close enough to be deliveries of the same input.
fn near(a: Instant, b: Instant) -> bool {
    a.max(b).saturating_duration_since(a.min(b)) <= WINDOW
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    const MS: Duration = Duration::from_millis(1);

    /// A watch and a fixed origin that the cases offset by hand.
    struct Harness {
        watch: HookWatch,
        origin: Instant,
    }

    impl Harness {
        fn new() -> Self {
            Self {
                watch: HookWatch::default(),
                origin: Instant::now(),
            }
        }

        fn at(&self, ms: u64) -> Instant {
            self.origin + MS * u32::try_from(ms).unwrap_or(u32::MAX)
        }

        fn raw(&mut self, device: Device, ms: u64) {
            let at = self.at(ms);
            self.watch.raw(device, at);
        }

        fn hook(&mut self, device: Device, ms: u64) {
            let at = self.at(ms);
            self.watch.hook(device, at);
        }

        fn both(&mut self, device: Device, ms: u64) {
            self.raw(device, ms);
            self.hook(device, ms);
        }

        fn withheld(&mut self, withheld: bool, ms: u64) {
            let at = self.at(ms);
            self.watch.withheld(withheld, at);
        }

        fn check(&mut self, ms: u64) -> Option<HookLoss> {
            let at = self.at(ms);
            self.watch.check(at)
        }

        fn loss(&self, device: Device, ms: u64) -> Option<HookLoss> {
            Some(HookLoss {
                device,
                at: self.at(ms),
            })
        }
    }

    const WINDOW_MS: u64 = 500;

    #[test]
    fn matching_streams_are_not_hook_loss() {
        let mut harness = Harness::new();
        for ms in (0..5_000).step_by(7) {
            harness.both(Device::Keyboard, ms);
            harness.both(Device::Mouse, ms + 3);
            assert_eq!(harness.check(ms + 3), None, "at {ms} ms");
        }
        assert_eq!(harness.check(10_000), None);
    }

    #[test]
    fn a_hook_report_after_its_raw_report_is_not_hook_loss() {
        let mut harness = Harness::new();
        harness.raw(Device::Keyboard, 0);
        harness.raw(Device::Keyboard, 10);
        harness.hook(Device::Keyboard, WINDOW_MS);
        assert_eq!(harness.check(2_000), None);
    }

    #[test]
    fn a_hook_report_before_its_raw_report_is_not_hook_loss() {
        let mut harness = Harness::new();
        harness.hook(Device::Mouse, 0);
        harness.raw(Device::Mouse, WINDOW_MS);
        assert_eq!(harness.check(2_000), None);
    }

    #[test]
    fn interleaved_reordering_is_not_hook_loss() {
        let mut harness = Harness::new();
        for ms in (0..3_000).step_by(40) {
            if ms % 80 == 0 {
                harness.raw(Device::Keyboard, ms);
                harness.hook(Device::Keyboard, ms + 30);
            } else {
                harness.hook(Device::Keyboard, ms);
                harness.raw(Device::Keyboard, ms + 30);
            }
            assert_eq!(harness.check(ms + 30), None, "at {ms} ms");
        }
    }

    #[test]
    fn hook_silence_while_raw_input_reports_is_hook_loss() {
        let mut harness = Harness::new();
        harness.both(Device::Keyboard, 0);
        harness.raw(Device::Keyboard, 1_000);
        harness.raw(Device::Keyboard, 1_100);
        assert_eq!(harness.check(1_000 + WINDOW_MS), None);
        let loss = harness.loss(Device::Keyboard, 1_000);
        assert_eq!(harness.check(1_001 + WINDOW_MS), loss);
        // The watch starts afresh, so the same silence is not reported twice.
        assert_eq!(harness.check(5_000), None);
    }

    #[test]
    fn a_hook_report_older_than_the_window_accounts_for_nothing() {
        let mut harness = Harness::new();
        harness.hook(Device::Mouse, 0);
        harness.raw(Device::Mouse, WINDOW_MS + 1);
        let loss = harness.loss(Device::Mouse, WINDOW_MS + 1);
        assert_eq!(harness.check(2_000), loss);
    }

    #[test]
    fn loss_names_the_device_whose_hook_is_silent() {
        let mut harness = Harness::new();
        for ms in (0..2_000).step_by(10) {
            harness.both(Device::Keyboard, ms);
            harness.raw(Device::Mouse, ms);
        }
        let loss = harness.loss(Device::Mouse, 0);
        assert_eq!(harness.check(2_000), loss);
    }

    #[test]
    fn one_device_hook_does_not_account_for_the_other_device() {
        let mut harness = Harness::new();
        harness.raw(Device::Keyboard, 100);
        harness.hook(Device::Mouse, 100);
        let loss = harness.loss(Device::Keyboard, 100);
        assert_eq!(harness.check(1_000), loss);
    }

    #[test]
    fn silence_on_both_sides_is_not_hook_loss() {
        let mut harness = Harness::new();
        harness.both(Device::Keyboard, 0);
        assert_eq!(harness.check(60_000), None);
    }

    #[test]
    fn input_withheld_from_the_hook_alone_is_not_hook_loss() {
        let mut harness = Harness::new();
        harness.withheld(true, 1_000);
        for ms in (1_000..3_000).step_by(10) {
            harness.raw(Device::Keyboard, ms);
            harness.raw(Device::Mouse, ms);
        }
        harness.withheld(false, 3_000);
        assert_eq!(harness.check(10_000), None);
    }

    #[test]
    fn input_withheld_from_both_sides_is_not_hook_loss() {
        let mut harness = Harness::new();
        harness.both(Device::Keyboard, 0);
        harness.withheld(true, 1_000);
        harness.withheld(false, 3_000);
        harness.both(Device::Keyboard, 4_000);
        assert_eq!(harness.check(10_000), None);
    }

    #[test]
    fn a_withheld_interval_noticed_late_still_covers_its_start() {
        let mut harness = Harness::new();
        // The foreground changed at 1000 ms, and the source noticed at 1200 ms.
        harness.raw(Device::Keyboard, 1_050);
        harness.withheld(true, 1_200);
        harness.raw(Device::Keyboard, 1_300);
        assert_eq!(harness.check(5_000), None);
    }

    #[test]
    fn input_well_after_a_withheld_interval_is_compared_again() {
        let mut harness = Harness::new();
        harness.withheld(true, 1_000);
        harness.withheld(false, 2_000);
        harness.raw(Device::Keyboard, 2_000 + WINDOW_MS);
        harness.raw(Device::Keyboard, 3_000);
        let loss = harness.loss(Device::Keyboard, 3_000);
        assert_eq!(harness.check(4_000), loss);
    }

    #[test]
    fn an_open_withheld_interval_survives_a_reset() {
        let mut harness = Harness::new();
        harness.withheld(true, 1_000);
        harness.watch.reset();
        harness.raw(Device::Mouse, 2_000);
        assert_eq!(harness.check(5_000), None);
    }

    #[test]
    fn reset_forgets_unseen_reports() {
        let mut harness = Harness::new();
        harness.raw(Device::Keyboard, 0);
        harness.watch.reset();
        assert_eq!(harness.check(5_000), None);
    }

    #[test]
    fn the_loss_message_names_the_hook_and_the_window() {
        let harness = Harness::new();
        let loss = harness.loss(Device::Keyboard, 0);
        assert_eq!(
            loss.map(|loss| loss.to_string()).unwrap_or_default(),
            "Windows removed the WH_KEYBOARD_LL hook: Raw Input reported keyboard input that the hook did not within 500 ms"
        );
    }
}
