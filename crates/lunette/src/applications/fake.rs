//! A filesystem held in memory, for the tests of the scanner and of what reads it.

use std::{
    collections::{BTreeMap, BTreeSet},
    io,
    path::{Path, PathBuf},
    sync::Arc,
};

use parking_lot::Mutex;

use crate::applications::scan::{Filesystem, Kind, Listed};

/// Clones share their files, so a test can change what a running scanner reads.
#[derive(Debug, Default, Clone)]
pub(crate) struct FakeFilesystem(Arc<Mutex<Files>>);

#[derive(Debug, Default)]
struct Files {
    contents: BTreeMap<PathBuf, String>,
    executables: BTreeSet<PathBuf>,
}

impl FakeFilesystem {
    pub(crate) fn file(self, path: &str, contents: &str) -> Self {
        self.0.lock().contents.insert(path.into(), contents.into());
        self
    }

    /// An entry named `name` that runs a program of that name, followed by `keys`.
    pub(crate) fn application(self, path: &str, name: &str, keys: &str) -> Self {
        let entry = format!("[Desktop Entry]\nType=Application\nName={name}\nExec=run\n{keys}");
        self.file(path, &entry)
    }

    pub(crate) fn executable(self, path: &str) -> Self {
        self.0.lock().executables.insert(path.into());
        self.file(path, "")
    }
}

impl Filesystem for FakeFilesystem {
    fn list(&self, directory: &Path) -> io::Result<Vec<Listed>> {
        let files = self.0.lock();
        let mut names = BTreeMap::new();
        for path in files.contents.keys() {
            let Ok(below) = path.strip_prefix(directory) else {
                continue;
            };
            let mut components = below.components();
            if let Some(first) = components.next() {
                let kind = if components.next().is_some() {
                    Kind::Directory
                } else {
                    Kind::File
                };
                names.insert(first.as_os_str().to_owned(), kind);
            }
        }
        if names.is_empty() {
            return Err(io::ErrorKind::NotFound.into());
        }
        Ok(names
            .into_iter()
            .map(|(name, kind)| Listed { name, kind })
            .collect())
    }

    fn read(&self, file: &Path) -> io::Result<String> {
        let files = self.0.lock();
        let contents = files.contents.get(file).cloned();
        contents.ok_or_else(|| io::ErrorKind::NotFound.into())
    }

    fn is_executable(&self, file: &Path) -> bool {
        self.0.lock().executables.contains(file)
    }
}
