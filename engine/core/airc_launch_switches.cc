// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#include "airc/core/airc_launch_switches.h"

#include <Security/Security.h>

#include <map>
#include <set>
#include <string>
#include <vector>

#include "base/apple/scoped_cftyperef.h"
#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/strings/string_split.h"
#include "base/strings/string_util.h"
#include "chrome/common/chrome_switches.h"
#include "components/os_crypt/common/os_crypt_switches.h"
#include "content/public/common/content_switches.h"

namespace airc {

namespace {

const base::CommandLine& CommandLine() {
  return *base::CommandLine::ForCurrentProcess();
}

bool BrowserProcess() {
  return !CommandLine().HasSwitch(switches::kProcessType);
}

std::vector<std::string> ListOf(std::string_view switch_name) {
  return base::SplitString(CommandLine().GetSwitchValueASCII(switch_name), ",",
                           base::TRIM_WHITESPACE, base::SPLIT_WANT_NONEMPTY);
}

std::map<std::string, std::string, std::less<>> EntriesOf(
    std::string_view switch_name) {
  std::map<std::string, std::string, std::less<>> entries;
  for (const std::string& listed : ListOf(switch_name)) {
    const std::string_view entry(listed);
    const size_t equals = entry.find('=');
    std::string key(
        base::TrimWhitespaceASCII(entry.substr(0, equals), base::TRIM_ALL));
    if (key.empty()) {
      continue;
    }
    entries[std::move(key)] =
        equals == std::string::npos
            ? "1"
            : std::string(base::TrimWhitespaceASCII(entry.substr(equals + 1),
                                                    base::TRIM_ALL));
  }
  return entries;
}

const std::map<std::string, std::string, std::less<>>& TestEntries() {
  static const base::NoDestructor<std::map<std::string, std::string, std::less<>>>
      entries(EntriesOf(kTestSwitch));
  return *entries;
}

const std::set<std::string, std::less<>>& TraceAreas() {
  static const base::NoDestructor<std::set<std::string, std::less<>>> areas([] {
    std::vector<std::string> list = ListOf(kTraceSwitch);
    return std::set<std::string, std::less<>>(list.begin(), list.end());
  }());
  return *areas;
}

bool AsksForTestOrTrace() {
  return CommandLine().HasSwitch(kTestSwitch) ||
         CommandLine().HasSwitch(kTraceSwitch);
}

bool UserDataDirIsScratch() {
  const base::FilePath scratch =
      CommandLine().GetSwitchValuePath(kDataDirSwitch);
  const base::FilePath user_data_dir =
      CommandLine().GetSwitchValuePath(switches::kUserDataDir);
  if (scratch.empty() || user_data_dir.empty()) {
    return false;
  }
  const base::FilePath expected = base::MakeAbsoluteFilePath(
      scratch.Append(FILE_PATH_LITERAL("Chromium")));
  const base::FilePath actual = base::MakeAbsoluteFilePath(user_data_dir);
  return !expected.empty() && expected == actual;
}

std::string TestGateRefusal() {
  if (!BrowserProcess()) {
    return "not the browser process";
  }
  // Cheap checks first: every ordinary launch takes this decision on the main
  // thread (PreSandboxStartup), and a person's launch never has the mock
  // keychain, so it never pays for the signature check below. That check
  // evaluates the Developer ID certificate chain (SecCodeCheckValidity and
  // trust): 20-40 ms before the first window in signed builds (launchgap,
  // 2026-11-30). Every condition still has to hold for a test instance.
  if (!CommandLine().HasSwitch(os_crypt::switches::kUseMockKeychain)) {
    return "not on the mock keychain";
  }
  if (!UserDataDirIsScratch()) {
    return "--user-data-dir isn't the scratch data dir's Chromium folder";
  }
  if (SignedForDistribution()) {
    return "signed for distribution";
  }
  return std::string();
}

std::optional<std::string>& TestGateDecision() {
  static base::NoDestructor<std::optional<std::string>> refusal;
  return *refusal;
}

}

void ConfigureCredentialUI(base::CommandLine* command_line) {
  // M160 ambient credentials require the upstream chip/cooldown/inactive-bubble
  // contract. The generic Airc permission dialog cannot select credentials.
  // A disable override wins over experiments and an explicit enable override.
  std::string disabled = command_line->GetSwitchValueASCII("disable-features");
  if (!disabled.empty()) disabled += ",";
  disabled += "WebAuthenticationAmbientSignin,FedCmAmbientUI,FedCmAmbientBubble,"
              "SegmentationPlatformFedCmUser";
  command_line->RemoveSwitch("disable-features");
  command_line->AppendSwitchASCII("disable-features", disabled);
}

bool BackgroundInstance() {
  return CommandLine().HasSwitch(kBackgroundSwitch);
}

std::optional<std::string> InstanceValue(std::string_view key) {
  const std::string name = "airc-" + std::string(key);
  if (!CommandLine().HasSwitch(name)) {
    return std::nullopt;
  }
  return CommandLine().GetSwitchValueNative(name);
}

bool SignedForDistribution() {
  static const bool distribution = [] {
    base::apple::ScopedCFTypeRef<SecCodeRef> self;
    if (SecCodeCopySelf(kSecCSDefaultFlags, self.InitializeInto()) !=
        errSecSuccess) {
      return true;
    }
    base::apple::ScopedCFTypeRef<SecRequirementRef> requirement;
    if (SecRequirementCreateWithString(
            CFSTR("anchor apple generic and "
                  "(certificate leaf[field.1.2.840.113635.100.6.1.9] exists or "
                  "certificate 1[field.1.2.840.113635.100.6.2.6] exists and "
                  "certificate leaf[field.1.2.840.113635.100.6.1.13] exists)"),
            kSecCSDefaultFlags,
            requirement.InitializeInto()) != errSecSuccess) {
      return true;
    }
    return SecCodeCheckValidity(self.get(), kSecCSDefaultFlags,
                                requirement.get()) == errSecSuccess;
  }();
  return distribution;
}

bool TestInstance() {
  // Queries must never do signature checks or realpath I/O on the UI thread.
  // Fail closed if queried before the main delegate initializes the decision.
  const auto& refusal = TestGateDecision();
  return refusal.has_value() && refusal->empty();
}

std::optional<std::string> TestValue(std::string_view key) {
  if (!CommandLine().HasSwitch(kTestSwitch) || !TestInstance()) {
    return std::nullopt;
  }
  const auto found = TestEntries().find(key);
  if (found == TestEntries().end()) {
    return std::nullopt;
  }
  return found->second;
}

bool TestFlag(std::string_view key) {
  const std::optional<std::string> value = TestValue(key);
  return value && *value != "0" && *value != "off" && *value != "false";
}

bool Traced(std::string_view area) {
  return CommandLine().HasSwitch(kTraceSwitch) && TestInstance() &&
         TraceAreas().contains(area);
}

std::optional<bool> SwitchOverride(std::string_view name) {
  std::optional<bool> said;
  for (const std::string& listed : ListOf(kSwitchesSwitch)) {
    const std::string_view entry(listed);
    const size_t equals = entry.find('=');
    if (equals == std::string::npos ||
        base::TrimWhitespaceASCII(entry.substr(0, equals), base::TRIM_ALL) !=
            name) {
      continue;
    }
    const std::string_view value =
        base::TrimWhitespaceASCII(entry.substr(equals + 1), base::TRIM_ALL);
    if (value == "on" || value == "1" || value == "true") {
      said = true;
    } else if (value == "off" || value == "0" || value == "false") {
      said = false;
    }
  }
  return said;
}

bool SwitchOn(std::string_view name) {
  return SwitchOverride(name).value_or(true);
}

bool ExperimentOn(std::string_view name) {
  return SwitchOverride(name).value_or(false);
}

void PassSwitchesToGpuProcess(base::CommandLine* gpu_command_line) {
  if (gpu_command_line->GetSwitchValueASCII(switches::kProcessType) !=
          switches::kGpuProcess ||
      !CommandLine().HasSwitch(kSwitchesSwitch)) {
    return;
  }
  gpu_command_line->AppendSwitchASCII(
      kSwitchesSwitch, CommandLine().GetSwitchValueASCII(kSwitchesSwitch));
}

void InitializeTestGateAtStartup() {
  auto& refusal = TestGateDecision();
  if (!refusal.has_value()) {
    refusal = TestGateRefusal();
  }
}

void DecideTestGateAtStartup() {
  if (!BrowserProcess() || (!AsksForTestOrTrace() && !BackgroundInstance())) {
    return;
  }
  InitializeTestGateAtStartup();
  const std::string& why = *TestGateDecision();
  if (why.empty() || !AsksForTestOrTrace()) {
    return;
  }
  LOG(WARNING) << "[airc] --" << kTestSwitch << " and --" << kTraceSwitch
               << " ignored: not a test instance (" << why << ")";
}

}
