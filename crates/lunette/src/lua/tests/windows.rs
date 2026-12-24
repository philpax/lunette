//! Tests window handle snapshots, mutations, textures, and dead-handle behavior.

use std::sync::Arc;

use lunette_compositor::protocol::{
    Command, ContentType, FramePacing, OutputId, OutputMode, OutputScale, OutputSnapshot,
    PixelSize, RefreshRate, ResizeRequest, Snapshot, SourceCrop, ToplevelState, ToplevelStates,
    WindowSnapshot,
};
use pretty_assertions::assert_eq;

use crate::{
    lua::tests::{FakeTexture, error, lua, run, session, snapshot, surface_id, window, window_id},
    texture::{Alpha, TextureDescription, TextureRef},
};

#[test]
fn a_snapshot_of_two_windows_becomes_two_handles_and_an_empty_one_none() {
    let session = session(vec![
        window(1, "htop", "foot", PixelSize::new(1280, 720)),
        window(
            2,
            "editor",
            "org.gnome.TextEditor",
            PixelSize::new(1920, 1080),
        ),
    ]);
    let lua = lua(&session);

    let (count, first_title, first_app, first_width, first_height): (
        usize,
        String,
        String,
        u32,
        u32,
    ) = run(
        &lua,
        "local w = lunette.windows()
         return #w, w[1].title, w[1].appId, w[1].width, w[1].height",
    );

    assert_eq!(count, 2);
    assert_eq!(first_title, "htop");
    assert_eq!(first_app, "foot");
    assert_eq!(
        (first_width, first_height),
        (1280, 720),
        "the dimensions are pixels, which is what a panel converts a ray hit into"
    );

    let (second_title, second_width): (String, u32) = run(
        &lua,
        "local w = lunette.windows() return w[2].title, w[2].width",
    );
    assert_eq!(second_title, "editor");
    assert_eq!(second_width, 1920);

    let empty = crate::lua::tests::session(Vec::new());
    let empty_lua = crate::lua::tests::lua(&empty);
    assert_eq!(run::<usize>(&empty_lua, "return #lunette.windows()"), 0);
}

#[test]
fn a_window_reports_its_client_s_size_hints_and_nil_where_its_source_has_none() {
    let hinted = WindowSnapshot {
        min_size: Some(PixelSize::new(200, 100)),
        max_size: Some(PixelSize::new(1600, 900)),
        ..window(1, "htop", "foot", PixelSize::new(1280, 720))
    };
    let session = session(vec![
        hinted,
        window(2, "game", "game", PixelSize::new(640, 480)),
    ]);
    let lua = lua(&session);

    let limits: (u32, u32, u32, u32) = run(
        &lua,
        "local w = lunette.windows()[1] return w.minWidth, w.minHeight, w.maxWidth, w.maxHeight",
    );
    assert_eq!(limits, (200, 100, 1600, 900));

    let unknown: (Option<u32>, Option<u32>, Option<u32>, Option<u32>) = run(
        &lua,
        "local w = lunette.windows()[2] return w.minWidth, w.minHeight, w.maxWidth, w.maxHeight",
    );
    assert_eq!(unknown, (None, None, None, None));
}

