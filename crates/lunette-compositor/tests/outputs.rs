// SPDX-License-Identifier: MIT

//! Tests the `wl_output` state visible to a Wayland client.
//!
//! The tests use `wayland-client` over an in-process socket pair because output
//! mode, scale, and name are client-visible protocol events.

#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

#[allow(
    dead_code,
    reason = "each integration test binary is its own crate and uses a subset of the harness"
)]
mod harness;

use std::ffi::OsString;

use lunette_compositor::{test_client::TestClient, testing::TestCompositor};
use lunette_protocol::{
    Argv, Command, DEFAULT_OUTPUT, OutputId, OutputMode, OutputScale, PixelSize, ProcessId,
    RefreshRate, SpawnRequest,
};
use pretty_assertions::assert_eq;
use wayland_client::Proxy;

const SECOND_OUTPUT: OutputId = match OutputId::new(2) {
    Some(output) => output,
    None => unreachable!(),
};

const THIRD_OUTPUT: OutputId = match OutputId::new(3) {
    Some(output) => output,
    None => unreachable!(),
};

fn mode(width: u32, height: u32, scale: f64, hertz: u32) -> OutputMode {
    OutputMode {
        size: PixelSize::new(width, height),
        scale: OutputScale::new(scale).expect("the test names a positive scale"),
        refresh: RefreshRate::from_millihertz(hertz * 1_000),
    }
}

#[test]
fn a_session_starts_with_one_output_and_the_snapshot_describes_it() {
    let mut compositor = TestCompositor::new();
    compositor.step();

    let snapshot = compositor.snapshot();
    assert_eq!(snapshot.outputs.len(), 1);
    assert_eq!(snapshot.outputs[0].output, DEFAULT_OUTPUT);
    assert_eq!(snapshot.outputs[0].mode.size, PixelSize::new(2560, 1440));
}

#[test]
fn a_created_output_reaches_the_client_with_the_mode_it_was_asked_for() {
    let mut compositor = TestCompositor::new();
    compositor.send(Command::CreateOutput {
        output: SECOND_OUTPUT,
        mode: mode(1920, 1080, 1.5, 90),
    });
    compositor.step();

    let (stream, _client) = compositor.connect_assigned(SECOND_OUTPUT);
    let mut client = TestClient::from_stream(stream, &mut compositor);
    let outputs = client.bind_outputs(&mut compositor);
    let created = outputs
        .first()
        .and_then(|output| client.driver().output(output))
        .expect("the created output reported its configuration");

    assert_eq!(created.name.as_deref(), Some("lunette-2"));
    assert_eq!(created.size, (1920, 1080));
    // `wl_output.mode` carries millihertz, and `wl_output.scale` carries the
    // fractional mode scale rounded up to a whole number.
    assert_eq!(created.refresh, 90_000);
    assert_eq!(created.scale, 2);
}

#[test]
fn reconfiguring_an_output_tells_the_clients_that_bound_it() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    let outputs = client.bind_outputs(&mut compositor);
    let output = outputs.first().expect("the default output was bound");

    assert_eq!(
        client
            .driver()
            .output(output)
            .expect("the default output reported its configuration")
            .size,
        (2560, 1440)
    );

    compositor.send(Command::ReconfigureOutput {
        output: DEFAULT_OUTPUT,
        mode: mode(3840, 2160, 2.0, 120),
    });
    client.settle(&mut compositor, |driver| {
        driver
            .output(output)
            .is_some_and(|state| state.size == (3840, 2160))
    });

    let state = client
        .driver()
        .output(output)
        .expect("the reconfigured output reported its configuration");
    assert_eq!(state.refresh, 120_000);
    assert_eq!(state.scale, 2);
    // Reconfiguration repeats geometry, mode, scale, and description, but the
    // protocol sends `wl_output.name` once per object.
    assert_eq!(
        client.driver().output_names(output),
        vec!["lunette-1".to_owned()],
        "a mode change re-sends everything but the name"
    );
    assert_eq!(
        state.description.as_deref(),
        Some("lunette virtual display 1 (3840x2160)"),
        "the description carries the mode, and is one of the events that may repeat"
    );
}

