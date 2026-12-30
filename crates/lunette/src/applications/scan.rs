//! Linux-only: reads Unix permission bits. Walks the `applications` directories and builds the list.

use std::{
    collections::HashSet,
    ffi::OsString,
    fs::{self, File},
    io::{self, Read},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
};

use tracing::debug;

use crate::applications::{Application, entry, environment::ScanSettings};

/// What a scan asks of the filesystem. Symlinks are followed throughout, because NixOS links every
/// entry into the store.
pub(crate) trait Filesystem {
    fn list(&self, directory: &Path) -> io::Result<Vec<Listed>>;
    fn read(&self, file: &Path) -> io::Result<String>;
    fn is_executable(&self, file: &Path) -> bool;
}

/// A name in a directory, and what it resolves to.
#[derive(Debug)]
pub(crate) struct Listed {
    pub name: OsString,
    pub kind: Kind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Kind {
    File,
    Directory,
}

/// The host's filesystem.
#[derive(Debug)]
pub(super) struct SystemFilesystem;

/// A desktop entry is a few kilobytes, so a larger file is something else.
const MAXIMUM_ENTRY_BYTES: u64 = 1024 * 1024;

impl Filesystem for SystemFilesystem {
    fn list(&self, directory: &Path) -> io::Result<Vec<Listed>> {
        Ok(fs::read_dir(directory)?
            .filter_map(|entry| {
                let entry = entry.ok()?;
                let mut kind = entry.file_type().ok()?;
                if kind.is_symlink() {
                    // A dangling link names nothing, so it shadows no entry of its id.
                    kind = fs::metadata(entry.path()).ok()?.file_type();
                }
                // Anything else, such as a pipe, can block a read forever.
                let kind = if kind.is_dir() {
                    Kind::Directory
                } else if kind.is_file() {
                    Kind::File
                } else {
                    return None;
                };
                Some(Listed {
                    name: entry.file_name(),
                    kind,
                })
            })
            .collect())
    }

    fn read(&self, file: &Path) -> io::Result<String> {
        let mut text = String::new();
        File::open(file)?
            .take(MAXIMUM_ENTRY_BYTES + 1)
            .read_to_string(&mut text)?;
        if text.len() as u64 > MAXIMUM_ENTRY_BYTES {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "applications: the entry is too large",
            ));
        }
        Ok(text)
    }

    fn is_executable(&self, file: &Path) -> bool {
        fs::metadata(file)
            .is_ok_and(|metadata| metadata.is_file() && metadata.permissions().mode() & 0o111 != 0)
    }
}

/// Lists the applications, sorted by name. A directory or entry that cannot be read is left out.
/// Setting `cancelled` ends the scan early, with a partial list.
pub(super) fn scan(
    filesystem: &dyn Filesystem,
    settings: &ScanSettings,
    cancelled: &AtomicBool,
) -> Vec<Application> {
    let mut walk = Walk {
        filesystem,
        settings,
        cancelled,
        seen: HashSet::new(),
        found: Vec::new(),
    };
    for directory in &settings.directories {
        walk.directory(directory, "", 0);
    }
    let mut found = walk.found;
    found.sort_by_cached_key(|application| {
        (application.name.to_lowercase(), application.id.clone())
    });
    found
}

/// Bounds the descent, because a symlink can point back at its own ancestor.
const MAXIMUM_DEPTH: u32 = 8;

struct Walk<'a> {
    filesystem: &'a dyn Filesystem,
    settings: &'a ScanSettings,
    cancelled: &'a AtomicBool,
    /// The ids already claimed by a directory of higher precedence, whether or not listed.
    seen: HashSet<String>,
    found: Vec<Application>,
}

