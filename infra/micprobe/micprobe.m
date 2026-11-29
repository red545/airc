// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
//
// micprobe: a test-only tripwire for macOS camera/microphone consent prompts (micprompt).
//
// Loaded into every Airc process of a check run (DYLD_INSERT_LIBRARIES, inherited by Chromium's helpers; the app
// also dlopens it for its own process), it logs and BLOCKS every call that can make macOS ask for the microphone or
// the camera, so a check can prove which page action reached one without a real prompt ever appearing:
//   - CoreAudio input: input-scope device properties, IO procs and device starts, input AudioQueues, process taps;
//   - AudioUnits: VoiceProcessingIO instances, input enabled on a HAL unit, starting such a unit;
//   - AVFoundation: +[AVCaptureDevice requestAccessForMediaType:…] (answers NO), AVCaptureDeviceInput (nil),
//     -[AVCaptureSession startRunning] (no-op), AVAudioApplication record permission (NO);
//   - Speech: +[SFSpeechRecognizer requestAuthorization:] (answers denied; Web Speech asks it before the microphone).
// Reads that every audio app does (global/output scope, the device list) pass and are logged once per kind.
// +[AVCaptureDevice authorizationStatusForMediaType:] (a preflight: never prompts) passes and is logged.
//
// Log: MICPROBE_LOG=<file>, one line per event, appended (O_APPEND) by every process:
//   <unix ms> <pid> <process> BLOCK|PASS|ONCE <what> [stack: f1 < f2 < …]
// The app appends "MARK …" lines to the same file between cases (Debug/MicPromptCheck.swift).
// Never part of a product build: built and loaded only by infra/micprobe/run.sh on the build Mac.

#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <string.h>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <sys/time.h>
#import <unistd.h>

#define DYLD_INTERPOSE(_replacement, _replacee)                                         \
  __attribute__((used)) static struct {                                                 \
    const void* replacement;                                                            \
    const void* replacee;                                                               \
  } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = {          \
      (const void*)(unsigned long)&_replacement, (const void*)(unsigned long)&_replacee};

static int g_fd = -1;
static _Thread_local int g_in_probe = 0;

static void probe_open(void) {
  if (g_fd >= 0) return;
  const char* path = getenv("MICPROBE_LOG");
  if (path && *path) g_fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
}

static void fourcc(UInt32 v, char out[8]) {
  char c[4] = {(char)(v >> 24), (char)(v >> 16), (char)(v >> 8), (char)v};
  int printable = 1;
  for (int i = 0; i < 4; i++) if (c[i] < 32 || c[i] > 126) printable = 0;
  if (printable) snprintf(out, 8, "%c%c%c%c", c[0], c[1], c[2], c[3]);
  else snprintf(out, 8, "%u", v);
}

