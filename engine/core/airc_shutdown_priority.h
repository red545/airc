// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#ifndef AIRC_CORE_AIRC_SHUTDOWN_PRIORITY_H_
#define AIRC_CORE_AIRC_SHUTDOWN_PRIORITY_H_

#include "base/threading/platform_thread.h"
#include "build/build_config.h"
#if BUILDFLAG(IS_MAC)
#include <pthread/qos.h>
#endif

namespace airc {
// Owned by a WorkerThread and accessed under its thread_lock_. A remote override
// raises runnable and I/O-throttled workers without waiting for them to execute.
// No task scheduling or shutdown-blocking policy is changed.
class ShutdownPriority {
 public:
  ShutdownPriority() = default;
  ShutdownPriority(const ShutdownPriority&) = delete;
  ShutdownPriority& operator=(const ShutdownPriority&) = delete;
  ~ShutdownPriority() { Reset(); }

  void Start(base::PlatformThreadHandle thread, base::ThreadType type,
             bool shutting_down) {
#if BUILDFLAG(IS_MAC)
    if (!override_ && shutting_down && type == base::ThreadType::kBackground &&
        !thread.is_null()) {
      override_ = pthread_override_qos_class_start_np(
          thread.platform_handle(), QOS_CLASS_USER_INITIATED, 0);
    }
#endif
  }
  void Reset() {
#if BUILDFLAG(IS_MAC)
    if (override_) {
      pthread_override_qos_class_end_np(override_);
      override_ = nullptr;
    }
#endif
  }
 private:
#if BUILDFLAG(IS_MAC)
  pthread_override_t override_ = nullptr;
#endif
};
}  // namespace airc
#endif