#[test]
fn a_window_reports_the_identifier_it_keeps_for_its_whole_life() {
    let session = session(vec![window(7, "term", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.windows()[1]");
    let read = || run::<(u64, bool)>(&lua, "return held.id, held.dead");

    assert_eq!(read(), (7, false));

    session.begin(snapshot(
        vec![window(7, "renamed", "foot", PixelSize::new(128, 64))],
        Vec::new(),
    ));
    assert_eq!(read(), (7, false), "the identifier survives a frame");

    session.begin(snapshot(Vec::new(), Vec::new()));
    assert_eq!(read(), (7, true), "a dead handle keeps its identifier");
}

#[test]
fn a_handle_follows_its_window_across_frames() {
    let session = session(vec![window(1, "before", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.windows()[1]");

    session.begin(snapshot(
        vec![window(1, "after", "foot", PixelSize::new(128, 64))],
        Vec::new(),
    ));

    let (title, width): (String, u32) = run(&lua, "return held.title, held.width");
    assert_eq!(title, "after");
    assert_eq!(width, 128);
}

#[test]
fn a_dead_handle_reads_its_last_known_values_and_raises_nothing() {
    let session = session(vec![window(1, "htop", "foot", PixelSize::new(1280, 720))]);
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.windows()[1]");

    session.begin(snapshot(Vec::new(), Vec::new()));

    let (dead, title, app_id, width, height): (bool, String, String, u32, u32) = run(
        &lua,
        "return held.dead, held.title, held.appId, held.width, held.height",
    );

    assert!(dead);
    assert_eq!(title, "htop");
    assert_eq!(app_id, "foot");
    assert_eq!((width, height), (1280, 720));
}

#[test]
fn every_method_and_mutation_of_a_dead_handle_returns_false() {
    let session = session(vec![window(1, "htop", "foot", PixelSize::new(1280, 720))]);
    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(11),
            TextureDescription {
                size: PixelSize::new(1280, 720),
                alpha: Alpha::Present,
            },
        )
    });
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.windows()[1] sink = held.sink");

    session.begin(snapshot(Vec::new(), Vec::new()));

    let (texture, pointer, button, sink_dead): (bool, bool, bool, bool) = run(
        &lua,
        "return held:getTexture(), sink:pointer(4, 5), sink:button('left', true), sink.dead",
    );
    let (closed, resized, stabilized): (bool, bool, bool) = run(
        &lua,
        "return held:close(), held:resize(800, 600), held:stabilize()",
    );

    assert!(!texture);
    assert!(!pointer);
    assert!(!button);
    assert!(sink_dead);
    assert!(!closed);
    assert!(!resized);
    assert!(!stabilized);
    assert!(
        session.flush().is_empty(),
        "a refused mutation must not reach the compositor"
    );
}

#[test]
fn get_texture_answers_with_the_texture_the_ledger_holds() {
    let session = session(vec![window(1, "htop", "foot", PixelSize::new(64, 32))]);
    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(42),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Present,
            },
        )
    });
    let lua = lua(&session);

    assert_eq!(
        run::<i64>(&lua, "return lunette.windows()[1]:getTexture()"),
        42
    );
}

#[test]
fn a_window_reports_itself_opaque_only_when_its_buffer_has_no_alpha_channel() {
    // An `XR24` padding byte arrives as alpha and is usually zero, so sampling
    // it as alpha would render the client invisible.
    let session = session(vec![
        window(1, "htop", "foot", PixelSize::new(64, 32)),
        window(2, "editor", "foot", PixelSize::new(64, 32)),
    ]);
    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(42),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Opaque,
            },
        )
    });
    let lua = lua(&session);

    assert!(
        run::<bool>(&lua, "return lunette.windows()[1].opaque"),
        "a consumer forces alpha to one for these, and this is what tells it to"
    );
    assert!(
        !run::<bool>(&lua, "return lunette.windows()[2].opaque"),
        "a window with no buffer has nothing to force alpha on"
    );

    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(43),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Present,
            },
        )
    });
    assert!(!run::<bool>(&lua, "return lunette.windows()[1].opaque"));
}

#[test]
fn get_texture_and_stabilize_answer_false_before_the_client_has_committed_anything() {
    let session = session(vec![window(1, "htop", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    assert!(!run::<bool>(
        &lua,
        "return lunette.windows()[1]:getTexture()"
    ));

    assert!(!run::<bool>(
        &lua,
        "return lunette.windows()[1]:stabilize()"
    ));
}

#[test]
fn a_texture_handle_is_refused_once_its_frame_has_passed() {
    let session = session(Vec::new());
    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(42),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Present,
            },
        )
    });

    let obtained = session.generation();
    session.begin(snapshot(Vec::new(), Vec::new()));
    let current = session.generation();

    session.with_textures(|textures| {
        assert!(
            textures
                .lookup(TextureRef::new(surface_id(1), obtained), current)
                .is_err()
        );
        assert!(
            textures
                .lookup(TextureRef::new(surface_id(1), current), current)
                .is_ok()
        );
    });
}

