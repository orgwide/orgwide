// SPDX-License-Identifier: Apache-2.0 OR MIT
// Copyright (c) 2027 Orgwide Contributors

export function libraries(os, cpu) {
  switch (os) {
    case 'linux': return []; // The AppImage contains its own libraries.
    case 'darwin': return ['libcurl.4.dylib', 'libssl.3.dylib', 'libcrypto.3.dylib'];
    case 'win32': return ['libcurl.dll', `libssl-3-${cpu}.dll`, `libcrypto-3-${cpu}.dll`];
    default: throw new Error(`Unsupported platform: ${os}-${cpu}`);
  }
}
