//! Linux-only: finds the OpenVR client library as the vendored OpenVR loader does.

use std::{
    error::Error,
    fmt, io,
    path::{Path, PathBuf},
};

use serde_json::Value;

use crate::runtime_manifest::FileSystem;

#[cfg(target_arch = "aarch64")]
const PLATFORM_DIRECTORY: &str = "linuxarm64";
#[cfg(not(target_arch = "aarch64"))]
const PLATFORM_DIRECTORY: &str = "linux64";

/// The environment the OpenVR loader reads. Empty values count as absent.
#[derive(Clone, Debug, Default)]
pub(crate) struct OpenVrConfig {
    /// `VR_OVERRIDE`.
    pub runtime_override: Option<PathBuf>,
    /// `VR_CONFIG_PATH`.
    pub config_override: Option<PathBuf>,
    /// `VR_LOG_PATH`.
    pub log_override: Option<PathBuf>,
    /// `VR_PATHREG_OVERRIDE`.
    pub registry_override: Option<PathBuf>,
    pub xdg_config_home: Option<PathBuf>,
    pub home: Option<PathBuf>,
}

impl OpenVrConfig {
    /// The loader needs a readable registry unless every path it requests is overridden.
    fn needs_registry(&self) -> bool {
        self.runtime_override.is_none()
            || self.config_override.is_none()
            || self.log_override.is_none()
    }

    fn registry(&self) -> Option<PathBuf> {
        self.registry_override.clone().or_else(|| {
            self.xdg_config_home
                .clone()
                .or_else(|| self.home.as_ref().map(|home| home.join(".config")))
                .map(|directory| directory.join("openvr/openvrpaths.vrpath"))
        })
    }
}

/// Returns `None` when no OpenVR runtime is registered.
pub(super) fn client_library(
    config: &OpenVrConfig,
    filesystem: &impl FileSystem,
) -> Result<Option<PathBuf>, RegistryError> {
    let registered = if config.needs_registry() {
        let Some(path) = config.registry() else {
            return Ok(None);
        };
        if !filesystem.exists(&path) {
            return Ok(None);
        }
        registered_runtime(&path, filesystem)?
    } else {
        None
    };
    Ok(config
        .runtime_override
        .clone()
        .or(registered)
        .map(|runtime| {
            runtime
                .join("bin")
                .join(PLATFORM_DIRECTORY)
                .join("vrclient.so")
        }))
}

#[derive(Debug)]
pub(super) enum RegistryError {
    Read {
        path: PathBuf,
        source: io::Error,
    },
    Json {
        path: PathBuf,
        source: serde_json::Error,
    },
}

impl fmt::Display for RegistryError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Read { path, source } => write!(
                formatter,
                "openvr path registry: read {}: {source}",
                path.display()
            ),
            Self::Json { path, source } => write!(
                formatter,
                "openvr path registry: parse {}: {source}",
                path.display()
            ),
        }
    }
}

impl Error for RegistryError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Read { source, .. } => Some(source),
            Self::Json { source, .. } => Some(source),
        }
    }
}

/// The loader uses only the first registered runtime.
fn registered_runtime(
    path: &Path,
    filesystem: &impl FileSystem,
) -> Result<Option<PathBuf>, RegistryError> {
    let bytes = filesystem
        .read(path)
        .map_err(|source| RegistryError::Read {
            path: path.to_path_buf(),
            source,
        })?;
    let root: Value = serde_json::from_slice(&bytes).map_err(|source| RegistryError::Json {
        path: path.to_path_buf(),
        source,
    })?;
    Ok(root
        .pointer("/runtime/0")
        .and_then(Value::as_str)
        .filter(|runtime| !runtime.is_empty())
        .map(PathBuf::from))
}

