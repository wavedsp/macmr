/************************************************************************
 *
 *  MacMR - PDF Title Unit Test
 *
 *  FILE:      tests/PdfTitleTests.cpp
 *
 *  PURPOSE:   Bookmark titles that lost the byte 09, and titles that
 *             must be left alone.
 *
 *  Update:    2026.12 Created
 *
 ************************************************************************/

#include "core/PdfTitle.h"

#include "TestSupport.h"

#include <iostream>
#include <string_view>

using macmr::core::RestoredTitle;
using macmr::test::Check;

namespace {

// A title as a PDF stores it, without the bytes 09 when `lost`.
std::string Stored(std::u16string_view title, bool lost = true) {
  std::string bytes = "\xFE\xFF";
  for (const char16_t c : title)
    for (const char byte : {static_cast<char>(c >> 8), static_cast<char>(c & 0xFF)})
      if (!lost || byte != '\t') bytes += byte;
  return bytes;
}

void Run() {
  for (const std::u16string_view title : {u"第三章　民族史研究的边缘理论", u"中国没有边界", u"第三部分　华夏族群边缘的形成与扩张", u"三", u"中国没有"})
    Check(RestoredTitle(Stored(title)) == title, "A lost byte is put back");
  Check(RestoredTitle(Stored(u"第三章　边缘", false)).empty(), "An intact title is left alone");
  Check(RestoredTitle(Stored(u"中文目录") + '\0').empty(), "A zero at the end is no damage");
  Check(RestoredTitle(Stored(u"Глава первая") + 'x').empty(), "A title that reads well nowhere is left alone");
  Check(RestoredTitle("Chapter").empty() && RestoredTitle("").empty() && RestoredTitle("\xFE\xFF").empty(), "Other titles");
}

} // namespace

int main() {
  try {
    Run();
    std::cout << "PASS: PDF bookmark titles\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << '\n';
    return 1;
  }
}
