//! Reads the host's applications through the production native module.

use std::time::{Duration, Instant};

use mlua::Table;
use pretty_assertions::assert_eq;

use super::*;
use crate::applications::{ApplicationCatalog, Environment, fake::FakeFilesystem};

#[test]
fn applications_are_empty_without_a_scanner() {
    let session = session(Vec::new());
    let lua = lua(&session);
    let count: usize = lua
        .load("return #lunette.applications()")
        .eval()
        .expect("the call answers");
    assert_eq!(count, 0);
}

#[test]
fn applications_reach_lua_from_the_scanner() {
    let session = session(Vec::new());
    let lua = lua(&session);
    let filesystem = FakeFilesystem::default().application(
        "/data/applications/editor.desktop",
        "Editor",
        "Categories=Utility;\nTerminal=true\nPath=/srv\n",
    );
    let environment = Environment {
        data_home: Some("/data".into()),
        data_dirs: Some("/none".into()),
        ..Environment::default()
    };
    session.attach_applications(
        ApplicationCatalog::with_filesystem(filesystem, &environment).expect("the thread starts"),
    );

    let deadline = Instant::now() + Duration::from_secs(10);
    let listed: Table = loop {
        let listed: Table = lua
            .load("return lunette.applications()")
            .eval()
            .expect("the call answers");
        if listed.raw_len() > 0 {
            break listed;
        }
        assert!(Instant::now() < deadline, "no scan finished");
        std::thread::yield_now();
    };

    lua.globals().set("listed", listed).expect("a global");
    let described: String = lua
        .load(
            "local a = listed[1] \
             return `{#listed} {a.id} {a.name} {table.concat(a.argv, ' ')} \
             {table.concat(a.categories, ' ')} {a.terminal} {a.directory}`",
        )
        .eval()
        .expect("the record's fields");
    assert_eq!(described, "1 editor Editor run Utility true /srv");
}