static void probe_line(const char* kind, const char* what, int stack) {
  probe_open();
  if (g_fd < 0) return;
  char buf[3072];
  struct timeval tv;
  gettimeofday(&tv, NULL);
  long long ms = (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
  int n = snprintf(buf, sizeof buf, "%lld %d %s %s %s", ms, getpid(), getprogname(), kind, what);
  if (stack && n > 0 && n < (int)sizeof buf - 64) {
    void* frames[24];
    int count = backtrace(frames, 24);
    n += snprintf(buf + n, sizeof buf - n, " stack:");
    for (int i = 2; i < count && n < (int)sizeof buf - 160; i++) {
      Dl_info info;
      const char* name = (dladdr(frames[i], &info) && info.dli_sname) ? info.dli_sname : "?";
      n += snprintf(buf + n, sizeof buf - n, "%s %.120s", i == 2 ? "" : " <", name);
    }
  }
  if (n > (int)sizeof buf - 2) n = sizeof buf - 2;
  buf[n++] = '\n';
  write(g_fd, buf, n);
}

// One PASS line per (function, selector, scope) per process.
#define ONCE_SLOTS 512
static UInt64 g_once[ONCE_SLOTS];
static os_unfair_lock g_once_lock = OS_UNFAIR_LOCK_INIT;
static int first_time(UInt64 key) {
  int fresh = 0;
  os_unfair_lock_lock(&g_once_lock);
  for (int i = 0; i < ONCE_SLOTS; i++) {
    if (g_once[i] == key) break;
    if (g_once[i] == 0) { g_once[i] = key; fresh = 1; break; }
  }
  os_unfair_lock_unlock(&g_once_lock);
  return fresh;
}

// MARK: CoreAudio properties

// Input-scope device reads are blocked in the engine's helpers (Chromium's audio service: where the 2026-11-29 prompt
// came from) and only logged in the app's own process (AVFoundation's device list for WebKit pages needs them).
static int g_helper = -1;
static int input_scoped(AudioObjectID obj, const AudioObjectPropertyAddress* a) {
  if (!(obj != kAudioObjectSystemObject && a && a->mScope == kAudioObjectPropertyScopeInput)) return 0;
  if (g_helper < 0) g_helper = strstr(getprogname(), "Helper") != NULL;
  return g_helper ? 1 : 2;
}

static void note_property(const char* fn, AudioObjectID obj, const AudioObjectPropertyAddress* a, int blocked) {
  char sel[8] = "-", scope[8] = "-";
  if (a) { fourcc(a->mSelector, sel); fourcc(a->mScope, scope); }
  char what[160];
  snprintf(what, sizeof what, "%s obj=%u sel=%s scope=%s", fn, obj, sel, scope);
  if (blocked == 1) {
    probe_line("BLOCK", what, 1);
  } else if (blocked == 2) {
    UInt64 key = 0xB0000000ull ^ ((UInt64)(a ? a->mSelector : 0) << 8) ^ (UInt64)(uintptr_t)fn;
    if (first_time(key)) probe_line("INPUT", what, 1);
  } else {
    UInt64 key = ((UInt64)(uintptr_t)fn << 20) ^ ((UInt64)(a ? a->mSelector : 0) << 8) ^ (a ? a->mScope : 0) ^
                 (obj == kAudioObjectSystemObject ? 1 : 2);
    if (first_time(key ? key : 1)) probe_line("ONCE", what, 0);
  }
}

static OSStatus probe_GetPropertyData(AudioObjectID obj, const AudioObjectPropertyAddress* a, UInt32 qs,
                                      const void* q, UInt32* size, void* data) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectGetPropertyData", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectGetPropertyData(obj, a, qs, q, size, data);
}
DYLD_INTERPOSE(probe_GetPropertyData, AudioObjectGetPropertyData)

static OSStatus probe_GetPropertyDataSize(AudioObjectID obj, const AudioObjectPropertyAddress* a, UInt32 qs,
                                          const void* q, UInt32* size) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectGetPropertyDataSize", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectGetPropertyDataSize(obj, a, qs, q, size);
}
DYLD_INTERPOSE(probe_GetPropertyDataSize, AudioObjectGetPropertyDataSize)

static Boolean probe_HasProperty(AudioObjectID obj, const AudioObjectPropertyAddress* a) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectHasProperty", obj, a, block);
  if (block == 1) return false;
  return AudioObjectHasProperty(obj, a);
}
DYLD_INTERPOSE(probe_HasProperty, AudioObjectHasProperty)

static OSStatus probe_IsPropertySettable(AudioObjectID obj, const AudioObjectPropertyAddress* a, Boolean* out) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectIsPropertySettable", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectIsPropertySettable(obj, a, out);
}
DYLD_INTERPOSE(probe_IsPropertySettable, AudioObjectIsPropertySettable)

static OSStatus probe_SetPropertyData(AudioObjectID obj, const AudioObjectPropertyAddress* a, UInt32 qs,
                                      const void* q, UInt32 size, const void* data) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectSetPropertyData", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectSetPropertyData(obj, a, qs, q, size, data);
}
DYLD_INTERPOSE(probe_SetPropertyData, AudioObjectSetPropertyData)

