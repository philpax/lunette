//! Reads the `[Desktop Entry]` group of a desktop entry file.

use std::{collections::HashMap, error, fmt};

use crate::applications::{
    exec::{ExecError, command_line},
    locale::Locale,
};

/// An entry that describes an application a menu shows.
#[derive(Debug)]
pub(super) struct DesktopEntry {
    pub name: String,
    pub argv: Vec<String>,
    pub categories: Vec<String>,
    pub terminal: bool,
    pub directory: Option<String>,
    /// The program whose absence means the application is not installed.
    pub try_exec: Option<String>,
    only_show_in: Option<Vec<String>>,
    not_show_in: Vec<String>,
}

impl DesktopEntry {
    /// Whether the desktops of `XDG_CURRENT_DESKTOP` may show the entry. The first desktop that
    /// either list names decides.
    pub(super) fn shown_in(&self, desktops: &[String]) -> bool {
        for desktop in desktops {
            if self
                .only_show_in
                .as_ref()
                .is_some_and(|only| only.contains(desktop))
            {
                return true;
            }
            if self.not_show_in.contains(desktop) {
                return false;
            }
        }
        self.only_show_in.is_none()
    }
}

/// Why a file that should describe an application cannot.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum EntryError {
    NoGroup,
    MissingKey(&'static str),
    Exec(ExecError),
}

impl fmt::Display for EntryError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoGroup => formatter.write_str("desktop entry: no [Desktop Entry] group"),
            Self::MissingKey(key) => write!(formatter, "desktop entry: no {key}"),
            Self::Exec(cause) => write!(formatter, "desktop entry: {cause}"),
        }
    }
}

impl error::Error for EntryError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Exec(cause) => Some(cause),
            Self::NoGroup | Self::MissingKey(_) => None,
        }
    }
}

/// Parses an entry. Answers `None` for one that is valid and deliberately not listed: another type,
/// `NoDisplay`, or `Hidden`.
pub(super) fn parse(text: &str, locale: &Locale) -> Result<Option<DesktopEntry>, EntryError> {
    let mut group = Group::read(text, locale)?;
    if group.string("Type").as_deref() != Some("Application")
        || group.boolean("NoDisplay")
        || group.boolean("Hidden")
    {
        return Ok(None);
    }

    let name = group
        .name
        .take()
        .filter(|name| !name.is_empty())
        .ok_or(EntryError::MissingKey("Name"))?;
    let exec = group
        .values
        .get("Exec")
        .map(|value| unescape(value))
        .ok_or(EntryError::MissingKey("Exec"))?;
    let argv = command_line(&exec, &name).map_err(EntryError::Exec)?;

    Ok(Some(DesktopEntry {
        argv,
        categories: group
            .values
            .get("Categories")
            .map_or_else(Vec::new, |v| list(v)),
        terminal: group.boolean("Terminal"),
        directory: group.string("Path").filter(|path| !path.is_empty()),
        try_exec: group.string("TryExec").filter(|path| !path.is_empty()),
        only_show_in: group.values.get("OnlyShowIn").map(|v| list(v)),
        not_show_in: group
            .values
            .get("NotShowIn")
            .map_or_else(Vec::new, |v| list(v)),
        name,
    }))
}

/// The raw values of the `[Desktop Entry]` group.
struct Group<'a> {
    values: HashMap<&'a str, &'a str>,
    /// `Name` in the best form the locale accepts.
    name: Option<String>,
}

impl<'a> Group<'a> {
    fn read(text: &'a str, locale: &Locale) -> Result<Self, EntryError> {
        let mut values = HashMap::new();
        let mut name: Option<(usize, &str)> = None;
        let mut found = false;
        let mut inside = false;

        for line in text.lines() {
            let line = line.trim_start();
            if line.starts_with('#') {
                continue;
            }
            if let Some(header) = line.strip_prefix('[') {
                inside = header.trim_end() == "Desktop Entry]";
                found |= inside;
                continue;
            }
            let Some((key, value)) = line.split_once('=').filter(|_| inside) else {
                continue;
            };
            let (key, value) = (key.trim_end(), value.trim_start());
            let (key, suffix) = match key.split_once('[') {
                Some((key, suffix)) => match suffix.strip_suffix(']') {
                    Some(suffix) => (key, Some(suffix)),
                    // A key with an unclosed suffix names nothing.
                    None => continue,
                },
                None => (key, None),
            };
            if key == "Name" {
                if let Some(rank) = locale.rank(suffix)
                    && name.is_none_or(|(best, _)| rank <= best)
                {
                    name = Some((rank, value));
                }
            } else if suffix.is_none() {
                values.insert(key, value);
            }
        }

        if !found {
            return Err(EntryError::NoGroup);
        }
        Ok(Self {
            values,
            name: name.map(|(_, value)| unescape(value)),
        })
    }

