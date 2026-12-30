//! Lists the applications that the host's freedesktop desktop entries describe.
//!
//! A background thread scans the entries, so a frame only ever reads the latest finished list. A
//! host without desktop entries has no scanner, and its list is empty.

mod application;
#[cfg(target_os = "linux")]
mod catalog;
#[cfg(target_os = "linux")]
mod entry;
#[cfg(target_os = "linux")]
mod environment;
#[cfg(target_os = "linux")]
mod exec;
#[cfg(all(test, target_os = "linux"))]
pub(crate) mod fake;
#[cfg(target_os = "linux")]
mod locale;
#[cfg(target_os = "linux")]
mod scan;

pub(crate) use application::Application;
#[cfg(target_os = "linux")]
pub use catalog::ApplicationCatalog;
#[cfg(target_os = "linux")]
pub use environment::Environment;
