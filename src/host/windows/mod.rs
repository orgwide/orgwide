// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

use std::{fs::Metadata, os::windows::fs::MetadataExt};

pub fn is_link(meta: &Metadata) -> bool {
    // Reject junctions as well as symbolic links.
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}
