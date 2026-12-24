//! Reads the capture settings from the configuration `conf.luau` resolved.
//!
//! The chord is a native binding: the native layer reads it here, before any
//! plugin runs, and nothing a plugin does later can rebind it.

use std::fmt;

use lunette_capture::input_capture::{CaptureSettings, Chord};
use lunette_lovr::raw;
use mlua::{Lua, Table, Value};

use crate::capture::keys::from_lovr_name;

/// Why the capture settings could not be read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SettingsError {
    /// `t.lunette` or `t.lunette.capture` is not a table.
    NotATable {
        field: &'static str,
    },
    /// `t.lunette.capture.chord` is not a list with a key.
    NotAChord {
        value: String,
    },
    /// An entry of the chord is not a LÖVR key name.
    NotAKey {
        value: String,
    },
    /// The chord names one key twice, or both sides of a modifier.
    Repeated,
    /// `t.lunette.capture.listen` is not a boolean.
    NotABoolean {
        value: &'static str,
    },
    /// A field the configuration does not define.
    UnknownField {
        table: &'static str,
        field: String,
    },
    Lua(String),
}

impl fmt::Display for SettingsError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("capture settings: ")?;
        match self {
            Self::NotATable { field } => {
                write!(f, "conf.luau sets {field} to something other than a table")
            }
            Self::NotAChord { value } => write!(
                f,
                "conf.luau sets lunette.capture.chord to {value}, which is not a list of LÖVR key names such as {{ 'lgui', 'lshift', 'escape' }}"
            ),
            Self::NotAKey { value } => write!(
                f,
                "conf.luau names {value} in lunette.capture.chord, which is not a LÖVR key name such as 'escape'"
            ),
            Self::Repeated => write!(
                f,
                "conf.luau names a key of lunette.capture.chord twice; either side of a modifier names both"
            ),
            Self::NotABoolean { value } => write!(
                f,
                "conf.luau sets lunette.capture.listen to a {value}, which is neither true nor false"
            ),
            Self::UnknownField { table, field } => {
                write!(f, "conf.luau sets {table}.{field}, which is not a setting")
            }
            Self::Lua(message) => {
                write!(f, "the resolved configuration could not be read: {message}")
            }
        }
    }
}

impl std::error::Error for SettingsError {}

impl From<mlua::Error> for SettingsError {
    fn from(error: mlua::Error) -> Self {
        Self::Lua(error.to_string())
    }
}

/// Reads the settings from LÖVR's resolved configuration.
///
/// # Errors
///
/// [`SettingsError`] when a setting is malformed. The caller keeps the
/// defaults then, so a mistake in `conf.luau` never removes the emergency
/// release.
pub fn read_settings(lua: &Lua) -> Result<CaptureSettings, SettingsError> {
    // SAFETY: `exec_raw` protects the registry read and restores the stack. `luax_pushconf`
    // only pushes the resolved configuration; it does not initialise any native module.
    let configuration: Option<Table> =
        unsafe { lua.exec_raw((), |state| raw::luax_pushconf(state.cast()))? };
    configuration.map_or(Ok(CaptureSettings::default()), |configuration| {
        parse(&configuration)
    })
}

/// Reads `lunette.capture` from a resolved configuration table.
pub(crate) fn parse(configuration: &Table) -> Result<CaptureSettings, SettingsError> {
    let mut settings = CaptureSettings::default();
    let Some(lunette) = subtable(configuration, "lunette", "lunette")? else {
        return Ok(settings);
    };
    reject_unknown(&lunette, "lunette", &["capture"])?;
    let Some(capture) = subtable(&lunette, "capture", "lunette.capture")? else {
        return Ok(settings);
    };
    reject_unknown(&capture, "lunette.capture", &["chord", "listen"])?;
    match capture.raw_get::<Value>("chord")? {
        Value::Nil => {}
        chord => settings.chord = parse_chord(&chord)?,
    }
    match capture.raw_get::<Value>("listen")? {
        Value::Nil => {}
        Value::Boolean(listen) => settings.listen = listen,
        other => {
            return Err(SettingsError::NotABoolean {
                value: other.type_name(),
            });
        }
    }
    Ok(settings)
}

