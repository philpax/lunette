// SPDX-License-Identifier: GPL-3.0-only

//! Linux-only: the Wayland compositor.
//!
//! This crate has no dependency on `lunette-lovr`. Its logic and protocol tests
//! run without a graphics device or XR runtime, and omitting the LÖVR bindings
//! allows those tests to link without `liblovr.so`.
//!
//! The crate derives from WayVR, so it is GPL-3.0-only as a whole; a file marked
//! MIT stands apart from the derived code. Types that other crates need belong in
//! `lunette-protocol`, so that naming one does not require a dependency on this
//! crate.

#![cfg(target_os = "linux")]

pub(crate) mod commands;
pub mod config;
pub(crate) mod cursor;
pub(crate) mod drag;
pub(crate) mod graphics;
pub mod keymap;
pub mod listener;
pub(crate) mod output;
pub(crate) mod pacing;
pub(crate) mod popup_grabs;
pub mod satellite;
pub(crate) mod seat;
pub(crate) mod selection;
pub mod shm;
pub mod spawn;
pub(crate) mod stand_in;
pub(crate) mod surface;
pub(crate) mod surface_tree;
pub(crate) mod task_queue;
#[cfg(any(test, feature = "test-fakes"))]
pub mod test_client;
#[cfg(any(test, feature = "test-fakes"))]
pub mod testing;
pub mod thread;
pub(crate) mod type_text;
pub(crate) mod wayvr;
pub(crate) mod window;

pub(crate) use lunette_protocol as protocol;