#[test]
fn a_destroyed_output_stops_being_advertised() {
    let mut compositor = TestCompositor::new();
    compositor.send(Command::CreateOutput {
        output: SECOND_OUTPUT,
        mode: mode(1920, 1080, 1.0, 60),
    });
    compositor.step();

    let (stream, _client) = compositor.connect_assigned(SECOND_OUTPUT);
    let mut client = TestClient::from_stream(stream, &mut compositor);
    client.settle(&mut compositor, |driver| {
        driver
            .globals
            .iter()
            .any(|global| global.interface == "wl_output")
    });
    let withdrawn = output_global(&client).expect("the client was advertised its own output");

    compositor.send(Command::DestroyOutput {
        output: SECOND_OUTPUT,
    });
    client.settle(&mut compositor, |driver| {
        !driver.globals.iter().any(|global| global.name == withdrawn)
    });

    let snapshot = compositor.snapshot();
    assert_eq!(snapshot.outputs.len(), 1);
    assert_eq!(snapshot.outputs[0].output, DEFAULT_OUTPUT);
}

#[test]
fn destroying_an_output_with_two_clients_on_two_outputs_does_not_cross_them() {
    // Teardown sends `wl_surface.leave` only when the output and surface belong to
    // the same client; pairing resources from different clients aborts the
    // backend.
    let mut compositor = with_three_outputs();
    let (second_stream, _second_client) = compositor.connect_assigned(SECOND_OUTPUT);
    let (third_stream, _third_client) = compositor.connect_assigned(THIRD_OUTPUT);
    let mut second = TestClient::from_stream(second_stream, &mut compositor);
    let mut third = TestClient::from_stream(third_stream, &mut compositor);

    for client in [&mut second, &mut third] {
        drop(client.bind_outputs(&mut compositor));
        client.open_toplevel(&mut compositor);
        client.attach_buffer(&mut compositor, PixelSize::new(320, 240));
    }

    compositor.send(Command::DestroyOutput {
        output: THIRD_OUTPUT,
    });
    compositor.step();
    second.settle_quiet(&mut compositor);
    third.settle_quiet(&mut compositor);

    assert!(
        !second.is_disconnected(),
        "the client on the surviving output is untouched by the other's teardown"
    );
    assert!(
        !third.is_disconnected(),
        "withdrawing an output is not a protocol error against its own client"
    );
}

#[test]
fn destroying_an_output_two_clients_share_does_not_cross_them() {
    // Shared outputs require the same client filter for `wl_output` instances and
    // surfaces; cross-client resource pairs abort the backend during teardown.
    let mut compositor = with_three_outputs();
    let (first_stream, _first_client) = compositor.connect_assigned(THIRD_OUTPUT);
    let (second_stream, _second_client) = compositor.connect_assigned(THIRD_OUTPUT);
    let mut first = TestClient::from_stream(first_stream, &mut compositor);
    let mut second = TestClient::from_stream(second_stream, &mut compositor);

    for client in [&mut first, &mut second] {
        drop(client.bind_outputs(&mut compositor));
        client.open_toplevel(&mut compositor);
        client.attach_buffer(&mut compositor, PixelSize::new(320, 240));
    }

    compositor.send(Command::DestroyOutput {
        output: THIRD_OUTPUT,
    });
    compositor.step();
    first.settle_quiet(&mut compositor);
    second.settle_quiet(&mut compositor);

    assert!(
        !first.is_disconnected(),
        "withdrawing a shared output is not a protocol error against either client"
    );
    assert!(
        !second.is_disconnected(),
        "withdrawing a shared output is not a protocol error against either client"
    );
}

#[test]
fn a_client_whose_output_is_destroyed_falls_back_to_the_default() {
    // Destroying the assigned output clears the assignment before the default
    // output is re-advertised, so the replacement passes the client filter.
    let mut compositor = with_three_outputs();
    let (stream, _client) = compositor.connect_assigned(SECOND_OUTPUT);
    let mut client = TestClient::from_stream(stream, &mut compositor);
    assert_eq!(
        bound_names(&mut client, &mut compositor),
        vec!["lunette-2".to_owned()]
    );
    let withdrawn = output_global(&client).expect("the client was advertised its own output");

    compositor.send(Command::DestroyOutput {
        output: SECOND_OUTPUT,
    });
    // A global removal and replacement can arrive in separate dispatch rounds;
    // wait for the new registry name, not the withdrawn one.
    client.settle(&mut compositor, |driver| {
        driver
            .globals
            .iter()
            .any(|global| global.interface == "wl_output" && global.name != withdrawn)
    });

    assert_eq!(advertised(&client), 1);
    assert!(
        bound_names(&mut client, &mut compositor).contains(&"lunette-1".to_owned()),
        "a client whose output was withdrawn is shown the default one"
    );
}