impl Walk<'_> {
    /// Reads one directory, whose ids all start with `prefix`.
    fn directory(&mut self, path: &Path, prefix: &str, depth: u32) {
        let mut listed = match self.filesystem.list(path) {
            Ok(listed) => listed,
            Err(error) => {
                if error.kind() != io::ErrorKind::NotFound {
                    debug!(path = %path.display(), %error, "applications: a directory is unreadable");
                }
                return;
            }
        };
        listed.sort_unstable_by(|left, right| left.name.cmp(&right.name));

        for item in listed {
            if self.cancelled.load(Ordering::Relaxed) {
                return;
            }
            let child = path.join(&item.name);
            let Some(name) = item.name.to_str() else {
                debug!(path = %child.display(), "applications: a name is not UTF-8");
                continue;
            };
            match item.kind {
                Kind::Directory if depth < MAXIMUM_DEPTH => {
                    self.directory(&child, &format!("{prefix}{name}-"), depth + 1);
                }
                Kind::Directory => {}
                Kind::File => {
                    if let Some(stem) = name.strip_suffix(".desktop") {
                        self.entry(&child, format!("{prefix}{stem}"));
                    }
                }
            }
        }
    }

    fn entry(&mut self, path: &Path, id: String) {
        if !self.seen.insert(id.clone()) {
            return;
        }
        let text = match self.filesystem.read(path) {
            Ok(text) => text,
            Err(error) => {
                debug!(path = %path.display(), %error, "applications: an entry is unreadable");
                return;
            }
        };
        let entry = match entry::parse(&text, &self.settings.locale) {
            Ok(Some(entry)) => entry,
            Ok(None) => return,
            Err(error) => {
                debug!(path = %path.display(), %error, "applications: an entry is invalid");
                return;
            }
        };
        if !entry.shown_in(&self.settings.desktops)
            || entry
                .try_exec
                .as_deref()
                .is_some_and(|program| !self.installed(program))
        {
            return;
        }
        self.found.push(Application {
            id,
            name: entry.name,
            argv: entry.argv,
            categories: entry.categories,
            terminal: entry.terminal,
            directory: entry.directory,
        });
    }

    /// Whether `TryExec` names an executable, by path or on the search path.
    fn installed(&self, program: &str) -> bool {
        let program = PathBuf::from(program);
        if program.is_absolute() {
            return self.filesystem.is_executable(&program);
        }
        self.settings
            .search_path
            .iter()
            .any(|directory| self.filesystem.is_executable(&directory.join(&program)))
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::applications::{Environment, fake::FakeFilesystem};

    fn settings() -> ScanSettings {
        ScanSettings::new(&Environment {
            data_home: Some("/home".into()),
            data_dirs: Some("/missing:/system".into()),
            current_desktop: Some("niri".into()),
            path: Some("/bin".into()),
            ..Environment::default()
        })
    }

    fn listed(filesystem: &FakeFilesystem) -> Vec<(String, String)> {
        scan(filesystem, &settings(), &AtomicBool::new(false))
            .into_iter()
            .map(|application| (application.id, application.name))
            .collect()
    }

    fn pair(id: &str, name: &str) -> (String, String) {
        (id.to_owned(), name.to_owned())
    }

    #[test]
    fn the_first_directory_with_an_id_wins_and_ids_name_subdirectories() {
        let filesystem = FakeFilesystem::default()
            .application("/home/applications/editor.desktop", "zed", "")
            .application("/home/applications/gone.desktop", "Gone", "Hidden=true\n")
            .file("/home/applications/broken.desktop", "not an entry")
            .file("/home/applications/notes.txt", "")
            .application("/system/applications/editor.desktop", "Old editor", "")
            .application("/system/applications/gone.desktop", "Gone", "")
            .application("/system/applications/broken.desktop", "Broken", "")
            .application("/system/applications/kde/viewer.desktop", "Viewer", "");

        assert_eq!(
            listed(&filesystem),
            [pair("kde-viewer", "Viewer"), pair("editor", "zed")],
        );
    }

    #[test]
    fn entries_for_other_desktops_or_missing_programs_are_left_out() {
        let filesystem = FakeFilesystem::default()
            .executable("/bin/present")
            .file("/bin/plain", "")
            .executable("/opt/tool")
            .application("/system/applications/a.desktop", "a", "TryExec=present\n")
            .application("/system/applications/b.desktop", "b", "TryExec=/opt/tool\n")
            .application("/system/applications/c.desktop", "c", "TryExec=absent\n")
            .application("/system/applications/d.desktop", "d", "TryExec=plain\n")
            .application("/system/applications/e.desktop", "e", "OnlyShowIn=KDE;\n")
            .application("/system/applications/f.desktop", "f", "NotShowIn=niri;\n");

        assert_eq!(listed(&filesystem), [pair("a", "a"), pair("b", "b")]);
    }

    #[test]
    fn a_cancelled_scan_stops() {
        let filesystem =
            FakeFilesystem::default().application("/system/applications/a.desktop", "a", "");
        assert!(scan(&filesystem, &settings(), &AtomicBool::new(true)).is_empty());
    }
}
