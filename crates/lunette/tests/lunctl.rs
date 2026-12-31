//! `lunctl` against a real running lunette, over a real socket.
//!
//! Binding a real socket is the narrow exception `CONTRIBUTING.md` records for the
//! compositor's listener, because the session's listener at its documented path is under
//! test.

use std::os::unix::process::ExitStatusExt;

use pretty_assertions::assert_eq;

use crate::session::{Running, code, stderr, stdout};

mod session;

fn start() -> Running {
    Running::start("lunctl", |_, _| ())
}

/// The quit handler vetoes the first quit and asks for a status of its own, which shows that it ran.
#[test]
fn a_termination_signal_runs_the_quit_handler() {
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        let mut session = start();
        session.wait_until_answering();
        let armed = session
            .lunctl(&["function lovr.quit() lovr.quit = nil lovr.event.quit(5) return true end"]);
        assert_eq!(code(&armed), 0, "stderr was:\n{}", stderr(&armed));

        session.signal(signal);

        let status = session.wait_for_exit(|_| ());
        assert_eq!(
            status.code(),
            Some(5),
            "signal {signal} ended with {status}"
        );
    }
}

#[test]
fn a_repeated_signal_ends_a_session_that_hangs_as_it_quits() {
    let mut session = start();
    session.wait_until_answering();
    let armed = session.lunctl(&["function lovr.quit() while true do end end"]);
    assert_eq!(code(&armed), 0, "stderr was:\n{}", stderr(&armed));

    session.signal(libc::SIGINT);

    let status = session.wait_for_exit(|session| session.signal(libc::SIGINT));
    assert_eq!(status.signal(), Some(libc::SIGINT), "ended with {status}");
}

/// One session serves every case. Each failing chunk is followed by a successful one, so the
/// session must carry on after it.
///
/// How a value is printed is covered by the client's unit tests. This test covers what only a
/// real session and socket can: the answers a session produces, the status each outcome maps to,
/// and that a session survives all of them.
#[test]
fn a_running_session_answers_each_outcome_with_its_own_status_and_carries_on() {
    let mut session = start();
    session.wait_until_answering();

    let succeeds = |session: &Running, chunk: &str, expected: &str| {
        let answer = session.lunctl(&[chunk]);
        assert_eq!(code(&answer), 0, "stderr was:\n{}", stderr(&answer));
        assert_eq!(stdout(&answer), expected, "{chunk}");
    };

    succeeds(&session, "return answer", "42");

    let table = session.lunctl(&["return nested"]);
    assert_eq!(code(&table), 0, "stderr was:\n{}", stderr(&table));
    let printed = stdout(&table);
    assert!(printed.contains("count = 2"), "{printed}");
    assert!(printed.contains("'a',"), "{printed}");

    succeeds(
        &session,
        "return lunette.spawn{ argv = { 'true' } }",
        "<process 1>",
    );
    // The fixture never requires `lunette`, so the chunk reaches it through the evaluator's
    // module lookup, as the documented examples do.
    succeeds(&session, "return #lunette.windows()", "0");

    // A shell script branches on these outcomes, so each keeps its own status.
    assert_eq!(
        code(&session.lunctl(&["error('deliberate')"])),
        1,
        "a chunk that raised",
    );
    assert_eq!(
        code(&session.lunctl(&["this is not lua {{{"])),
        2,
        "a chunk that did not compile",
    );
    assert_eq!(
        code(&session.lunctl(&["return function() end"])),
        4,
        "a chunk returning something the protocol cannot carry",
    );
    succeeds(&session, "return answer", "42");

    // Closing the connection on an oversized answer would report an absent session, status 6,
    // which misstates both the session and the chunk.
    let oversized = session.lunctl(&["return string.rep('x', 9 * 1024 * 1024)"]);
    assert_eq!(
        code(&oversized),
        4,
        "the answer does not fit, which is the protocol failing to carry it; stderr was:\n{}",
        stderr(&oversized),
    );
    assert!(
        stderr(&oversized).contains("one message carries at most"),
        "the client is told what actually happened: {}",
        stderr(&oversized),
    );
    succeeds(&session, "return answer", "42");

    let abandoned = session.lunctl(&["while true do end"]);
    assert_eq!(code(&abandoned), 3, "stderr was:\n{}", stderr(&abandoned));
    succeeds(&session, "return answer", "42");
}
