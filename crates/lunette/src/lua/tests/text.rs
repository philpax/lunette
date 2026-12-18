//! Exercises grapheme boundaries through the production native module.

use mlua::Function;
use pretty_assertions::assert_eq;
use proptest::{
    prelude::*,
    test_runner::{Config, RngSeed, TestRunner},
};

use super::*;

#[test]
fn text_boundaries_cluster_cases() {
    let session = session(Vec::new());
    let lua = lua(&session);
    let boundaries = text_boundaries_function(&lua);

    for (text, expected) in [
        ("", vec![1]),
        ("e\u{301}x", vec![1, 4, 5]),
        ("\r\n", vec![1, 3]),
        ("👩‍👩‍👧‍👦x", vec![1, 26, 27]),
        ("🇳🇿🇨🇦🇺", vec![1, 9, 17, 21]),
    ] {
        assert_eq!(
            boundaries
                .call::<Vec<usize>>(text)
                .expect("valid UTF-8 is segmented"),
            expected,
            "text: {text:?}"
        );
    }
}

#[test]
fn text_boundaries_reject_invalid_utf8_at_the_native_boundary() {
    let session = session(Vec::new());
    let lua = lua(&session);
    let boundaries = text_boundaries_function(&lua);

    for bytes in [&b"\xff"[..], &b"\xf0\x9f\x91"[..]] {
        let text = lua
            .create_string(bytes)
            .expect("Lua strings preserve bytes");
        let error = boundaries
            .call::<Vec<usize>>(text)
            .expect_err("invalid UTF-8 is rejected rather than repaired")
            .to_string();
        assert!(error.contains("textBoundaries"), "error: {error}");
        assert!(error.to_lowercase().contains("utf-8"), "error: {error}");
    }
}

/// The Lua state is built once, because `textBoundaries` keeps nothing between calls.
#[test]
fn text_boundaries_partition_utf8_without_changing_any_bytes() {
    let session = session(Vec::new());
    let lua = lua(&session);
    let boundaries = text_boundaries_function(&lua);
    let mut runner = TestRunner::new(Config {
        cases: 256,
        failure_persistence: None,
        rng_seed: RngSeed::Fixed(0x7465_7874_6279_7465),
        ..Config::default()
    });

    runner
        .run(
            &prop::collection::vec(any::<char>(), 0..256),
            |characters| {
                let text: String = characters.into_iter().collect();
                let offsets = boundaries
                    .call::<Vec<usize>>(text.as_str())
                    .expect("valid UTF-8 is segmented");

                prop_assert_eq!(offsets.first(), Some(&1));
                prop_assert_eq!(offsets.last(), Some(&(text.len() + 1)));
                prop_assert!(offsets.windows(2).all(|pair| pair[0] < pair[1]));
                let valid_offsets = offsets.iter().all(|offset| {
                    (1..=text.len() + 1).contains(offset) && text.is_char_boundary(offset - 1)
                });
                prop_assert!(valid_offsets);

                let slices: Vec<&str> = offsets
                    .windows(2)
                    .map(|pair| &text[pair[0] - 1..pair[1] - 1])
                    .collect();
                prop_assert_eq!(slices.concat(), text);
                Ok(())
            },
        )
        .expect("every generated text partitions at its boundaries");
}

fn text_boundaries_function(lua: &Lua) -> Function {
    run(lua, "return lunette.textBoundaries")
}
