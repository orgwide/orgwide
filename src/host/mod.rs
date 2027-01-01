// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

#[cfg(windows)]
mod windows;

#[cfg(windows)]
pub use windows::is_link;

#[cfg(not(windows))]
pub fn is_link(meta: &std::fs::Metadata) -> bool {
    meta.is_symlink()
}