#[test]
fn closing_asks_the_client_and_does_not_remove_the_window_itself() {
    let session = session(vec![window(1, "editor", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    assert!(run::<bool>(&lua, "return lunette.windows()[1]:close()"));
    assert_eq!(
        run::<usize>(&lua, "return #lunette.windows()"),
        1,
        "the client decides: it may prompt, or refuse, and the window goes when it unmaps"
    );

    match session.flush().as_slice() {
        [Command::CloseWindow { window }] => assert_eq!(*window, window_id(1)),
        other => panic!("expected a close command, got {other:?}"),
    }
}

#[test]
fn resizing_configures_the_toplevel_without_waiting_for_the_client() {
    let session = session(vec![window(1, "editor", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    assert!(run::<bool>(
        &lua,
        "return lunette.windows()[1]:resize(1920, 1080)"
    ));
    let (width, height): (u32, u32) = run(
        &lua,
        "local w = lunette.windows()[1] return w.width, w.height",
    );
    assert_eq!(
        (width, height),
        (64, 32),
        "the size reported is the one the client last committed, not the one asked of it"
    );

    match session.flush().as_slice() {
        [
            Command::ConfigureWindow {
                window,
                size,
                states,
                ..
            },
        ] => {
            assert_eq!(*window, window_id(1));
            assert_eq!(*size, Some(PixelSize::new(1920, 1080)));
            assert!(states.is_empty());
        }
        other => panic!("expected a configure command, got {other:?}"),
    }
}

#[test]
fn a_window_is_configuring_from_its_request_until_the_client_answers_it() {
    let session = session(vec![window(1, "term", "foot", PixelSize::new(640, 480))]);
    let lua = lua(&session);
    run::<()>(&lua, "held = lunette.windows()[1]");
    let configuring = || run::<bool>(&lua, "return held.configuring");
    let answer = |request: Option<ResizeRequest>| {
        session.begin(snapshot(
            vec![WindowSnapshot {
                acknowledged: request,
                ..window(1, "term", "foot", PixelSize::new(796, 588))
            }],
            Vec::new(),
        ));
    };

    assert!(!configuring(), "nothing has been asked of the client");
    run::<bool>(&lua, "return held:resize(800, 600)");
    assert!(
        configuring(),
        "the request holds at once, before any snapshot reports it"
    );
    let first = match session.flush().as_slice() {
        [Command::ConfigureWindow { request, .. }] => *request,
        other => panic!("expected a configure command, got {other:?}"),
    };

    answer(Some(first));
    assert!(
        !configuring(),
        "the client answered, whatever size it committed"
    );

    run::<bool>(&lua, "return held:resize(1024, 768)");
    let second = match session.flush().as_slice() {
        [Command::ConfigureWindow { request, .. }] => *request,
        other => panic!("expected a configure command, got {other:?}"),
    };
    assert!(second > first, "a later request compares greater");
    answer(Some(first));
    assert!(
        configuring(),
        "an answer to an earlier request leaves the later one waiting"
    );
    answer(Some(second));
    assert!(!configuring());

    session.begin(snapshot(Vec::new(), Vec::new()));
    assert!(!configuring(), "a closed window waits for nothing");
}

#[test]
fn resizing_restates_the_states_the_window_is_already_in() {
    let mut maximized = window(1, "editor", "foot", PixelSize::new(64, 32));
    maximized.states = ToplevelStates::from_iter([ToplevelState::Maximized]);

    let session = session(vec![maximized]);
    let lua = lua(&session);
    run::<bool>(&lua, "return lunette.windows()[1]:resize(800, 600)");

    match session.flush().as_slice() {
        [Command::ConfigureWindow { states, .. }] => assert!(
            states.contains(&ToplevelState::Maximized),
            "a configure replaces the state set wholesale, so omitting them would unmaximise it"
        ),
        other => panic!("expected a configure command, got {other:?}"),
    }
}

#[test]
fn a_window_reports_the_content_type_its_client_set() {
    let mut playing = window(1, "mpv", "mpv", PixelSize::new(64, 32));
    playing.content_type = ContentType::Video;
    let session = session(vec![playing]);
    let lua = lua(&session);

    assert_eq!(
        run::<String>(&lua, "return lunette.windows()[1].contentType"),
        "video"
    );

    session.begin(snapshot(
        vec![window(1, "mpv", "mpv", PixelSize::new(64, 32))],
        Vec::new(),
    ));
    assert_eq!(
        run::<String>(&lua, "return lunette.windows()[1].contentType"),
        "none",
        "the protocol's own default, and what most clients report"
    );
}

#[test]
fn a_window_reports_its_source_crop_as_a_rectangle() {
    let mut cropped = window(1, "viewer", "viewer", PixelSize::new(200, 150));
    cropped.source_crop = SourceCrop::new(0.25, 0.5, 0.75, 1.0).expect("the edges are ordered");
    let session = session(vec![cropped]);
    let lua = lua(&session);

    run::<()>(&lua, "held = lunette.windows()[1]");
    assert_eq!(
        run::<(f64, f64, f64, f64)>(&lua, "return held:getSourceCrop()"),
        (0.25, 0.5, 0.5, 0.5)
    );

    session.begin(snapshot(Vec::new(), Vec::new()));
    assert_eq!(
        run::<(f64, f64, f64, f64)>(&lua, "return held:getSourceCrop()"),
        (0.25, 0.5, 0.5, 0.5),
        "a dead handle answers with the crop it last saw"
    );
}

#[test]
fn a_window_reports_whether_it_leaves_its_decorations_to_the_compositor() {
    let mut drawn_by_client = window(1, "editor", "editor", PixelSize::new(200, 150));
    drawn_by_client.server_side_decorations = false;
    let left_to_compositor = window(2, "terminal", "terminal", PixelSize::new(200, 150));
    let session = session(vec![drawn_by_client, left_to_compositor]);
    let lua = lua(&session);

    assert_eq!(
        run::<(bool, bool)>(
            &lua,
            "local windows = lunette.windows()
             return windows[1].serverSideDecorations, windows[2].serverSideDecorations",
        ),
        (false, true)
    );
}

/// A snapshot holding `windows` and one output for each of `outputs`.
fn with_outputs(windows: Vec<WindowSnapshot>, outputs: &[(u64, f64)]) -> Arc<Snapshot> {
    Arc::new(Snapshot {
        windows,
        outputs: outputs
            .iter()
            .map(|&(raw, scale)| OutputSnapshot {
                output: OutputId::new(raw).expect("non-zero"),
                mode: OutputMode {
                    size: PixelSize::new(1920, 1080),
                    scale: OutputScale::new(scale).expect("the test names a positive scale"),
                    refresh: RefreshRate::from_millihertz(60_000),
                },
            })
            .collect(),
        ..Snapshot::default()
    })
}

#[test]
fn a_window_reports_the_output_its_client_is_shown_or_none() {
    let mut spawned = window(1, "foot", "foot", PixelSize::new(64, 32));
    spawned.output = OutputId::new(2).expect("non-zero");
    let session = session(Vec::new());
    session.begin(with_outputs(vec![spawned], &[(1, 1.0), (2, 1.5)]));
    let lua = lua(&session);

    let (id, scale): (u64, f64) = run(
        &lua,
        "local output = lunette.windows()[1].output
         return output.id, output.scale",
    );

    assert_eq!((id, scale), (2, 1.5));

    session.begin(with_outputs(
        vec![window(1, "foot", "foot", PixelSize::new(64, 32))],
        &[],
    ));
    assert!(
        run::<bool>(&lua, "return lunette.windows()[1].output == nil"),
        "an output missing from the snapshot reports none"
    );
}

#[test]
fn a_window_s_commit_changes_with_each_buffer_and_is_zero_before_the_first_and_after_death() {
    let session = session(vec![window(1, "mpv", "mpv", PixelSize::new(64, 32))]);
    let lua = lua(&session);
    let description = TextureDescription {
        size: PixelSize::new(64, 32),
        alpha: Alpha::Present,
    };

    let before: u64 = run(&lua, "return lunette.windows()[1].commit");
    session.with_textures(|textures| textures.install(surface_id(1), FakeTexture(1), description));
    let first: u64 = run(&lua, "return lunette.windows()[1].commit");
    let unchanged: u64 = run(&lua, "return lunette.windows()[1].commit");
    session.with_textures(|textures| textures.install(surface_id(1), FakeTexture(2), description));
    let second: u64 = run(&lua, "return lunette.windows()[1].commit");

    assert_eq!(before, 0, "nothing committed yet");
    assert_ne!(first, 0, "a committed buffer has a commit");
    assert_eq!(
        first, unchanged,
        "reading twice without a commit answers the same"
    );
    assert_ne!(first, second, "a new buffer changes the commit");

    run::<()>(&lua, "held = lunette.windows()[1]");
    session.begin(snapshot(Vec::new(), Vec::new()));
    assert_eq!(
        run::<u64>(&lua, "return held.commit"),
        0,
        "a dead window's commit is zero"
    );
}

#[test]
fn setting_a_frame_rate_paces_the_window_s_surface() {
    let session = session(vec![window(1, "mpv", "mpv", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    assert!(run::<bool>(
        &lua,
        "return lunette.windows()[1]:setFrameRate(10)"
    ));

    match session.flush().as_slice() {
        [Command::SetFramePacing { surface, pacing }] => {
            assert_eq!(*surface, surface_id(1));
            match pacing {
                FramePacing::Limited(rate) => assert!((rate.get() - 10.0).abs() < f64::EPSILON),
                other => panic!("expected a limited pacing, got {other:?}"),
            }
        }
        other => panic!("expected a pacing command, got {other:?}"),
    }
}

#[test]
fn setting_no_frame_rate_returns_the_window_to_unthrottled() {
    let session = session(vec![window(1, "mpv", "mpv", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    assert!(run::<bool>(
        &lua,
        "return lunette.windows()[1]:setFrameRate()"
    ));

    match session.flush().as_slice() {
        [
            Command::SetFramePacing {
                pacing: FramePacing::Unthrottled,
                ..
            },
        ] => {}
        other => panic!("expected an unthrottled pacing command, got {other:?}"),
    }
}

#[test]
fn a_frame_rate_that_is_not_a_positive_number_is_reported() {
    let session = session(vec![window(1, "mpv", "mpv", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    for chunk in [
        "lunette.windows()[1]:setFrameRate(0)",
        "lunette.windows()[1]:setFrameRate(-1)",
        "lunette.windows()[1]:setFrameRate(0 / 0)",
        "lunette.windows()[1]:setFrameRate(1 / 0)",
    ] {
        let message = error(&lua, chunk);
        assert!(
            message.contains("is not a frame rate"),
            "unhelpful message for {chunk}: {message}"
        );
    }

    assert!(
        session.flush().is_empty(),
        "a refused rate must not reach the compositor"
    );
}

#[test]
fn a_size_that_is_not_a_pair_of_pixel_counts_is_reported() {
    let session = session(vec![window(1, "editor", "foot", PixelSize::new(64, 32))]);
    let lua = lua(&session);

    for chunk in [
        "lunette.windows()[1]:resize(0, 600)",
        "lunette.windows()[1]:resize(-1, 600)",
        "lunette.windows()[1]:resize(800, 0.5)",
        "lunette.windows()[1]:resize(800, 0 / 0)",
        "lunette.windows()[1]:resize(800, 2 ^ 40)",
    ] {
        let message = error(&lua, chunk);
        assert!(
            message.contains("is not a window size"),
            "unhelpful message for {chunk}: {message}"
        );
    }

    assert!(
        session.flush().is_empty(),
        "a refused configure must not reach the compositor"
    );
}

#[test]
fn stabilizing_hands_back_the_same_texture_while_the_buffer_rotates() {
    let session = session(vec![window(1, "htop", "foot", PixelSize::new(64, 32))]);
    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(42),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Present,
            },
        )
    });
    let lua = lua(&session);

    let (stable, again, imported): (i64, i64, i64) = run(
        &lua,
        "local w = lunette.windows()[1]
         return w:stabilize(), w:stabilize(), w:getTexture()",
    );

    assert_eq!(
        stable, again,
        "a second call returns the same texture rather than allocating another"
    );
    assert_ne!(stable, imported, "the copy is lunette's, not the client's");

    session.with_textures(|textures| {
        textures.install(
            surface_id(1),
            FakeTexture(43),
            TextureDescription {
                size: PixelSize::new(64, 32),
                alpha: Alpha::Present,
            },
        )
    });
    session.begin(snapshot(
        vec![window(1, "htop", "foot", PixelSize::new(64, 32))],
        Vec::new(),
    ));

    let (after, rotated): (i64, i64) = run(
        &lua,
        "local w = lunette.windows()[1] return w:stabilize(), w:getTexture()",
    );
    assert_eq!(
        after, stable,
        "the identity is what the copy exists to provide"
    );
    assert_eq!(rotated, 43, "the imported texture rotated underneath it");
}

#[test]
fn two_handles_compare_equal_exactly_when_they_name_the_same_thing() {
    let session = session(vec![
        window(1, "htop", "foot", PixelSize::new(640, 480)),
        window(2, "editor", "foot", PixelSize::new(640, 480)),
    ]);
    let lua = lua(&session);

    let (same, different, sinks, crossed): (bool, bool, bool, bool) = run(
        &lua,
        "local first, second = lunette.windows(), lunette.windows()
         return first[1] == second[1], first[1] == second[2],
             first[1].sink == second[1].sink, first[1].sink == second[2].sink",
    );

    assert!(same, "every read returns fresh userdata for one window");
    assert!(!different);
    assert!(sinks, "two sinks for one window are one target");
    assert!(!crossed);
    assert!(
        !run::<bool>(
            &lua,
            "return lunette.windows()[1] == lunette.windows()[1].sink"
        ),
        "a window and its sink are different kinds of handle"
    );
}
