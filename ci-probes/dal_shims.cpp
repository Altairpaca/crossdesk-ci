#include <CoreFoundation/CoreFoundation.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <atomic>
#include <cstdint>
#include <cstdio>

static std::atomic<uint32_t> g_next_id{100};

extern "C" {
int32_t CMIOObjectCreate(void *, uint32_t, uint32_t, uint32_t *out) {
  if (!out) return -50;
  *out = g_next_id.fetch_add(1);
  return 0;
}
int32_t CMIOObjectsPublishedAndDied(void *, uint32_t, uint32_t, const uint32_t *, uint32_t, const uint32_t *) {
  return 0;
}
int32_t CMIOStreamClockCreate(CFAllocatorRef, CFStringRef, void *, CMTime, uint32_t, uint32_t, CFTypeRef *out) {
  if (out) *out = CFRetain(kCFNull);
  return 0;
}
int32_t CMIOStreamClockInvalidate(CFTypeRef) { return 0; }
int32_t CMIOStreamClockPostTimingEvent(CMTime, uint64_t, uint8_t, CFTypeRef) { return 0; }
int32_t CMIOSampleBufferCreateForImageBuffer(CFAllocatorRef alloc, CVImageBufferRef image,
    CMVideoFormatDescriptionRef fmt, const CMSampleTimingInfo *timing, uint64_t, uint32_t,
    CMSampleBufferRef *out) {
  if (!out) return -50;
  static std::atomic<int> calls{0};
  OSStatus st = CMSampleBufferCreateReadyWithImageBuffer(alloc, image, fmt, timing, out);
  int n = calls.fetch_add(1);
  if (n < 3) std::fprintf(stderr, "SHIM_SAMPLE call=%d ret=%d image=%p out=%p\n", n, (int)st, (void*)image, (void*)(out ? *out : nullptr));
  return st;
}
}