fn output_global(client: &TestClient) -> Option<u32> {
    client
        .driver()
        .globals
        .iter()
        .find(|global| global.interface == "wl_output")
        .map(|global| global.name)
}

// The default output remains available because unassigned clients, including
// adopted clients, use it.
#[test]
fn the_default_output_refuses_to_be_destroyed() {
    let mut compositor = TestCompositor::new();
    compositor.send(Command::DestroyOutput {
        output: DEFAULT_OUTPUT,
    });

    let mut client = TestClient::connect(&mut compositor);
    client.settle_quiet(&mut compositor);

    assert_eq!(compositor.snapshot().outputs.len(), 1);
    assert_eq!(
        client
            .driver()
            .globals
            .iter()
            .filter(|global| global.interface == "wl_output")
            .count(),
        1
    );
}

/// mpv keeps a scale factor of zero, and asks for a viewport of no size, when it
/// hears that it is on an output before it hears its scale.
#[test]
fn a_surface_is_told_which_output_it_is_on_once_it_has_content() {
    let mut compositor = TestCompositor::new();
    let mut client = TestClient::connect(&mut compositor);
    let outputs = client.bind_outputs(&mut compositor);
    let output = outputs.first().expect("the default output was bound").id();

    client.open_toplevel(&mut compositor);
    client.settle_quiet(&mut compositor);
    let surface = client
        .surface_id()
        .expect("opening a toplevel created a surface");
    assert_eq!(
        client.driver().surface_outputs(&surface),
        [],
        "a surface without content is on no output"
    );

    client.attach_buffer(&mut compositor, PixelSize::new(64, 64));
    client.attach_buffer(&mut compositor, PixelSize::new(80, 64));
    client.settle_quiet(&mut compositor);
    assert_eq!(client.driver().surface_outputs(&surface), [output]);
}

#[test]
fn an_output_bound_later_is_entered_by_a_surface_that_has_content_and_not_by_one_without() {
    for content in [false, true] {
        let mut compositor = TestCompositor::new();
        let mut client = TestClient::connect(&mut compositor);
        client.open_toplevel(&mut compositor);
        if content {
            client.attach_buffer(&mut compositor, PixelSize::new(64, 64));
        }
        let surface = client
            .surface_id()
            .expect("opening a toplevel created a surface");

        let outputs = client.bind_outputs(&mut compositor);
        client.settle_quiet(&mut compositor);

        let output = outputs.first().expect("the default output was bound").id();
        let entered = client.driver().surface_outputs(&surface).contains(&output);
        assert_eq!(entered, content);
    }
}

// Each client receives only its assigned output, or the default output when it
// has no assignment.
fn advertised(client: &TestClient) -> usize {
    client
        .driver()
        .globals
        .iter()
        .filter(|global| global.interface == "wl_output")
        .count()
}

fn with_three_outputs() -> TestCompositor {
    let mut compositor = TestCompositor::new();
    compositor.send(Command::CreateOutput {
        output: SECOND_OUTPUT,
        mode: mode(1920, 1080, 1.0, 60),
    });
    compositor.send(Command::CreateOutput {
        output: THIRD_OUTPUT,
        mode: mode(1280, 720, 2.0, 90),
    });
    compositor.step();
    compositor
}

// Binding follows the same per-client advertisement filter as the registry.
fn bound_names(client: &mut TestClient, compositor: &mut TestCompositor) -> Vec<String> {
    let outputs = client.bind_outputs(compositor);
    let mut names: Vec<String> = outputs
        .iter()
        .filter_map(|output| client.driver().output(output))
        .filter_map(|state| state.name)
        .collect();
    names.sort();
    names
}

#[test]
fn a_client_assigned_one_output_is_advertised_exactly_that_one() {
    let mut compositor = with_three_outputs();
    let (stream, _client) = compositor.connect_assigned(SECOND_OUTPUT);
    let mut client = TestClient::from_stream(stream, &mut compositor);

    assert_eq!(advertised(&client), 1);
    assert_eq!(
        bound_names(&mut client, &mut compositor),
        vec!["lunette-2".to_owned()]
    );
}

