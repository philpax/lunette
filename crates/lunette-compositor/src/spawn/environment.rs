// SPDX-License-Identifier: MIT

//! The environment that applications start from when it differs from lunette's
//! own.
//!
//! lunette can run with variables that only it needs, such as the library path
//! of a development shell or of a package's wrapper. An application that
//! inherits them can load the wrong libraries.

use std::{
    error::Error,
    ffi::{OsStr, OsString},
    fmt,
    os::unix::ffi::OsStrExt,
};

/// A whole environment, which replaces the inherited one.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ApplicationEnvironment(Vec<(OsString, OsString)>);

impl ApplicationEnvironment {
    /// Reads `NAME=value` entries that each end in a NUL byte, as `env -0`
    /// writes them.
    ///
    /// # Errors
    ///
    /// Returns [`MalformedEntry`] for an entry that has no name or no `=`.
    pub fn parse(block: &[u8]) -> Result<Self, MalformedEntry> {
        block
            .split(|&byte| byte == 0)
            .enumerate()
            .filter(|(_, entry)| !entry.is_empty())
            .map(|(index, entry)| {
                let equals = entry
                    .iter()
                    .position(|&byte| byte == b'=')
                    .filter(|&at| at > 0)
                    .ok_or(MalformedEntry { index })?;
                let (name, value) = (&entry[..equals], &entry[equals + 1..]);
                Ok((
                    OsStr::from_bytes(name).to_owned(),
                    OsStr::from_bytes(value).to_owned(),
                ))
            })
            .collect::<Result<_, _>>()
            .map(Self)
    }

    pub fn variables(&self) -> impl Iterator<Item = (&OsStr, &OsStr)> {
        self.0
            .iter()
            .map(|(name, value)| (name.as_os_str(), value.as_os_str()))
    }
}

/// An entry that is not `NAME=value`. The message leaves the entry out, because
/// environments hold credentials.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MalformedEntry {
    /// The entry's place in the block, from zero.
    pub index: usize,
}

impl fmt::Display for MalformedEntry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "application environment: entry {} is not NAME=value",
            self.index + 1
        )
    }
}

impl Error for MalformedEntry {}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    type Variable = (Vec<u8>, Vec<u8>);

    fn read(block: &[u8]) -> Result<Vec<Variable>, MalformedEntry> {
        ApplicationEnvironment::parse(block).map(|environment| {
            environment
                .variables()
                .map(|(name, value)| (name.as_bytes().to_vec(), value.as_bytes().to_vec()))
                .collect()
        })
    }

    #[test]
    fn values_keep_newlines_equals_signs_and_bytes_that_are_not_text() {
        assert_eq!(
            read(b"A=1\0EMPTY=\0B=x=y\nz\0C=\xff\0"),
            Ok(vec![
                (b"A".to_vec(), b"1".to_vec()),
                (b"EMPTY".to_vec(), Vec::new()),
                (b"B".to_vec(), b"x=y\nz".to_vec()),
                (b"C".to_vec(), b"\xff".to_vec()),
            ])
        );
        assert_eq!(read(b""), Ok(Vec::new()));
    }

    #[test]
    fn an_entry_without_a_name_or_a_value_is_refused() {
        assert_eq!(read(b"A=1\0B\0"), Err(MalformedEntry { index: 1 }));
        assert_eq!(read(b"=1\0"), Err(MalformedEntry { index: 0 }));
    }
}
