/************************************************************************
 *
 *  MacMR - PDF Bookmark Titles
 *
 *  FILE:      core/PdfTitle.cpp
 *
 *  PURPOSE:   See PdfTitle.h.
 *
 *  Update:    2026.12 Ported from WinMR src/pdfoutline.cpp
 *
 ************************************************************************/

#include "core/PdfTitle.h"

#include <iconv.h>

#include <bitset>

namespace macmr::core {
namespace {

// How unlikely a UTF-16 unit is in a Chinese or Japanese title; Implausible
// or more means the text is misread.
constexpr int Implausible = 6;

using UnitSet = std::bitset<0x10000>;

// Adds the characters of a two-byte character set from `first` to `last`.
void AddCharacters(UnitSet& set, const char* charset, unsigned first, unsigned last) {
  const iconv_t converter = iconv_open("UTF-16BE", charset);
  if (converter == reinterpret_cast<iconv_t>(-1)) return;
  for (unsigned code = first; code <= last; ++code) {
    char from[2] = {static_cast<char>(code >> 8), static_cast<char>(code & 0xFF)};
    unsigned char to[8] = {};
    char* in = from;
    char* out = reinterpret_cast<char*>(to);
    size_t inLeft = sizeof from, outLeft = sizeof to;
    iconv(converter, nullptr, nullptr, nullptr, nullptr);
    if (iconv(converter, &in, &inLeft, &out, &outLeft) == 0 && inLeft == 0 && outLeft == sizeof to - 2)
      set.set(static_cast<size_t>(to[0]) << 8 | to[1]);
  }
  iconv_close(converter);
}

// The common Chinese characters: level 1 of GB 2312 and of Big5.
const UnitSet& CommonCharacters() {
  static const UnitSet set = [] {
    UnitSet common;
    AddCharacters(common, "GB2312", 0xB0A1, 0xD7FE);
    AddCharacters(common, "BIG5", 0xA440, 0xC67E);
    return common;
  }();
  return set;
}

int Oddness(char16_t c) {
  if (c == '\t' || c == '\n' || c == '\r' || (c >= 0x20 && c < 0x7F) || (c >= 0xA0 && c < 0x100) ||
      (c >= 0x2010 && c <= 0x2027) || (c >= 0x3000 && c <= 0x301F) || (c >= 0xFF01 && c <= 0xFF5E)) return 0;
  if (c >= 0x3040 && c <= 0x30FF) return 1;
  if (c < 0x4E00 || c > 0x9FFF) return Implausible;
  return CommonCharacters().test(c) ? 0 : 2;
}

} // namespace

std::u16string RestoredTitle(std::string_view bytes) {
  const size_t size = bytes.size();
  if (size < 3 || size % 2 == 0 || bytes.substr(0, 2) != "\xFE\xFF" || bytes.back() == '\0') return {};
  const auto unit = [&](size_t i, bool lost = false) {
    return static_cast<char16_t>(static_cast<unsigned char>(bytes[i]) << 8 | (lost ? 0x09 : static_cast<unsigned char>(bytes[i + 1])));
  };
  // The units before the lost byte are read as they are, those after it one byte earlier.
  int after = 0;
  for (size_t i = 3; i + 1 < size; i += 2) after += Oddness(unit(i));
  int before = 0, best = Implausible;
  size_t place = 0;
  for (size_t i = 2;; i += 2) {
    const char16_t restored = unit(i, true);
    // "Three" is by far the most common of these characters in headings.
    const int oddness = before + Oddness(restored) + after - (restored == 0x4E09 ? 1 : 0);
    if (oddness < best) {
      best = oddness;
      place = i;
    }
    if (i + 1 >= size) break;
    before += Oddness(unit(i));
    after -= Oddness(unit(i + 1));
  }
  std::u16string title;
  if (!place) return title;
  for (size_t i = 2; i < place; i += 2) title += unit(i);
  title += unit(place, true);
  for (size_t i = place + 1; i + 1 < size; i += 2) title += unit(i);
  return title;
}

} // namespace macmr::core