static OSStatus probe_AddPropertyListener(AudioObjectID obj, const AudioObjectPropertyAddress* a,
                                          AudioObjectPropertyListenerProc proc, void* ctx) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectAddPropertyListener", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectAddPropertyListener(obj, a, proc, ctx);
}
DYLD_INTERPOSE(probe_AddPropertyListener, AudioObjectAddPropertyListener)

static OSStatus probe_AddPropertyListenerBlock(AudioObjectID obj, const AudioObjectPropertyAddress* a,
                                               dispatch_queue_t q, AudioObjectPropertyListenerBlock b) {
  int block = input_scoped(obj, a);
  if (!g_in_probe) note_property("AudioObjectAddPropertyListenerBlock", obj, a, block);
  if (block == 1) return kAudioHardwareUnknownPropertyError;
  return AudioObjectAddPropertyListenerBlock(obj, a, q, b);
}
DYLD_INTERPOSE(probe_AddPropertyListenerBlock, AudioObjectAddPropertyListenerBlock)

// MARK: CoreAudio IO

static void note_device(const char* fn, AudioObjectID dev) {
  char what[96];
  snprintf(what, sizeof what, "%s dev=%u", fn, dev);
  probe_line("BLOCK", what, 1);
}

static OSStatus probe_CreateIOProcID(AudioObjectID dev, AudioDeviceIOProc proc, void* ctx, AudioDeviceIOProcID* out) {
  note_device("AudioDeviceCreateIOProcID", dev);
  return kAudioHardwareIllegalOperationError;
}
DYLD_INTERPOSE(probe_CreateIOProcID, AudioDeviceCreateIOProcID)

static OSStatus probe_CreateIOProcIDWithBlock(AudioDeviceIOProcID* out, AudioObjectID dev, dispatch_queue_t q,
                                              AudioDeviceIOBlock b) {
  note_device("AudioDeviceCreateIOProcIDWithBlock", dev);
  return kAudioHardwareIllegalOperationError;
}
DYLD_INTERPOSE(probe_CreateIOProcIDWithBlock, AudioDeviceCreateIOProcIDWithBlock)

static OSStatus probe_DeviceStart(AudioObjectID dev, AudioDeviceIOProcID proc) {
  note_device("AudioDeviceStart", dev);
  return kAudioHardwareIllegalOperationError;
}
DYLD_INTERPOSE(probe_DeviceStart, AudioDeviceStart)

static OSStatus probe_DeviceStartAtTime(AudioObjectID dev, AudioDeviceIOProcID proc, AudioTimeStamp* t, UInt32 f) {
  note_device("AudioDeviceStartAtTime", dev);
  return kAudioHardwareIllegalOperationError;
}
DYLD_INTERPOSE(probe_DeviceStartAtTime, AudioDeviceStartAtTime)

static OSStatus probe_CreateProcessTap(CATapDescription* d, AudioObjectID* out) API_AVAILABLE(macos(14.2)) {
  probe_line("BLOCK", "AudioHardwareCreateProcessTap", 1);
  return kAudioHardwareIllegalOperationError;
}
DYLD_INTERPOSE(probe_CreateProcessTap, AudioHardwareCreateProcessTap)

static OSStatus probe_QueueNewInput(const AudioStreamBasicDescription* f, AudioQueueInputCallback cb, void* ud,
                                    CFRunLoopRef rl, CFStringRef mode, UInt32 flags, AudioQueueRef* out) {
  probe_line("BLOCK", "AudioQueueNewInput", 1);
  return kAudioQueueErr_InvalidDevice;
}
DYLD_INTERPOSE(probe_QueueNewInput, AudioQueueNewInput)

static OSStatus probe_QueueNewInputWithDispatchQueue(AudioQueueRef* out, const AudioStreamBasicDescription* f,
                                                     UInt32 flags, dispatch_queue_t q, AudioQueueInputCallbackBlock b) {
  probe_line("BLOCK", "AudioQueueNewInputWithDispatchQueue", 1);
  return kAudioQueueErr_InvalidDevice;
}
DYLD_INTERPOSE(probe_QueueNewInputWithDispatchQueue, AudioQueueNewInputWithDispatchQueue)

