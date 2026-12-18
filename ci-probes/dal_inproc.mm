#import <Foundation/Foundation.h>
#import <CoreMediaIO/CoreMediaIO.h>
#import <CoreMediaIO/CMIOHardwarePlugIn.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <dlfcn.h>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <string>
#include <unistd.h>

#include <CoreMedia/CMSampleBuffer.h>
#include <stdint.h>

static std::atomic<CMIOObjectID> g_next_id{100};
extern "C" OSStatus stub_CMIOObjectCreate(CMIOHardwarePlugInRef, CMIOObjectID, CMIOClassID, CMIOObjectID *out) {
  if (!out) return -50;
  *out = g_next_id.fetch_add(1);
  return noErr;
}
extern "C" OSStatus stub_CMIOObjectsPublishedAndDied(CMIOHardwarePlugInRef, CMIOObjectID,
    UInt32, const CMIOObjectID *, UInt32, const CMIOObjectID *) { return noErr; }
extern "C" OSStatus stub_CMIOStreamClockCreate(CFAllocatorRef, CFStringRef, void *,
    CMTime, UInt32, UInt32, CFTypeRef *out) {
  if (out) *out = CFRetain(kCFNull);
  return noErr;
}
extern "C" void stub_CMIOStreamClockInvalidate(CFTypeRef) {}
extern "C" void stub_CMIOStreamClockPostTimingEvent(CMTime, UInt64, Boolean, CFTypeRef) {}
extern "C" UInt64 stub_CMIOGetNextSequenceNumber(UInt64 seq) { return seq + 1; }
extern "C" OSStatus stub_CMIOSampleBufferCreateForImageBuffer(CFAllocatorRef alloc,
    CVImageBufferRef image, CMVideoFormatDescriptionRef fmt,
    const CMSampleTimingInfo *timing, UInt64, uint32_t, CMSampleBufferRef *out) {
  if (!out) return -50;
  return CMSampleBufferCreateReadyWithImageBuffer(alloc, image, fmt, timing, out);
}
extern "C" UInt64 CMIOGetNextSequenceNumber(UInt64);
extern "C" OSStatus CMIOSampleBufferCreateForImageBuffer(CFAllocatorRef, CVImageBufferRef, CMVideoFormatDescriptionRef, const CMSampleTimingInfo *, UInt64, uint32_t, CMSampleBufferRef *);
#define CROSSDESK_INTERPOSE(_replacement, _replacee) \
  __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
  _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
    (const void *)(uintptr_t)&_replacement, (const void *)(uintptr_t)&_replacee };
CROSSDESK_INTERPOSE(stub_CMIOObjectCreate, CMIOObjectCreate)
CROSSDESK_INTERPOSE(stub_CMIOObjectsPublishedAndDied, CMIOObjectsPublishedAndDied)
CROSSDESK_INTERPOSE(stub_CMIOStreamClockCreate, CMIOStreamClockCreate)
CROSSDESK_INTERPOSE(stub_CMIOStreamClockInvalidate, CMIOStreamClockInvalidate)
CROSSDESK_INTERPOSE(stub_CMIOStreamClockPostTimingEvent, CMIOStreamClockPostTimingEvent)
CROSSDESK_INTERPOSE(stub_CMIOGetNextSequenceNumber, CMIOGetNextSequenceNumber)
CROSSDESK_INTERPOSE(stub_CMIOSampleBufferCreateForImageBuffer, CMIOSampleBufferCreateForImageBuffer)

static std::atomic<int> g_alerts{0};

static void StreamAltered(CMIOStreamID, void*, void*) {
  g_alerts.fetch_add(1);
}

static std::string CopyName(CMIOHardwarePlugInRef ref,
                            CMIOHardwarePlugInInterface *iface,
                            CMIOObjectID id, CMIOObjectPropertyAddress addr) {
  UInt32 size = 0;
  OSStatus err = iface->ObjectGetPropertyDataSize(ref, id, &addr, 0, nullptr, &size);
  if (err != noErr || size == 0) return "";
  CFStringRef name = nullptr;
  UInt32 used = 0;
  err = iface->ObjectGetPropertyData(ref, id, &addr, 0, nullptr, sizeof(name), &used, &name);
  if (err != noErr || !name) return "";
  NSString *s = (__bridge NSString *)name;
  std::string out = s ? [s UTF8String] : "";
  return out;
}

static bool PixelNonBlack(CMSampleBufferRef sb, int *print_index) {
  CVImageBufferRef pb = CMSampleBufferGetImageBuffer(sb);
  if (!pb) return false;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  size_t w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb);
  size_t bpr = CVPixelBufferGetBytesPerRow(pb);
  OSType fmt = CVPixelBufferGetPixelFormatType(pb);
  const unsigned char *base = (const unsigned char *)CVPixelBufferGetBaseAddress(pb);
  bool any = false;
  long acc = 0; int cnt = 0;
  if (base && w && h && bpr) {
    for (size_t y = 0; y < h; y += 16) {
      for (size_t x = 0; x < w; x += 16) {
        size_t off = y * bpr + x * 4;
        int b = base[off], g = base[off + 1], r = base[off + 2];
        acc += r + g + b; ++cnt;
        if (r + g + b > 30) any = true;
      }
    }
    int idx = print_index ? *print_index : 0;
    if (print_index && idx < 2) {
      std::printf("INPROC_FRAME idx=%d fmt=0x%08x size=%zux%zu bpr=%zu p0=%d,%d,%d pcenter=%d,%d,%d avg=%ld\n",
                  idx, (unsigned)fmt, w, h, bpr, base[0], base[1], base[2],
                  base[(h / 2) * bpr + (w / 2) * 4 + 0],
                  base[(h / 2) * bpr + (w / 2) * 4 + 1],
                  base[(h / 2) * bpr + (w / 2) * 4 + 2],
                  cnt ? acc / cnt : 0);
      std::fflush(stdout);
      *print_index = idx + 1;
    }
  }
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  return any;
}

