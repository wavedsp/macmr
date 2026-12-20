/************************************************************************
 *
 *  MacMR - Book Converter Tool
 *
 *  FILE:      tools/macmr-convert.cpp
 *
 *  PURPOSE:   macmr-convert, the command line book converter (see
 *             core/Convert.h), and the picture shrinking it does with
 *             ImageIO, as WinMR-convert does with WIC: large or high
 *             resolution pictures are brought to 96 dpi and at most 1600
 *             pixels, JPEG staying JPEG and the rest becoming PNG; every
 *             other picture keeps its original bytes.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR convert.cpp
 *
 ************************************************************************/

#include "core/Convert.h"

#include <ApplicationServices/ApplicationServices.h>
#include <ImageIO/ImageIO.h>

#include <iostream>

namespace {

// A CF object released when it goes.
template <typename T>
struct Owned {
  T ref = nullptr;
  explicit Owned(T value) : ref(value) {}
  ~Owned() {
    if (ref) CFRelease(ref);
  }
  Owned(const Owned&) = delete;
  Owned& operator=(const Owned&) = delete;
  explicit operator bool() const { return ref != nullptr; }
};

double Number(CFDictionaryRef properties, CFStringRef key, double fallback) {
  const auto value = static_cast<CFNumberRef>(CFDictionaryGetValue(properties, key));
  double number = fallback;
  if (!value || CFGetTypeID(value) != CFNumberGetTypeID() || !CFNumberGetValue(value, kCFNumberDoubleType, &number))
    return fallback;
  return number;
}

std::vector<unsigned char> ScalePicture(const std::vector<unsigned char>& original) {
  if (original.empty()) return {};
  Owned<CFDataRef> data(CFDataCreate(nullptr, original.data(), static_cast<CFIndex>(original.size())));
  if (!data) return {};
  Owned<CGImageSourceRef> source(CGImageSourceCreateWithData(data.ref, nullptr));
  if (!source || CGImageSourceGetCount(source.ref) == 0) return {};
  Owned<CFDictionaryRef> properties(CGImageSourceCopyPropertiesAtIndex(source.ref, 0, nullptr));
  if (!properties) return {};
  const auto width = static_cast<unsigned>(Number(properties.ref, kCGImagePropertyPixelWidth, 0));
  const auto height = static_cast<unsigned>(Number(properties.ref, kCGImagePropertyPixelHeight, 0));
  // WIC assumes 96 dpi when a picture says nothing; so does this.
  const double dpiX = Number(properties.ref, kCGImagePropertyDPIWidth, 96);
  const double dpiY = Number(properties.ref, kCGImagePropertyDPIHeight, 96);
  unsigned targetWidth = 0, targetHeight = 0;
  if (!macmr::core::convert::ShrunkSize(width, height, dpiX, dpiY, targetWidth, targetHeight)) return {};

  const CFStringRef type = CGImageSourceGetType(source.ref);
  const bool jpeg = type && CFStringCompare(type, CFSTR("public.jpeg"), 0) == kCFCompareEqualTo;
  Owned<CGImageRef> image(CGImageSourceCreateImageAtIndex(source.ref, 0, nullptr));
  if (!image) return {};
  Owned<CGColorSpaceRef> space(CGColorSpaceCreateWithName(kCGColorSpaceSRGB));
  const CGBitmapInfo layout = jpeg ? static_cast<CGBitmapInfo>(kCGImageAlphaNoneSkipLast)
                                   : static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast);
  Owned<CGContextRef> context(
    CGBitmapContextCreate(nullptr, targetWidth, targetHeight, 8, 0, space.ref, layout));
  if (!context) return {};
  CGContextSetInterpolationQuality(context.ref, kCGInterpolationHigh);
  CGContextDrawImage(context.ref, CGRectMake(0, 0, targetWidth, targetHeight), image.ref);
  Owned<CGImageRef> scaled(CGBitmapContextCreateImage(context.ref));
  if (!scaled) return {};

  Owned<CFMutableDataRef> output(CFDataCreateMutable(nullptr, 0));
  Owned<CGImageDestinationRef> destination(
    CGImageDestinationCreateWithData(output.ref, jpeg ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, nullptr));
  if (!destination) return {};
  const double dpi = 96;
  const double quality = 0.9;
  Owned<CFNumberRef> dpiNumber(CFNumberCreate(nullptr, kCFNumberDoubleType, &dpi));
  Owned<CFNumberRef> qualityNumber(CFNumberCreate(nullptr, kCFNumberDoubleType, &quality));
  const void* keys[] = {kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImageDestinationLossyCompressionQuality};
  const void* values[] = {dpiNumber.ref, dpiNumber.ref, qualityNumber.ref};
  Owned<CFDictionaryRef> options(CFDictionaryCreate(nullptr, keys, values, jpeg ? 3 : 2,
                                                    &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks));
  CGImageDestinationAddImage(destination.ref, scaled.ref, options.ref);
  if (!CGImageDestinationFinalize(destination.ref)) return {};
  const auto* bytes = CFDataGetBytePtr(output.ref);
  return std::vector<unsigned char>(bytes, bytes + CFDataGetLength(output.ref));
}

} // namespace

int main(int argc, char** argv) {
  std::vector<std::string> arguments(argv + 1, argv + argc);
  return macmr::core::convert::Run(arguments, std::cout, ScalePicture);
}