fn parse_chord(value: &Value) -> Result<Chord, SettingsError> {
    let not_a_chord = |value: &str| SettingsError::NotAChord {
        value: value.to_owned(),
    };
    let Value::Table(list) = value else {
        return Err(not_a_chord(&format!("a {}", value.type_name())));
    };
    let mut keys = Vec::new();
    for entry in list.sequence_values::<Value>() {
        keys.push(match entry? {
            Value::String(name) => {
                let name = name.to_string_lossy();
                from_lovr_name(&name).ok_or(SettingsError::NotAKey {
                    value: format!("'{name}'"),
                })?
            }
            other => {
                return Err(SettingsError::NotAKey {
                    value: format!("a {}", other.type_name()),
                });
            }
        });
    }
    if list.pairs::<Value, Value>().count() != keys.len() {
        return Err(not_a_chord("a table with named fields"));
    }
    let named = keys.len();
    let chord = Chord::new(keys).ok_or_else(|| not_a_chord("an empty list"))?;
    if chord.keys().len() != named {
        return Err(SettingsError::Repeated);
    }
    Ok(chord)
}

fn subtable(table: &Table, key: &str, field: &'static str) -> Result<Option<Table>, SettingsError> {
    match table.raw_get::<Value>(key)? {
        Value::Nil => Ok(None),
        Value::Table(table) => Ok(Some(table)),
        _ => Err(SettingsError::NotATable { field }),
    }
}

fn reject_unknown(table: &Table, name: &'static str, known: &[&str]) -> Result<(), SettingsError> {
    for pair in table.pairs::<Value, Value>() {
        let (key, _) = pair?;
        let field = match &key {
            Value::String(key) => key.to_string_lossy(),
            other => format!("[{}]", other.type_name()),
        };
        if !known.contains(&field.as_str()) {
            return Err(SettingsError::UnknownField { table: name, field });
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #![expect(
        clippy::expect_used,
        reason = "a failed expectation is how a test reports a failure; the ban is on production code"
    )]

    use lunette_capture::input_capture::KeyCode;
    use pretty_assertions::assert_eq;

    use super::*;

    fn parsed(source: &str) -> Result<CaptureSettings, SettingsError> {
        let lua = Lua::new();
        let configuration: Table = lua.load(source).eval().expect("a configuration table");
        parse(&configuration)
    }

    fn capture(fields: &str) -> Result<CaptureSettings, SettingsError> {
        parsed(&format!(
            "return {{ lunette = {{ capture = {{ {fields} }} }} }}"
        ))
    }

    #[test]
    fn unset_settings_are_the_defaults_which_do_not_listen() {
        for source in [
            "return {}",
            "return { lunette = {} }",
            "return { lunette = { capture = {} } }",
        ] {
            assert_eq!(parsed(source), Ok(CaptureSettings::default()), "{source}");
        }
        assert!(!CaptureSettings::default().listen);
    }

    #[test]
    fn a_list_of_key_names_sets_the_chord_and_a_boolean_makes_capture_listen() {
        assert_eq!(
            capture("chord = { 'rctrl', 'scrolllock' }, listen = true"),
            Ok(CaptureSettings {
                chord: Chord::new([KeyCode::LEFT_CTRL, KeyCode::new(70)]).expect("a chord"),
                listen: true,
            })
        );
    }

    #[test]
    fn malformed_settings_are_refused_with_what_is_wrong() {
        let not_a_chord = |value: &str| {
            Err(SettingsError::NotAChord {
                value: value.to_owned(),
            })
        };
        let not_a_key = |value: &str| {
            Err(SettingsError::NotAKey {
                value: value.to_owned(),
            })
        };
        for (fields, error) in [
            ("chord = false", not_a_chord("a boolean")),
            ("chord = 'escape'", not_a_chord("a string")),
            ("chord = {}", not_a_chord("an empty list")),
            (
                "chord = { 'escape', key = 'a' }",
                not_a_chord("a table with named fields"),
            ),
            ("chord = { 'hyper' }", not_a_key("'hyper'")),
            ("chord = { 1 }", not_a_key("a integer")),
            (
                "chord = { 'lshift', 'rshift' }",
                Err(SettingsError::Repeated),
            ),
            (
                "listen = 'yes'",
                Err(SettingsError::NotABoolean { value: "string" }),
            ),
            (
                "toggle = 'rctrl'",
                Err(SettingsError::UnknownField {
                    table: "lunette.capture",
                    field: "toggle".to_owned(),
                }),
            ),
        ] {
            assert_eq!(capture(fields), error, "{fields}");
        }
        assert_eq!(
            parsed("return { lunette = 1 }"),
            Err(SettingsError::NotATable { field: "lunette" })
        );
    }
}