// MARK: AudioUnits

#define UNIT_SLOTS 256
static AudioUnit g_input_units[UNIT_SLOTS];
static os_unfair_lock g_unit_lock = OS_UNFAIR_LOCK_INIT;
static void mark_input_unit(AudioUnit u) {
  os_unfair_lock_lock(&g_unit_lock);
  for (int i = 0; i < UNIT_SLOTS; i++) if (!g_input_units[i]) { g_input_units[i] = u; break; }
  os_unfair_lock_unlock(&g_unit_lock);
}
static int is_input_unit(AudioUnit u) {
  int found = 0;
  os_unfair_lock_lock(&g_unit_lock);
  for (int i = 0; i < UNIT_SLOTS; i++) if (g_input_units[i] == u) { found = 1; break; }
  os_unfair_lock_unlock(&g_unit_lock);
  return found;
}

static OSStatus probe_InstanceNew(AudioComponent c, AudioComponentInstance* out) {
  AudioComponentDescription d = {0};
  AudioComponentGetDescription(c, &d);
  if (d.componentType == kAudioUnitType_Output && d.componentSubType == kAudioUnitSubType_VoiceProcessingIO) {
    probe_line("BLOCK", "AudioComponentInstanceNew subtype=vpio", 1);
    return kAudioComponentErr_InstanceInvalidated;
  }
  return AudioComponentInstanceNew(c, out);
}
DYLD_INTERPOSE(probe_InstanceNew, AudioComponentInstanceNew)

static OSStatus probe_UnitSetProperty(AudioUnit u, AudioUnitPropertyID p, AudioUnitScope s, AudioUnitElement e,
                                      const void* data, UInt32 size) {
  if (p == kAudioOutputUnitProperty_EnableIO && s == kAudioUnitScope_Input && e == 1 && data &&
      size >= sizeof(UInt32) && *(const UInt32*)data) {
    probe_line("BLOCK", "AudioUnitSetProperty EnableIO input=1", 1);
    mark_input_unit(u);
    return kAudioUnitErr_InvalidProperty;
  }
  return AudioUnitSetProperty(u, p, s, e, data, size);
}
DYLD_INTERPOSE(probe_UnitSetProperty, AudioUnitSetProperty)

static OSStatus probe_OutputUnitStart(AudioUnit u) {
  if (is_input_unit(u)) {
    probe_line("BLOCK", "AudioOutputUnitStart input-unit", 1);
    return kAudioUnitErr_Uninitialized;
  }
  return AudioOutputUnitStart(u);
}
DYLD_INTERPOSE(probe_OutputUnitStart, AudioOutputUnitStart)

// MARK: AVFoundation (swizzled when the class exists: at load, and whenever an image is added)

static NSString* media_name(id type) { return [type isKindOfClass:[NSString class]] ? type : @"?"; }

static void line_objc(const char* kind, NSString* what, int stack) {
  probe_line(kind, what.UTF8String ?: "?", stack);
}

static atomic_int g_swizzled_capture, g_swizzled_session, g_swizzled_input, g_swizzled_audioapp;

static void swizzle_class_method(Class cls, SEL sel, IMP imp) {
  Method m = class_getClassMethod(cls, sel);
  if (m) method_setImplementation(m, imp);
}
static void swizzle_instance_method(Class cls, SEL sel, IMP imp) {
  Method m = class_getInstanceMethod(cls, sel);
  if (m) method_setImplementation(m, imp);
}

static IMP g_auth_status;

