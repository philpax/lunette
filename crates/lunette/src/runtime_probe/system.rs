//! Linux-only: opens runtime libraries through the dynamic linker to recover its explanation.

use std::{
    ffi::{CStr, CString, c_int},
    os::unix::ffi::OsStrExt,
    path::Path,
};

use crate::{
    runtime_manifest::{LoaderConfig, SystemFileSystem, select_manifest},
    runtime_probe::{
        Backend, Finding, RuntimeProbe,
        openvr::{OpenVrConfig, client_library},
    },
};

pub(crate) struct SystemRuntimeProbe {
    openxr: Option<LoaderConfig>,
    openvr: OpenVrConfig,
}

impl SystemRuntimeProbe {
    /// `openxr` is absent where the OpenXR loader's search cannot be reproduced.
    pub(crate) fn new(openxr: Option<LoaderConfig>, openvr: OpenVrConfig) -> Self {
        Self { openxr, openvr }
    }
}

impl RuntimeProbe for SystemRuntimeProbe {
    fn probe(&self, backend: Backend) -> Finding {
        let library = match backend {
            Backend::OpenXr => {
                let Some(config) = &self.openxr else {
                    return Finding::Unresolved {
                        reason: "the OpenXR loader's search is unavailable to lunette".to_owned(),
                    };
                };
                select_manifest(config, &SystemFileSystem)
                    .and_then(|manifest| {
                        manifest
                            .map(|manifest| manifest.runtime_library(&SystemFileSystem))
                            .transpose()
                    })
                    .map_err(|error| error.to_string())
            }
            Backend::OpenVr => {
                client_library(&self.openvr, &SystemFileSystem).map_err(|error| error.to_string())
            }
        };
        match library {
            Ok(None) => Finding::Unregistered,
            Err(reason) => Finding::Unresolved { reason },
            Ok(Some(library)) => match open(&library, binding(backend)) {
                Ok(()) => Finding::Loads { library },
                Err(reason) => Finding::Unloadable { library, reason },
            },
        }
    }
}

/// Each backend's own flags, because immediate binding rejects libraries that lazy binding accepts.
fn binding(backend: Backend) -> c_int {
    match backend {
        Backend::OpenXr => libc::RTLD_LAZY | libc::RTLD_LOCAL,
        Backend::OpenVr => libc::RTLD_NOW | libc::RTLD_LOCAL,
    }
}

/// Opens and closes `library`, returning the dynamic linker's message when it refuses.
fn open(library: &Path, flags: c_int) -> Result<(), String> {
    let path = CString::new(library.as_os_str().as_bytes())
        .map_err(|_| "the path contains a nul byte".to_owned())?;
    // SAFETY: the path is nul-terminated. Opening runs the library's initialisers, which the
    // backend's loader has already done in this process for the same library. `dlerror` returns a
    // thread-local string that is copied before any other dynamic linker call on this thread.
    unsafe {
        let handle = libc::dlopen(path.as_ptr(), flags);
        if !handle.is_null() {
            libc::dlclose(handle);
            return Ok(());
        }
        let message = libc::dlerror();
        if message.is_null() {
            Err("the dynamic linker gives no reason".to_owned())
        } else {
            Err(CStr::from_ptr(message).to_string_lossy().into_owned())
        }
    }
}
