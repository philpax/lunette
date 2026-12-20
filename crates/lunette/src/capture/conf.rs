//! Reads the capture toggle from the configuration `conf.luau` resolved.
//!
//! The toggle is a native binding: the native layer reads it here, before any
//! plugin runs, and nothing a plugin does later can rebind it.

use std::fmt;

use lunette_capture::input_capture::{KeyCode, Toggle};
use lunette_lovr::raw;
use mlua::{Lua, Table, Value};

use crate::capture::keys::{from_lovr_name, lovr_name};

/// What `conf.luau` sets for the capture toggle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToggleSetting {
    /// A tap of this key toggles capture.
    Key(KeyCode),
    /// `false`: no key toggles capture. The default key stays reserved, so a
    /// plugin binding cannot take it.
    Disabled,
}

impl ToggleSetting {
    /// The toggle when `conf.luau` does not set one, so a configuration
    /// written before the setting existed keeps an emergency release.
    pub const DEFAULT: Self = Self::Key(KeyCode::RIGHT_CTRL);

    /// The toggle the capture worker recognises.
    #[must_use]
    pub const fn toggle(self) -> Option<Toggle> {
        match self {
            Self::Key(key) => Some(Toggle::new(key)),
            Self::Disabled => None,
        }
    }

    /// The key the binding reserves, which is the default when disabled.
    #[must_use]
    pub const fn reserved_key(self) -> KeyCode {
        match self {
            Self::Key(key) => key,
            Self::Disabled => KeyCode::RIGHT_CTRL,
        }
    }
}

/// Why the configured toggle could not be read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ToggleError {
    /// `t.lunette` or `t.lunette.capture` is not a table.
    NotATable {
        field: &'static str,
    },
    /// `t.lunette.capture.toggle` is neither a LÖVR key name nor `false`.
    NotAKey {
        value: String,
    },
    /// A field the configuration does not define.
    UnknownField {
        table: &'static str,
        field: String,
    },
    Lua(String),
}

