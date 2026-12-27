// SPDX-License-Identifier: GPL-3.0-only

//! Linux-only: host monitor capture and host input built on WayVR.
//!
//! The crate holds every part of the host integration that derives from WayVR or
//! links `wlx-capture`, and nothing else, because both are GPL-3.0-only.
//! `lunette-capture` declares the seams implemented here, holds the logic behind
//! them, and does not depend on this crate.

#![cfg(target_os = "linux")]

pub mod capture;
pub mod hid;
