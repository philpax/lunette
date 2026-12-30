//! The environment a scan reads, and what it resolves to.

use std::{
    ffi::{OsStr, OsString},
    path::PathBuf,
};

use crate::applications::locale::Locale;

/// The environment values that decide which applications are listed. Only the entry point reads the
/// environment, so they arrive as they were found.
#[derive(Debug, Default, Clone)]
pub struct Environment {
    /// `$XDG_DATA_HOME`.
    pub data_home: Option<OsString>,
    /// `$HOME`.
    pub home: Option<OsString>,
    /// `$XDG_DATA_DIRS`.
    pub data_dirs: Option<OsString>,
    /// `$LC_ALL`.
    pub lc_all: Option<OsString>,
    /// `$LC_MESSAGES`.
    pub lc_messages: Option<OsString>,
    /// `$LANG`.
    pub lang: Option<OsString>,
    /// `$XDG_CURRENT_DESKTOP`.
    pub current_desktop: Option<OsString>,
    /// `$PATH`.
    pub path: Option<OsString>,
}

/// Where a scan looks and what it keeps.
#[derive(Debug)]
pub(super) struct ScanSettings {
    /// The `applications` directories, in order of precedence.
    pub directories: Vec<PathBuf>,
    pub locale: Locale,
    pub desktops: Vec<String>,
    /// The directories `TryExec` searches for a bare program name.
    pub search_path: Vec<PathBuf>,
}

/// What `$XDG_DATA_DIRS` means when it is unset or empty.
const DEFAULT_DATA_DIRS: &str = "/usr/local/share:/usr/share";

impl ScanSettings {
    pub(super) fn new(environment: &Environment) -> Self {
        // The base directory specification has relative paths ignored.
        let data_home = absolute(environment.data_home.as_deref()).or_else(|| {
            absolute(environment.home.as_deref()).map(|home| home.join(".local").join("share"))
        });
        let data_dirs =
            set(environment.data_dirs.as_deref()).unwrap_or_else(|| OsStr::new(DEFAULT_DATA_DIRS));
        let directories = data_home
            .into_iter()
            .chain(std::env::split_paths(data_dirs).filter(|path| path.is_absolute()))
            .map(|data| data.join("applications"))
            .collect();

        let locale = [
            &environment.lc_all,
            &environment.lc_messages,
            &environment.lang,
        ]
        .into_iter()
        .find_map(|value| set(value.as_deref()))
        .map(|value| Locale::parse(&value.to_string_lossy()))
        .unwrap_or_default();

        let desktops = environment
            .current_desktop
            .as_deref()
            .map(|value| {
                value
                    .to_string_lossy()
                    .split(':')
                    .filter(|name| !name.is_empty())
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default();

        let search_path = set(environment.path.as_deref())
            .map(|path| {
                std::env::split_paths(path)
                    .filter(|path| path.is_absolute())
                    .collect()
            })
            .unwrap_or_default();

        Self {
            directories,
            locale,
            desktops,
            search_path,
        }
    }
}

fn set(value: Option<&OsStr>) -> Option<&OsStr> {
    value.filter(|value| !value.is_empty())
}

fn absolute(value: Option<&OsStr>) -> Option<PathBuf> {
    value.map(PathBuf::from).filter(|path| path.is_absolute())
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    fn value(value: &str) -> Option<OsString> {
        Some(value.into())
    }

    fn directories(environment: &Environment) -> Vec<PathBuf> {
        ScanSettings::new(environment).directories
    }

    #[test]
    fn data_directories_default_as_the_base_directory_specification_says() {
        let paths = |paths: &[&str]| paths.iter().map(PathBuf::from).collect::<Vec<_>>();
        let defaults = Environment {
            home: value("/home/user"),
            data_home: value("relative"),
            data_dirs: value(""),
            ..Environment::default()
        };
        assert_eq!(
            directories(&defaults),
            paths(&[
                "/home/user/.local/share/applications",
                "/usr/local/share/applications",
                "/usr/share/applications",
            ]),
        );
        let named = Environment {
            data_home: value("/data"),
            data_dirs: value("/one:relative::/two"),
            ..defaults
        };
        assert_eq!(
            directories(&named),
            paths(&[
                "/data/applications",
                "/one/applications",
                "/two/applications"
            ]),
        );
    }

    #[test]
    fn the_first_set_locale_variable_names_the_locale() {
        let settings = ScanSettings::new(&Environment {
            lc_all: value(""),
            lc_messages: value("de_DE.UTF-8"),
            lang: value("fr_FR.UTF-8"),
            ..Environment::default()
        });
        assert_eq!(settings.locale.rank(Some("de")), Some(1));
        assert_eq!(settings.locale.rank(Some("fr")), None);
    }
}