#[test]
fn a_client_assigned_none_is_advertised_the_default_output_and_no_other() {
    let mut compositor = with_three_outputs();
    let mut client = TestClient::connect(&mut compositor);
    client.settle_quiet(&mut compositor);

    assert_eq!(advertised(&client), 1);
    assert_eq!(
        bound_names(&mut client, &mut compositor),
        vec!["lunette-1".to_owned()]
    );
}

#[test]
fn two_clients_with_different_assignments_each_see_only_their_own() {
    let mut compositor = with_three_outputs();
    let (first_stream, _first_client) = compositor.connect_assigned(SECOND_OUTPUT);
    let (second_stream, _second_client) = compositor.connect_assigned(THIRD_OUTPUT);
    let mut first = TestClient::from_stream(first_stream, &mut compositor);
    let mut second = TestClient::from_stream(second_stream, &mut compositor);

    assert_eq!(
        bound_names(&mut first, &mut compositor),
        vec!["lunette-2".to_owned()]
    );
    assert_eq!(
        bound_names(&mut second, &mut compositor),
        vec!["lunette-3".to_owned()]
    );
}

#[test]
fn binding_an_output_the_client_was_never_advertised_is_refused() {
    let mut compositor = with_three_outputs();

    // Registry names are shared by clients on one display, so another client's
    // valid output name exercises bind-time filtering, not name parsing.
    let (second_stream, _second) = compositor.connect_assigned(SECOND_OUTPUT);
    let (third_stream, _third) = compositor.connect_assigned(THIRD_OUTPUT);
    let mut client = TestClient::from_stream(second_stream, &mut compositor);
    let mut other = TestClient::from_stream(third_stream, &mut compositor);

    let output_name = |client: &TestClient| {
        client
            .driver()
            .globals
            .iter()
            .find(|global| global.interface == "wl_output")
            .map(|global| global.name)
            .expect("each client was advertised its own output")
    };
    for settling in [&mut client, &mut other] {
        settling.settle(&mut compositor, |driver| {
            driver
                .globals
                .iter()
                .any(|global| global.interface == "wl_output")
        });
    }

    let hidden = output_name(&other);
    assert_ne!(
        hidden,
        output_name(&client),
        "the two clients were assigned different outputs"
    );

    drop(client.bind_output_by_name(hidden, 4));
    client.settle_quiet(&mut compositor);

    assert!(
        client.is_disconnected(),
        "binding an output global the client was never advertised must fail"
    );
    assert!(
        !other.is_disconnected(),
        "the refusal is this client's own; nothing else is torn down"
    );
}

#[test]
fn a_spawn_naming_an_output_shows_its_client_that_output() {
    let mut compositor = with_three_outputs();
    let process = ProcessId::new(1).expect("non-zero");
    compositor.send(Command::Spawn(SpawnRequest {
        process,
        argv: Argv::from_list(vec![OsString::from("sh")]).expect("non-empty"),
        env: Vec::new(),
        cwd: None,
        output: Some(SECOND_OUTPUT),
        xwayland: false,
    }));
    compositor.step();

    compositor.present_spawn_token(0);

    let mut client = TestClient::connect(&mut compositor);

    assert_eq!(advertised(&client), 1);
    assert_eq!(
        bound_names(&mut client, &mut compositor),
        vec!["lunette-2".to_owned()]
    );
    assert_eq!(
        only_window_output(&mut client, &mut compositor),
        SECOND_OUTPUT,
        "the window reports the output its client was assigned"
    );
}

fn only_window_output(client: &mut TestClient, compositor: &mut TestCompositor) -> OutputId {
    client.open_toplevel(compositor);
    client.attach_buffer(compositor, PixelSize::new(320, 240));
    harness::only_window(compositor).output
}

#[test]
fn a_spawn_naming_an_output_that_does_not_exist_falls_back_to_the_default() {
    let mut compositor = TestCompositor::new();
    let process = ProcessId::new(1).expect("non-zero");
    compositor.send(Command::Spawn(SpawnRequest {
        process,
        argv: Argv::from_list(vec![OsString::from("sh")]).expect("non-empty"),
        env: Vec::new(),
        cwd: None,
        output: Some(SECOND_OUTPUT),
        xwayland: false,
    }));
    compositor.step();

    compositor.present_spawn_token(0);

    let mut client = TestClient::connect(&mut compositor);

    assert_eq!(
        bound_names(&mut client, &mut compositor),
        vec!["lunette-1".to_owned()]
    );
}