    fn string(&self, key: &str) -> Option<String> {
        self.values.get(key).map(|value| unescape(value))
    }

    fn boolean(&self, key: &str) -> bool {
        self.values
            .get(key)
            .is_some_and(|value| value.trim_end() == "true")
    }
}

/// Undoes the escapes of a string value. An unknown escape stays as written, for `Exec` to read.
fn unescape(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut characters = value.chars();
    while let Some(character) = characters.next() {
        if character != '\\' {
            out.push(character);
            continue;
        }
        match characters.next() {
            Some('s') => out.push(' '),
            Some('n') => out.push('\n'),
            Some('t') => out.push('\t'),
            Some('r') => out.push('\r'),
            Some('\\') => out.push('\\'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => out.push('\\'),
        }
    }
    out
}

/// Splits a list value on unescaped semicolons and drops the empty items.
fn list(value: &str) -> Vec<String> {
    let mut items = Vec::new();
    let mut item = String::new();
    let mut characters = value.chars();
    while let Some(character) = characters.next() {
        match character {
            ';' => items.push(std::mem::take(&mut item)),
            '\\' => match characters.next() {
                Some(';') => item.push(';'),
                Some(other) => {
                    item.push('\\');
                    item.push(other);
                }
                None => item.push('\\'),
            },
            other => item.push(other),
        }
    }
    items.push(item);
    items
        .iter()
        .map(|item| unescape(item))
        .filter(|item| !item.is_empty())
        .collect()
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    const EDITOR: &str = "\
# A comment.
[Desktop Entry]
Type = Application
Name=Editor
Name[de]=Bearbeiter
Name[de_AT]=Schreiber
Name[fr]=Éditeur
Exec=editor --name %c %F
Categories=Utility;;Text\\;Tools;
Terminal=true
Path=/srv/work

[Desktop Action new]
Name=New window
Exec=editor --new
";

    fn listed(text: &str, locale: &str) -> DesktopEntry {
        parse(text, &Locale::parse(locale))
            .expect("a valid entry")
            .expect("a listed entry")
    }

    #[test]
    fn an_application_reads_its_own_group_in_the_locale() {
        let entry = listed(EDITOR, "de_AT.UTF-8");
        assert_eq!(entry.name, "Schreiber");
        assert_eq!(entry.argv, ["editor", "--name", "Schreiber"]);
        assert_eq!(entry.categories, ["Utility", "Text;Tools"]);
        assert!(entry.terminal);
        assert_eq!(entry.directory.as_deref(), Some("/srv/work"));
        assert_eq!(listed(EDITOR, "de_CH").name, "Bearbeiter");
        assert_eq!(listed(EDITOR, "nl_NL").name, "Editor");
    }

    #[test]
    fn entries_that_are_not_shown_are_not_errors() {
        for text in [
            "[Desktop Entry]\nType=Link\nName=Docs\n",
            "[Desktop Entry]\nType=Application\nName=A\nExec=a\nNoDisplay=true\n",
            "[Desktop Entry]\nType=Application\nHidden=true\n",
        ] {
            assert!(
                matches!(parse(text, &Locale::default()), Ok(None)),
                "{text:?}"
            );
        }
    }

    #[test]
    fn broken_entries_are_errors() {
        for (text, error) in [
            ("", EntryError::NoGroup),
            (
                "[Desktop Entry]\nType=Application\nExec=a\n",
                EntryError::MissingKey("Name"),
            ),
            (
                "[Desktop Entry]\nType=Application\nName=A\n",
                EntryError::MissingKey("Exec"),
            ),
            (
                "[Desktop Entry]\nType=Application\nName=A\nExec=%U\n",
                EntryError::Exec(ExecError::Empty),
            ),
        ] {
            assert_eq!(
                parse(text, &Locale::default()).err(),
                Some(error),
                "{text:?}"
            );
        }
    }

    #[test]
    fn the_first_named_desktop_decides_where_an_entry_is_shown() {
        let entry = |keys: &str| {
            listed(
                &format!("[Desktop Entry]\nType=Application\nName=A\nExec=a\n{keys}"),
                "C",
            )
        };
        let desktops = ["niri".to_owned(), "GNOME".to_owned()];
        assert!(entry("").shown_in(&desktops));
        assert!(entry("OnlyShowIn=GNOME;\n").shown_in(&desktops));
        assert!(!entry("OnlyShowIn=KDE;\n").shown_in(&desktops));
        assert!(!entry("OnlyShowIn=KDE;\n").shown_in(&[]));
        assert!(!entry("NotShowIn=GNOME;\n").shown_in(&desktops));
        assert!(entry("OnlyShowIn=niri;\nNotShowIn=GNOME;\n").shown_in(&desktops));
    }
}