int main(void) {
  @autoreleasepool {
    const char *path = "/Library/CoreMediaIO/Plug-Ins/DAL/CrossDeskCamera.plugin/Contents/MacOS/CrossDeskCamera";
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) { std::printf("DLOPEN_FAIL %s\n", dlerror()); return 1; }
    using PlugInMainFn = CMIOHardwarePlugInRef (*)(CFAllocatorRef, CFUUIDRef);
    PlugInMainFn fn = (PlugInMainFn)dlsym(handle, "PlugInMain");
    if (!fn) { std::printf("DLSYM_FAIL %s\n", dlerror()); return 1; }
    CMIOHardwarePlugInRef ref = fn(kCFAllocatorDefault, kCMIOHardwarePlugInTypeID);
    std::printf("PLUGIN_REF=%p\n", (void *)ref);
    if (!ref) { std::printf("PLUGIN_REF_NULL\n"); return 1; }
    CMIOHardwarePlugInInterface **iface_pp = reinterpret_cast<CMIOHardwarePlugInInterface **>(ref);
    if (!iface_pp || !*iface_pp) { std::printf("IFACE_NULL\n"); return 1; }
    CMIOHardwarePlugInInterface *iface = *iface_pp;
    OSStatus init = iface->InitializeWithObjectID(ref, 0x1234);
    std::printf("INIT_WITH_ID=%d\n", (int)init);
    std::fflush(stdout);

    CMIOObjectPropertyAddress name_addr = { kCMIOObjectPropertyName,
        kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
    CMIOObjectID device_id = 0, stream_id = 0;
    for (CMIOObjectID id = 1; id < 128; ++id) {
      std::string name = CopyName(ref, iface, id, name_addr);
      if (!name.empty()) {
        std::printf("INPROC_OBJECT id=%u name=%s\n", (unsigned)id, name.c_str());
        if (name == "CrossDesk Camera") device_id = id;
        if (name.find("CrossDesk Camera Stream") != std::string::npos) stream_id = id;
      }
    }
    if (device_id) {
      CMIOObjectPropertyAddress streams_addr = { kCMIODevicePropertyStreams,
          kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
      UInt32 size = 0;
      if (iface->ObjectGetPropertyDataSize(ref, device_id, &streams_addr, 0, nullptr, &size) == noErr && size >= sizeof(CMIOStreamID)) {
        CMIOStreamID sid = 0; UInt32 used = 0;
        if (iface->ObjectGetPropertyData(ref, device_id, &streams_addr, 0, nullptr, sizeof(sid), &used, &sid) == noErr && sid)
          stream_id = sid;
      }
    }
    std::printf("DEVICE_ID=%u STREAM_ID=%u\n", (unsigned)device_id, (unsigned)stream_id);
    std::fflush(stdout);
    if (!device_id || !stream_id) { std::printf("INPROC_NO_DEVICE\n"); return 2; }

    CMSimpleQueueRef queue = nullptr;
    CMIODeviceStreamQueueAlteredProc proc = &StreamAltered;
    OSStatus qerr = iface->StreamCopyBufferQueue(ref, stream_id, proc, nullptr, &queue);
    std::printf("QUEUE_ERR=%d queue=%p\n", (int)qerr, (void *)queue);
    if (qerr != noErr || !queue) { std::printf("INPROC_NO_QUEUE\n"); return 3; }
    OSStatus serr = iface->DeviceStartStream(ref, device_id, stream_id);
    std::printf("START_ERR=%d\n", (int)serr);
    std::fflush(stdout);
    if (serr != noErr) { std::printf("INPROC_START_FAIL\n"); return 4; }

    int frames = 0, nonblack = 0, print_index = 0;
    for (int i = 0; i < 100 && frames < 8; ++i) {
      if (CMSimpleQueueGetCount(queue) > 0) {
        const void *sample = CMSimpleQueueDequeue(queue);
        if (!sample) { usleep(100000); continue; }
        ++frames;
        if (PixelNonBlack((CMSampleBufferRef)sample, &print_index)) ++nonblack;
      } else {
        usleep(100000);
      }
    }
    std::printf("INPROC_FRAMES=%d NONBLACK=%d ALERTS=%d\n", frames, nonblack, g_alerts.load());
    iface->DeviceStopStream(ref, device_id, stream_id);
    iface->Teardown(ref);
    if (frames > 0 && nonblack > 0) { std::printf("DAL_INPROC_PASS\n"); return 0; }
    std::printf("DAL_INPROC_NO_FRAMES\n");
    return 6;
  }
}