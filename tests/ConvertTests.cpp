/************************************************************************
 *
 *  MacMR - Book Converter Unit Test
 *
 *  FILE:      tests/ConvertTests.cpp
 *
 *  PURPOSE:   macmr-convert's core (core/Convert.h): a folder of a .txt
 *             and .epub books becomes .md files beside them, the EPUB's
 *             pictures a "<name>.images" folder its Markdown links to, its
 *             contents headings; existing .md files are skipped unless
 *             -f, -r reaches folders below, bad input is refused; and the
 *             picture shrinking sizes WinMR-convert uses.
 *
 *             Run by CTest as macmr_converttests.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR convert.cpp
 *
 ************************************************************************/

#include "core/Convert.h"
#include "core/Epub.h"
#include "TestSupport.h"

#include <fstream>
#include <iostream>
#include <sstream>

using namespace macmr::core;
using macmr::test::Check;

namespace fs = std::filesystem;

namespace {

std::string Read(const fs::path& path) {
  std::ifstream input(path, std::ios::binary);
  std::ostringstream text;
  text << input.rdbuf();
  return text.str();
}

void Write(const fs::path& path, const std::string& text) {
  std::ofstream output(path, std::ios::binary | std::ios::trunc);
  output << text;
}

bool Contains(const std::string& text, const std::string& part) {
  return text.find(part) != std::string::npos;
}

void TestSizes() {
  unsigned w = 0, h = 0;
  Check(!convert::ShrunkSize(400, 300, 300, 300, w, h), "Small pictures keep their resolution");
  Check(convert::ShrunkSize(600, 400, 192, 192, w, h) && w == 300 && h == 200, "Large pictures go to 96 dpi");
  Check(!convert::ShrunkSize(1000, 800, 72, 72, w, h), "Low resolution is not enlarged");
  Check(convert::ShrunkSize(3200, 1000, 96, 96, w, h) && w == 1600 && h == 500, "Longest side at most 1600");
  Check(!convert::ShrunkSize(800, 600, 0, -1, w, h), "No resolution is 96 dpi");
  Check(!convert::ShrunkSize(0, 10, 300, 300, w, h), "Empty picture");
}

void TestFolder() {
  const macmr::test::ScratchDir scratch("macmr-convert");
  const fs::path data = MACMR_TEST_DATA;
  const fs::path folder = scratch.Path() / "books";
  fs::create_directories(folder / "below");
  fs::copy_file(data / "book.epub", folder / "book.epub");
  fs::copy_file(data / "converted.epub", folder / "below" / "converted.epub");
  fs::copy_file(data / "drm.epub", folder / "drm.epub");
  Write(folder / "story.txt", "第一章 开始\n\n很久以前。\n\n第二章 结束\n\n从此以后。\n");
  Write(folder / "notes.md", "# Not a book\n");

  // A scaler that shrinks every picture shows where shrunk pictures go.
  size_t scaled = 0;
  const convert::PictureScaler scaler = [&scaled](const std::vector<unsigned char>& bytes) {
    ++scaled;
    return std::vector<unsigned char>(bytes.begin(), bytes.begin() + std::min<size_t>(bytes.size(), 8));
  };
  std::ostringstream out;
  Check(convert::Run({folder.string()}, out, scaler) == 1, "A failed book fails the run");
  const auto log = out.str();
  Check(Contains(log, "Converted " + (folder / "book.epub").string() + " to book.md (") &&
          Contains(log, "2 pictures)."), "EPUB converted with its picture");
  Check(Contains(log, "Converted " + (folder / "story.txt").string() + " to story.md (3 headings)."),
        "Text converted with its chapters");
  Check(Contains(log, "Failed " + (folder / "drm.epub").string() + ": "), "DRM book reported");
  Check(Contains(log, "2 converted, 0 skipped, 1 failed."), "Summary");
  Check(!fs::exists(folder / "below" / "converted.md"), "Folders below need -r");

  const auto story = Read(folder / "story.md");
  Check(Contains(story, "# story\n") && Contains(story, "## 第一章 开始\n") && Contains(story, "## 第二章 结束\n"),
        "Text chapters are headings");
  const auto book = Read(folder / "book.md");
  Check(scaled == 2 && fs::exists(folder / "book.images" / "0-square.png") &&
          fs::exists(folder / "book.images" / "1-square.png"), "Pictures in the images folder");
  Check(Contains(book, "![A blue square](<book.images/0-square.png>)") && !Contains(book, "epub-picture:"),
        "Markdown links the picture file");
  Check(Contains(book, "![](<book.images/1-square.png> \"em:0.8x0\")"), "A glyph picture keeps its em size");
  Check(Contains(book, "# Chapter One") && book.back() == '\n', "Contents are headings");
  Check(Contains(book, "[the table](<#a-table>)") && Contains(book, "[the code](<#code>)") &&
          Contains(book, "[the lists](<#lists-and-quotes>)") && !Contains(book, "#epub-"),
        "Links within the book lead to their headings");

  std::ostringstream again;
  Check(convert::Run({"-r", folder.string()}, again) == 1, "Run again");
  Check(Contains(again.str(), "Skipped " + (folder / "book.epub").string() + ": book.md exists (-f converts again).") &&
          Contains(again.str(), "Converted " + (folder / "below" / "converted.epub").string()) &&
          Contains(again.str(), "1 converted, 2 skipped, 1 failed."), "Existing .md skipped, -r goes below");
  const auto converted = Read(folder / "below" / "converted.md");
  Check(convert::CountHeadings(converted) >= 8, "Converted book's contents are headings");

  Write(folder / "book.md", "old");
  std::ostringstream forced;
  convert::Run({"-f", (folder / "book.epub").string()}, forced);
  const auto original = epub::Read(folder / "book.epub").Picture(0);
  Check(Contains(forced.str(), "1 converted, 0 skipped, 0 failed.") && Read(folder / "book.md") != "old" &&
          Read(folder / "book.images" / "0-square.png") == std::string(original.begin(), original.end()),
        "-f converts again; an unshrunk picture keeps its bytes");

  std::ostringstream bad;
  Check(convert::Run({"-x"}, bad) == 2 && Contains(bad.str(), "Unknown option -x."), "Unknown option");
  bad.str("");
  Check(convert::Run({(folder / "notes.md").string()}, bad) == 2 && Contains(bad.str(), "Not a folder"),
        "Not a book");
  bad.str("");
  Check(convert::Run({"--help"}, bad) == 0 && Contains(bad.str(), "Usage: macmr-convert"), "Help");
  const fs::path empty = scratch.Path() / "empty";
  fs::create_directories(empty);
  bad.str("");
  Check(convert::Run({empty.string()}, bad) == 0 && Contains(bad.str(), "No .txt or .epub books found."), "No books");
}

} // namespace

int main() {
  try {
    TestSizes();
    TestFolder();
    std::cout << "PASS: book converter\n";
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << "\n";
    return 1;
  }
  return 0;
}
