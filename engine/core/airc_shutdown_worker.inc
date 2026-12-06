// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
// Included in base::internal after WorkerThread is defined. The group lock may
// precede thread_lock_; worker startup uses thread_lock_ too, so no handle race.
void WorkerThread::AircBoostPriorityForShutdown() {
  CheckedAutoLock auto_lock(thread_lock_);
  airc_shutdown_priority_.Start(thread_handle_, thread_type_hint_,
                                task_tracker_->HasShutdownStarted());
}
