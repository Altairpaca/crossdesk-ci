#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMediaIO/CoreMediaIO.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <unistd.h>
#include <vector>

@interface FrameGrabber : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate> {
@public
  std::atomic<int> frames;
  std::atomic<int> nonblack;
}
@end

@implementation FrameGrabber
- (instancetype)init {
  self = [super init];
  if (self) { frames = 0; nonblack = 0; }
  return self;
}
- (void)captureOutput:(AVCaptureOutput *)output
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
    fromConnection:(AVCaptureConnection *)connection {
  (void)output; (void)connection;
  int n = ++frames;
  CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sampleBuffer);
  if (!pb) return;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  size_t w = CVPixelBufferGetWidth(pb);
  size_t h = CVPixelBufferGetHeight(pb);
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
        int v = r + g + b;
        acc += v; ++cnt;
        if (v > 30) any = true;
      }
    }
    if (n <= 2) {
      std::printf("FRAME %d fmt=0x%08x size=%zux%zu bpr=%zu p0=%d,%d,%d pcenter=%d,%d,%d avg=%ld\n",
                  n, (unsigned)fmt, w, h, bpr,
                  base[0], base[1], base[2],
                  base[(h / 2) * bpr + (w / 2) * 4 + 0],
                  base[(h / 2) * bpr + (w / 2) * 4 + 1],
                  base[(h / 2) * bpr + (w / 2) * 4 + 2],
                  cnt ? acc / cnt : 0);
      std::fflush(stdout);
    }
    if (any) nonblack++;
  }
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
}
@end

static std::string GetCMIODeviceName(CMIOObjectID dev) {
  CMIOObjectPropertyAddress addr = { kCMIOObjectPropertyName, kCMIOObjectPropertyScopeGlobal,
                                     kCMIOObjectPropertyElementMain };
  CFStringRef name = nullptr;
  UInt32 size = sizeof(name);
  OSStatus err = CMIOObjectGetPropertyData(dev, &addr, 0, nullptr, sizeof(name), &size, &name);
  if (err != noErr || !name) return std::string("(unknown)");
  NSString *s = (__bridge NSString *)name;
  std::string out = s ? [s UTF8String] : "(null)";
  CFRelease(name);
  return out;
}

int main(int argc, char **argv) {
  (void)argc; (void)argv;
  @autoreleasepool {
    AVAuthorizationStatus auth = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    std::printf("AUTH_BEFORE=%ld\n", (long)auth);
    if (auth == AVAuthorizationStatusNotDetermined) {
      dispatch_semaphore_t sem = dispatch_semaphore_create(0);
      [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                               completionHandler:^(BOOL granted) {
        std::printf("AUTH_REPLY=%d\n", granted ? 1 : 0); std::fflush(stdout);
        dispatch_semaphore_signal(sem);
      }];
      dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC);
      if (dispatch_semaphore_wait(sem, deadline) != 0) std::printf("AUTH_TIMEOUT\n");
    }
    auth = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    std::printf("AUTH_AFTER=%ld\n", (long)auth);
    std::fflush(stdout);
    CMIOObjectPropertyAddress addr = { kCMIOHardwarePropertyDevices, kCMIOObjectPropertyScopeGlobal,
                                       kCMIOObjectPropertyElementMain };
    UInt32 size = 0;
    OSStatus err = CMIOObjectGetPropertyDataSize(kCMIOObjectSystemObject, &addr, 0, nullptr, &size);
    UInt32 count = size / sizeof(CMIOObjectID);
    std::printf("CMIO err=%d count=%u\n", (int)err, count);
    std::vector<CMIOObjectID> ids(count);
    if (err == noErr && size > 0) {
      UInt32 got = 0;
      err = CMIOObjectGetPropertyData(kCMIOObjectSystemObject, &addr, 0, nullptr, size, &got, ids.data());
      if (err == noErr) {
        for (UInt32 i = 0; i < got / sizeof(CMIOObjectID); ++i) {
          std::string name = GetCMIODeviceName(ids[i]);
          std::printf("CMIO_DEVICE %u %s\n", (unsigned)ids[i], name.c_str());
        }
      }
    }
    std::fflush(stdout);

    AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession
        discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeExternal,
                                          AVCaptureDeviceTypeBuiltInWideAngleCamera]
        mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
    NSArray<AVCaptureDevice *> *legacy = [AVCaptureDevice devicesWithMediaType:AVMediaTypeVideo];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    AVCaptureDevice *target = nil;
    for (AVCaptureDevice *d in legacy) [seen addObject:[d uniqueID]];
    for (AVCaptureDevice *d in ds.devices) [seen addObject:[d uniqueID]];
    for (AVCaptureDevice *d in legacy) {
      std::printf("AVF_DEVICE %s uid=%s\n", [[d localizedName] UTF8String], [[d uniqueID] UTF8String]);
      if ([[d localizedName] containsString:@"CrossDesk"]) target = d;
    }
    for (AVCaptureDevice *d in ds.devices) {
      if ([seen containsObject:[d uniqueID]]) { [seen removeObject:[d uniqueID]]; continue; }
      std::printf("AVF_DEVICE %s uid=%s\n", [[d localizedName] UTF8String], [[d uniqueID] UTF8String]);
      if ([[d localizedName] containsString:@"CrossDesk"]) target = d;
    }
    std::fflush(stdout);
    if (!target) {
      std::printf("NO_CROSSDESK_DEVICE\n");
      return 2;
    }
    std::printf("FOUND_DEVICE %s uid=%s\n", [[target localizedName] UTF8String], [[target uniqueID] UTF8String]);
    std::fflush(stdout);


    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:target error:&error];
    if (!input) {
      std::printf("INPUT_FAIL %s\n", error ? [[error localizedDescription] UTF8String] : "");
      return 3;
    }
    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    session.sessionPreset = AVCaptureSessionPreset640x480;
    if (![session canAddInput:input]) { std::printf("CANNOT_ADD_INPUT\n"); return 4; }
    [session addInput:input];
    AVCaptureVideoDataOutput *out = [[AVCaptureVideoDataOutput alloc] init];
    out.alwaysDiscardsLateVideoFrames = YES;
    out.videoSettings = @{(NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
    FrameGrabber *grabber = [[FrameGrabber alloc] init];
    dispatch_queue_t q = dispatch_queue_create("crossdesk.dal.probe", DISPATCH_QUEUE_SERIAL);
    [out setSampleBufferDelegate:grabber queue:q];
    if (![session canAddOutput:out]) { std::printf("CANNOT_ADD_OUTPUT\n"); return 5; }
    [session addOutput:out];
    std::printf("START_SESSION\n"); std::fflush(stdout);
    [session startRunning];
    for (int i = 0; i < 120 && grabber->frames.load() < 6; ++i) usleep(100000);
    int frames = grabber->frames.load();
    int nonblack = grabber->nonblack.load();
    std::printf("FRAMES=%d NONBLACK=%d\n", frames, nonblack);
    [session stopRunning];
    std::fflush(stdout);
    if (frames > 0 && nonblack > 0) { std::printf("DAL_PROBE_PASS\n"); return 0; }
    std::printf("DAL_PROBE_NO_FRAMES\n");
    return 6;
  }
}