impl fmt::Display for ToggleError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("capture toggle: ")?;
        match self {
            Self::NotATable { field } => {
                write!(f, "conf.luau sets {field} to something other than a table")
            }
            Self::NotAKey { value } => write!(
                f,
                "conf.luau sets lunette.capture.toggle to {value}, which is neither a LÖVR key name such as 'rctrl' nor false"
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

impl std::error::Error for ToggleError {}

/// Reads the toggle from LÖVR's resolved configuration.
///
/// # Errors
///
/// [`ToggleError`] when the setting is malformed. The caller keeps the
/// default toggle then, so a mistake in `conf.luau` never removes the
/// emergency release.
pub fn read_toggle(lua: &Lua) -> Result<ToggleSetting, ToggleError> {
    // SAFETY: `exec_raw` protects the registry read and restores the stack. `luax_pushconf`
    // only pushes the resolved configuration; it does not initialise any native module.
    let configuration: Option<Table> = unsafe {
        lua.exec_raw((), |state| raw::luax_pushconf(state.cast()))
            .map_err(|error| ToggleError::Lua(error.to_string()))?
    };
    configuration.map_or(Ok(ToggleSetting::DEFAULT), |configuration| {
        parse(&configuration)
    })
}

/// Reads `lunette.capture.toggle` from a resolved configuration table.
pub(crate) fn parse(configuration: &Table) -> Result<ToggleSetting, ToggleError> {
    let Some(lunette) = subtable(configuration, "lunette", "lunette")? else {
        return Ok(ToggleSetting::DEFAULT);
    };
    reject_unknown(&lunette, "lunette", &["capture"])?;
    let Some(capture) = subtable(&lunette, "capture", "lunette.capture")? else {
        return Ok(ToggleSetting::DEFAULT);
    };
    reject_unknown(&capture, "lunette.capture", &["toggle"])?;
    match capture
        .raw_get::<Value>("toggle")
        .map_err(|error| ToggleError::Lua(error.to_string()))?
    {
        Value::Nil => Ok(ToggleSetting::DEFAULT),
        Value::Boolean(false) => Ok(ToggleSetting::Disabled),
        Value::String(name) => {
            let name = name.to_string_lossy();
            from_lovr_name(&name)
                .map(ToggleSetting::Key)
                .ok_or(ToggleError::NotAKey {
                    value: format!("'{name}'"),
                })
        }
        other => Err(ToggleError::NotAKey {
            value: format!("a {}", other.type_name()),
        }),
    }
}

/// The LÖVR name of the key a setting reserves.
#[must_use]
pub fn key_name(setting: ToggleSetting) -> &'static str {
    lovr_name(setting.reserved_key()).unwrap_or("rctrl")
}

fn subtable(table: &Table, key: &str, field: &'static str) -> Result<Option<Table>, ToggleError> {
    match table
        .raw_get::<Value>(key)
        .map_err(|error| ToggleError::Lua(error.to_string()))?
    {
        Value::Nil => Ok(None),
        Value::Table(table) => Ok(Some(table)),
        _ => Err(ToggleError::NotATable { field }),
    }
}

fn reject_unknown(table: &Table, name: &'static str, known: &[&str]) -> Result<(), ToggleError> {
    for pair in table.pairs::<Value, Value>() {
        let (key, _) = pair.map_err(|error| ToggleError::Lua(error.to_string()))?;
        let field = match &key {
            Value::String(key) => key.to_string_lossy(),
            other => format!("[{}]", other.type_name()),
        };
        if !known.contains(&field.as_str()) {
            return Err(ToggleError::UnknownField { table: name, field });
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

    use pretty_assertions::assert_eq;

    use super::*;

    fn parsed(source: &str) -> Result<ToggleSetting, ToggleError> {
        let lua = Lua::new();
        let configuration: Table = lua.load(source).eval().expect("a configuration table");
        parse(&configuration)
    }

    #[test]
    fn an_unset_toggle_is_right_ctrl() {
        assert_eq!(parsed("return {}"), Ok(ToggleSetting::DEFAULT));
        assert_eq!(
            parsed("return { lunette = {} }"),
            Ok(ToggleSetting::DEFAULT)
        );
        assert_eq!(
            parsed("return { lunette = { capture = {} } }"),
            Ok(ToggleSetting::DEFAULT)
        );
    }

    #[test]
    fn a_key_name_sets_the_toggle() {
        assert_eq!(
            parsed("return { lunette = { capture = { toggle = 'scrolllock' } } }"),
            Ok(ToggleSetting::Key(KeyCode::new(70)))
        );
    }

    #[test]
    fn false_disables_the_toggle_and_keeps_its_input_reserved() {
        let setting = parsed("return { lunette = { capture = { toggle = false } } }");
        assert_eq!(setting, Ok(ToggleSetting::Disabled));
        assert_eq!(ToggleSetting::Disabled.toggle(), None);
        assert_eq!(ToggleSetting::Disabled.reserved_key(), KeyCode::RIGHT_CTRL);
    }

    #[test]
    fn malformed_settings_are_refused_with_their_field() {
        assert_eq!(
            parsed("return { lunette = { capture = { toggle = 'hyper' } } }"),
            Err(ToggleError::NotAKey {
                value: "'hyper'".to_owned()
            })
        );
        assert_eq!(
            parsed("return { lunette = { capture = { toggle = true } } }"),
            Err(ToggleError::NotAKey {
                value: "a boolean".to_owned()
            })
        );
        assert_eq!(
            parsed("return { lunette = 1 }"),
            Err(ToggleError::NotATable { field: "lunette" })
        );
        assert_eq!(
            parsed("return { lunette = { capture = { toggel = 'rctrl' } } }"),
            Err(ToggleError::UnknownField {
                table: "lunette.capture",
                field: "toggel".to_owned()
            })
        );
    }
}