#[cfg(test)]
mod tests {
    #![expect(
        clippy::expect_used,
        reason = "a failed expectation is how a test reports a failure; the ban is on production code"
    )]

    use std::collections::BTreeMap;

    use pretty_assertions::assert_eq;

    use super::*;

    struct Files(BTreeMap<PathBuf, &'static str>);

    impl FileSystem for Files {
        fn exists(&self, path: &Path) -> bool {
            self.0.contains_key(path)
        }

        fn read(&self, path: &Path) -> io::Result<Vec<u8>> {
            self.0
                .get(path)
                .map(|contents| contents.as_bytes().to_vec())
                .ok_or_else(|| io::ErrorKind::NotFound.into())
        }

        fn canonicalize(&self, path: &Path) -> io::Result<PathBuf> {
            Ok(path.to_path_buf())
        }
    }

    const REGISTRY: &str = r#"{"runtime":["/opt/first","/opt/second"]}"#;

    fn files(entries: &[(&str, &'static str)]) -> Files {
        Files(
            entries
                .iter()
                .map(|(path, contents)| (PathBuf::from(path), *contents))
                .collect(),
        )
    }

    fn home() -> OpenVrConfig {
        OpenVrConfig {
            home: Some("/home/session".into()),
            ..OpenVrConfig::default()
        }
    }

    fn client(runtime: &str) -> PathBuf {
        Path::new(runtime)
            .join("bin")
            .join(PLATFORM_DIRECTORY)
            .join("vrclient.so")
    }

    #[test]
    fn the_first_registered_runtime_supplies_the_client_library() {
        let files = files(&[("/home/session/.config/openvr/openvrpaths.vrpath", REGISTRY)]);
        assert_eq!(
            client_library(&home(), &files).expect("a valid registry"),
            Some(client("/opt/first"))
        );
    }

    #[test]
    fn registry_locations_follow_the_loaders_precedence() {
        let files = files(&[
            (
                "/home/session/.config/openvr/openvrpaths.vrpath",
                r#"{"runtime":["/opt/home"]}"#,
            ),
            (
                "/xdg/openvr/openvrpaths.vrpath",
                r#"{"runtime":["/opt/xdg"]}"#,
            ),
            ("/registry", r#"{"runtime":["/opt/registry"]}"#),
        ]);
        let mut config = home();
        config.xdg_config_home = Some("/xdg".into());
        assert_eq!(
            client_library(&config, &files).expect("a valid registry"),
            Some(client("/opt/xdg"))
        );
        config.registry_override = Some("/registry".into());
        assert_eq!(
            client_library(&config, &files).expect("a valid registry"),
            Some(client("/opt/registry"))
        );
        config.runtime_override = Some("/opt/override".into());
        assert_eq!(
            client_library(&config, &files).expect("a valid registry"),
            Some(client("/opt/override"))
        );
    }

    #[test]
    fn a_runtime_override_alone_still_needs_the_registry() {
        let mut config = home();
        config.runtime_override = Some("/opt/override".into());
        assert_eq!(
            client_library(&config, &files(&[])).expect("an absent registry"),
            None
        );
        config.config_override = Some("/config".into());
        config.log_override = Some("/log".into());
        assert_eq!(
            client_library(&config, &files(&[])).expect("every path is overridden"),
            Some(client("/opt/override"))
        );
    }

    #[test]
    fn a_registry_without_a_runtime_registers_nothing() {
        for contents in [
            "{}",
            r#"{"runtime":null}"#,
            r#"{"runtime":[]}"#,
            r#"{"runtime":[""]}"#,
        ] {
            let files = files(&[("/home/session/.config/openvr/openvrpaths.vrpath", contents)]);
            assert_eq!(
                client_library(&home(), &files).expect("a valid registry"),
                None,
                "{contents}"
            );
        }
    }

    #[test]
    fn a_malformed_registry_names_its_path() {
        let files = files(&[("/home/session/.config/openvr/openvrpaths.vrpath", "{")]);
        let error = client_library(&home(), &files).expect_err("the registry is truncated");
        assert!(
            error
                .to_string()
                .contains("/home/session/.config/openvr/openvrpaths.vrpath")
        );
        assert!(error.source().is_some());
    }
}
