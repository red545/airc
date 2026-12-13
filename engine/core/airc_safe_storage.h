// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#ifndef AIRC_CORE_AIRC_SAFE_STORAGE_H_
#define AIRC_CORE_AIRC_SAFE_STORAGE_H_

#include <stddef.h>

#include <memory>
#include <utility>
#include <vector>

namespace os_crypt_async {
class KeyProvider;
}

namespace base {
class CommandLine;
class FilePath;
}

namespace airc {

// Bind the guarded root after startup creates/canonicalizes it, before key IO.
void BindSafeStorageDataDir(const base::FilePath& dir);

// Only handles the data root registered by GuardSafeStorageKey; stock Chromium
// keeps its provider configuration. v10 writes remain compatible with M156;
// v11 reads are supported without changing the persistent write format.
bool ConfigureSafeStorageProviders(
    std::vector<std::pair<size_t,
                         std::unique_ptr<os_crypt_async::KeyProvider>>>* providers);

void GuardSafeStorageKey(const base::CommandLine& command_line);

}

#endif
