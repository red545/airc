// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
// M160 moved the quota wrapper into ValueStore. Exercise real stores, including
// failed recovery, so lazy unlimited writes cannot weaken limited-write quotas.
#include <cstdio>
#include <memory>

#include "airc/core/airc_content_hooks.h"
#include "base/at_exit.h"
#include "base/auto_reset.h"
#include "base/command_line.h"
#include "base/files/scoped_temp_dir.h"
#include "base/test/bind.h"
#include "base/test/scoped_feature_list.h"
#include "base/test/task_environment.h"
#include "base/values.h"
#include "components/value_store/leveldb_value_store.h"
#include "components/value_store/testing_value_store.h"
#include "third_party/leveldatabase/env_chromium.h"
#include "third_party/leveldatabase/src/include/leveldb/write_batch.h"

namespace {
using Store = value_store::ValueStore;
using Limits = value_store::QuotaEnforcer::Limits;
int failures = 0;
void Expect(bool ok, const char* message) {
  std::printf("%s %s\n", ok ? "PASS" : "FAIL", message);
  failures += !ok;
}
class CountingStore : public value_store::TestingValueStore {
 public:
  int calculations = 0;
  ReadResult Get() override {
    ++calculations;
    return TestingValueStore::Get();
  }
 protected:
  bool CalculateUsage() override {
    ++calculations;
    return TestingValueStore::CalculateUsage();
  }
};
void Quotas(bool optimized) {
  base::test::ScopedFeatureList features;
  features.InitWithFeatureState(value_store::kOptimizeValueStoreQuotaEnforcement,
                                optimized);
  base::AutoReset<bool> lazy(&g_airc_lazy_storage_usage, true);
  CountingStore store;
  store.SetQuotaLimits(Limits{10, 10, 2});
  Expect(store.Set(Store::IGNORE_QUOTA, "a", base::Value("123456789")).status().ok(),
         "unlimited write may exceed the configured quota");
  Expect(store.calculations == 0, "first unlimited write does not scan usage");
  Expect(store.Set(Store::DEFAULTS, "b", base::Value(true)).status().code == Store::QUOTA_EXCEEDED,
         "a later limited write counts the prior unlimited data and refuses excess");
  Expect(store.calculations == 1 && store.GetBytesInUse() == 12,
         "explicit usage is accurate after the deferred scan");
  Expect(store.Remove("a").status().ok() && store.GetBytesInUse() == 0,
         "removal updates initialized usage");
  Expect(store.Set(Store::IGNORE_QUOTA, "d", base::Value(true)).status().ok() &&
             store.GetBytesInUse() == 5 && store.calculations == 1,
         "later unlimited writes maintain initialized accounting");

  CountingStore bulk;
  bulk.SetQuotaLimits(Limits{10, 10, 2});
  base::DictValue values;
  values.Set("x", "123456789");
  values.Set("y", true);
  Expect(bulk.Set(Store::IGNORE_QUOTA, values).status().ok() && bulk.calculations == 0,
         "bulk unlimited writes defer usage too");
  Expect(bulk.GetBytesInUse() == 17 && bulk.calculations == 1,
         "bulk usage query includes every stored value");
  Expect(bulk.Set(Store::DEFAULTS, "z", base::Value(true)).status().code == Store::QUOTA_EXCEEDED,
         "bulk bypass never relaxes subsequent quota enforcement");

  g_airc_lazy_storage_usage = false;
  CountingStore stock;
  stock.SetQuotaLimits(Limits{10, 10, 2});
  Expect(stock.Set(Store::IGNORE_QUOTA, "a", base::Value(true)).status().ok() &&
             stock.calculations == 1,
         "stock behavior is unchanged with the Airc hook off");
}
void Recovery() {
  base::AutoReset<bool> lazy(&g_airc_lazy_storage_usage, true);
  base::ScopedTempDir dir;
  if (!dir.CreateUniqueTempDir()) { Expect(false, "scratch database directory"); return; }
  value_store::LeveldbValueStore store("AircQuotaTest", dir.GetPath());
  Expect(store.Set(Store::DEFAULTS, "keep", base::Value("untouched")).status().ok(),
         "recovery fixture opens a real database");
  auto corrupt = [&](const char* key) {
    leveldb::WriteBatch batch;
    batch.Put(key, "invalid JSON");
    Expect(store.WriteToDbForTest(&batch), "inject a single corrupt fixture value");
  };
  corrupt("limited");
  Expect(store.Set(Store::DEFAULTS, "limited", base::Value(true)).status().code == Store::CORRUPTION,
         "limited writes retain upstream corrupt-value errors");
  corrupt("replace");
  Expect(store.Set(Store::IGNORE_QUOTA, "replace", base::Value(true)).status().ok(),
         "mutation retries after successful corrupt-value deletion");
  auto replaced = store.Get("replace");
  Expect(replaced.status().ok() && replaced.settings().FindBool("replace") == true,
         "replacement is persisted");
  corrupt("remove");
  Expect(store.Remove("remove").status().ok() && store.Get("remove").settings().empty(),
         "removal retries after successful corrupt-value deletion");
  corrupt("read");
  Expect(store.Get("read").status().code == Store::CORRUPTION,
         "ordinary reads still report corruption");
  auto kept = store.Get("keep");
  const auto* value = kept.settings().FindString("keep");
  Expect(kept.status().ok() && value && *value == "untouched",
         "unrelated stored data survives recovery");

  base::ScopedTempDir failed_dir;
  if (!failed_dir.CreateUniqueTempDir()) { Expect(false, "failed-recovery scratch directory"); return; }
  int opens = 0;
  leveldb_env::SetDBFactoryForTesting(base::BindLambdaForTesting(
      [&opens](const leveldb_env::Options&, const std::string&,
               std::unique_ptr<leveldb::DB>*) -> leveldb::Status {
        return opens++ == 0 ? leveldb::Status::Corruption("injected corruption")
                            : leveldb::Status::IOError("injected reopen failure");
      }));
  value_store::LeveldbValueStore failed("AircQuotaTest", failed_dir.GetPath());
  const bool refused = !failed.Remove("missing").status().ok();
  leveldb_env::SetDBFactoryForTesting(leveldb_env::DBFactoryMethod());
  Expect(refused, "failed database recovery remains an error, never a successful mutation");
}
}  // namespace
int main(int argc, char** argv) {
  base::AtExitManager at_exit;
  base::CommandLine::Init(argc, argv);
  base::test::TaskEnvironment tasks;
  Quotas(false);
  Quotas(true);
  Recovery();
  return failures ? 1 : 0;
}