static void install_swizzles(void) {
  Class device = objc_getClass("AVCaptureDevice");
  if (device && !atomic_exchange(&g_swizzled_capture, 1)) {
    swizzle_class_method(device, sel_registerName("requestAccessForMediaType:completionHandler:"),
                         imp_implementationWithBlock(^(id self, id type, void (^done)(BOOL)) {
                           line_objc("BLOCK", [NSString stringWithFormat:@"AVCaptureDevice.requestAccess type=%@",
                                                                         media_name(type)], 1);
                           if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(NO); });
                         }));
    Method status = class_getClassMethod(device, sel_registerName("authorizationStatusForMediaType:"));
    if (status) {
      g_auth_status = method_getImplementation(status);
      method_setImplementation(status, imp_implementationWithBlock(^NSInteger(id self, id type) {
        NSInteger value = ((NSInteger(*)(id, SEL, id))g_auth_status)(self, sel_registerName("authorizationStatusForMediaType:"), type);
        NSString* what = [NSString stringWithFormat:@"AVCaptureDevice.authorizationStatus type=%@ -> %ld",
                                                    media_name(type), (long)value];
        if (first_time(0xA0000000ull ^ (UInt64)what.hash)) line_objc("ONCE", what, 1);
        return value;
      }));
    }
  }
  Class input = objc_getClass("AVCaptureDeviceInput");
  if (input && !atomic_exchange(&g_swizzled_input, 1)) {
    swizzle_class_method(input, sel_registerName("deviceInputWithDevice:error:"),
                         imp_implementationWithBlock(^id(id self, id dev, NSError** error) {
                           line_objc("BLOCK", @"AVCaptureDeviceInput.deviceInputWithDevice", 1);
                           if (error) *error = [NSError errorWithDomain:@"micprobe" code:1 userInfo:nil];
                           return nil;
                         }));
    swizzle_instance_method(input, sel_registerName("initWithDevice:error:"),
                            imp_implementationWithBlock(^id(id self, id dev, NSError** error) {
                              line_objc("BLOCK", @"AVCaptureDeviceInput.initWithDevice", 1);
                              if (error) *error = [NSError errorWithDomain:@"micprobe" code:1 userInfo:nil];
                              return nil;
                            }));
  }
  Class session = objc_getClass("AVCaptureSession");
  if (session && !atomic_exchange(&g_swizzled_session, 1)) {
    swizzle_instance_method(session, sel_registerName("startRunning"), imp_implementationWithBlock(^(id self) {
                              line_objc("BLOCK", @"AVCaptureSession.startRunning", 1);
                            }));
  }
  Class audioapp = objc_getClass("AVAudioApplication");
  if (audioapp && !atomic_exchange(&g_swizzled_audioapp, 1)) {
    swizzle_class_method(audioapp, sel_registerName("requestRecordPermissionWithCompletionHandler:"),
                         imp_implementationWithBlock(^(id self, void (^done)(BOOL)) {
                           line_objc("BLOCK", @"AVAudioApplication.requestRecordPermission", 1);
                           if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(NO); });
                         }));
  }
}

static atomic_int g_swizzled_speech;
static void install_speech(void) {
  Class speech = objc_getClass("SFSpeechRecognizer");
  if (speech && !atomic_exchange(&g_swizzled_speech, 1)) {
    swizzle_class_method(speech, sel_registerName("requestAuthorization:"), imp_implementationWithBlock(^(id self, void (^done)(NSInteger)) {
                           line_objc("BLOCK", @"SFSpeechRecognizer.requestAuthorization", 1);
                           if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(1); });
                         }));
  }
}

static void image_added(const struct mach_header* mh, intptr_t slide) { install_swizzles(); install_speech(); }

__attribute__((constructor)) static void probe_start(void) {
  probe_open();
  char what[256];
  snprintf(what, sizeof what, "loaded mode=block");
  probe_line("START", what, 0);
  // Children (Chromium's helpers) inherit the tripwire.
  Dl_info self;
  if (dladdr((const void*)&probe_start, &self) && self.dli_fname) setenv("DYLD_INSERT_LIBRARIES", self.dli_fname, 1);
  install_swizzles();
  _dyld_register_func_for_add_image(image_added);
}

// The app's own process (dlopen, so no interposing there: it reports whether it saw one).
__attribute__((visibility("default"))) int micprobe_loaded(void) { return 1; }
