/************************************************************************
 *
 *  MacMR - EPUB Tests
 *
 *  FILE:      tests/EpubTests.cpp
 *
 *  PURPOSE:   Port of WinMR test/epub_test.cpp. Reads the EPUBs in
 *             tests/data (made by make_test_epubs.py) and checks the
 *             Markdown, contents, links and pictures they become, the
 *             EPUB 2 (NCX) path with its old-style markup, and the DRM and
 *             damaged messages. Renders the test book to check its
 *             pictures are placed and the "gaiji" keeps its em size, and
 *             the fonts book to check its CSS fonts reach the RTF. Fonts
 *             are checked with a stand-in FontCheck, so the result does
 *             not depend on the fonts of the machine.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "core/Epub.h"
#include "core/MdDocument.h"

#include "TestSupport.h"

#include <algorithm>
#include <cstdint>
#include <iostream>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

#include <zlib.h>

namespace {

namespace fs = std::filesystem;
using namespace macmr::core;
using namespace macmr::core::epub;
using macmr::test::RtfText;

void Check(bool condition, const std::string& message) {
  if (!condition) throw std::runtime_error(message);
}

bool Has(const std::string& text, const std::string& part) { return text.find(part) != std::string::npos; }

bool StartsAt(const Book& book, size_t offset, const std::string& text) {
  return offset != std::string::npos && book.markdown.compare(offset, text.size(), text) == 0;
}

// The anchor the link "[label](<#epub-N>)" leads to.
size_t LinkTarget(const Book& book, const std::string& label) {
  const auto at = book.markdown.find("[" + label + "](<#epub-");
  Check(at != std::string::npos, "missing link " + label);
  const auto index = std::stoul(book.markdown.substr(at + label.size() + 10));
  Check(index < book.anchors.size(), "link index out of range: " + label);
  return book.anchors[index];
}

// The fonts this test pretends are installed, matched without case as the
// app's NSFontManager check is.
std::u16string FakeFonts(const std::u16string& name) {
  static const std::map<std::u16string, std::u16string> installed = {
    {u"georgia", u"Georgia"}, {u"courier new", u"Courier New"}, {u"kaiti sc", u"Kaiti SC"}, {u"menlo", u"Menlo"}};
  std::u16string key = name;
  for (auto& ch : key) {
    if (ch >= u'A' && ch <= u'Z') ch = static_cast<char16_t>(ch - u'A' + u'a');
  }
  const auto found = installed.find(key);
  return found == installed.end() ? std::u16string() : found->second;
}

// A ZIP of stored files; Archive does not check CRCs, so they are 0.
// Raw deflate, as a ZIP entry holds it.
std::string Deflate(const std::string& data) {
  z_stream stream{};
  if (deflateInit2(&stream, 9, Z_DEFLATED, -MAX_WBITS, 9, Z_DEFAULT_STRATEGY) != Z_OK) throw std::runtime_error("deflate");
  std::string out(deflateBound(&stream, static_cast<uLong>(data.size())), '\0');
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(data.data()));
  stream.avail_in = static_cast<uInt>(data.size());
  stream.next_out = reinterpret_cast<Bytef*>(out.data());
  stream.avail_out = static_cast<uInt>(out.size());
  const int result = deflate(&stream, Z_FINISH);
  out.resize(stream.total_out);
  deflateEnd(&stream);
  if (result != Z_STREAM_END) throw std::runtime_error("deflate");
  return out;
}

// `deflated` names the files given already deflated, with their unpacked size.
std::string StoredZip(const std::vector<std::pair<std::string, std::string>>& files,
                      const std::map<std::string, uint32_t>& deflated = {}) {
  std::string zip, directory;
  const auto u16 = [](std::string& out, unsigned value) {
    out += static_cast<char>(value & 0xff);
    out += static_cast<char>(value >> 8 & 0xff);
  };
  const auto u32 = [&](std::string& out, uint32_t value) {
    u16(out, value & 0xffff);
    u16(out, value >> 16);
  };
  for (const auto& [name, data] : files) {
    const auto found = deflated.find(name);
    const unsigned method = found == deflated.end() ? 0 : 8;
    const auto size = found == deflated.end() ? static_cast<uint32_t>(data.size()) : found->second;
    const auto local = static_cast<uint32_t>(zip.size());
    u32(zip, 0x04034b50);
    u16(zip, 0);                                   // version
    u16(zip, 0);                                   // flags
    u16(zip, method);
    u16(zip, 0);                                   // time
    u16(zip, 0);                                   // date
    u32(zip, 0);                                   // crc
    u32(zip, static_cast<uint32_t>(data.size()));
    u32(zip, size);
    u16(zip, static_cast<unsigned>(name.size()));
    u16(zip, 0);
    zip += name + data;
    u32(directory, 0x02014b50);
    for (int i = 0; i < 3; ++i) u16(directory, 0); // versions, flags
    u16(directory, method);
    u16(directory, 0);                             // time
    u16(directory, 0);                             // date
    u32(directory, 0);
    u32(directory, static_cast<uint32_t>(data.size()));
    u32(directory, size);
    u16(directory, static_cast<unsigned>(name.size()));
    for (int i = 0; i < 4; ++i) u16(directory, 0); // extra, comment, disk, internal
    u32(directory, 0);
    u32(directory, local);
    directory += name;
  }
  const auto start = static_cast<uint32_t>(zip.size());
  zip += directory;
  u32(zip, 0x06054b50);
  u16(zip, 0);
  u16(zip, 0);
  u16(zip, static_cast<unsigned>(files.size()));
  u16(zip, static_cast<unsigned>(files.size()));
  u32(zip, static_cast<uint32_t>(directory.size()));
  u32(zip, start);
  u16(zip, 0);
  return zip;
}

void CheckBook(const fs::path& data) {
  const auto book = Read(data / "book.epub");
  const auto& md = book.markdown;
  Check(book.title == u"The Test Book", "wrong title");

  // The landmarks nav is not the contents; an entry without a link
  // ("Part Two") leads where the next entry does.
  const char16_t* titles[] = {u"Chapter One", u"Lists and Quotes", u"Code", u"Part Two", u"Chapter Two", u"A Table"};
  const unsigned levels[] = {1, 2, 2, 1, 2, 2};
  Check(book.contents.size() == 6, "book.epub should have 6 contents entries");
  for (size_t i = 0; i < 6; ++i)
    Check(book.contents[i].title == titles[i] && book.contents[i].level == levels[i], "wrong contents entry");
  Check(StartsAt(book, book.contents[0].offset, "# Chapter One"), "Chapter One misplaced");
  Check(StartsAt(book, book.contents[2].offset, "## Code"), "Code misplaced");
  Check(book.contents[3].offset == book.contents[4].offset, "Part Two should lead to Chapter Two");
  Check(StartsAt(book, book.contents[5].offset, "## A Table"), "A Table misplaced");

  // Links across files, within a file and to a "two%20part.xhtml" name.
  Check(StartsAt(book, LinkTarget(book, "the table"), "## A Table"), "link to the table");
  Check(StartsAt(book, LinkTarget(book, "the code"), "## Code"), "link to the code");
  Check(StartsAt(book, LinkTarget(book, "the lists"), "## Lists and Quotes"), "link back to the lists");
  Check(Has(md, "[web link](<https://example.com/>)"), "web link lost");
  size_t index = 0;
  Check(LinkIndex(u"#epub-12", index) && index == 12 && LinkIndex(u"epub-3", index) && index == 3 &&
          !LinkIndex(u"#epub-", index) && !LinkIndex(u"#epub-x", index) && !LinkIndex(u"#other", index),
    "link index");
  Check(PictureIndex(u"epub-picture:1", index) && index == 1 && !PictureIndex(u"picture.png", index), "picture index");

  // Markdown characters in the text stay text; the chapters are kept apart.
  Check(Has(md, "Stars \\* and\\_underscores"), "markdown characters not escaped");
  Check(Has(md, "1984\\. was a year"), "number at a line start not escaped");
  Check(Has(md, "*emphasis*, **strong words**"), "emphasis lost");
  Check(Has(md, "  1) Nested one"), "nested list lost");
  Check(Has(md, "> Another *quoted* line."), "quote lost");
  Check(Has(md, "```\nint main() {\n    return 0;\n}\n```"), "code block lost");
  Check(Has(md, "Inline `x < y` code.\\\nAfter a break."), "inline code or break lost");
  Check(Has(md, "| alpha | 1 \\| 2 |") && Has(md, "| --- | --- |"), "table lost");
  Check(Has(md, "\n---\n"), "chapters not separated");

  // Page-break markers, scripts and styles are dropped, as are remote pictures.
  Check(Has(md, "[the code](<#epub-1>).\n"), "page-break number shown");
  Check(!Has(md, "hidden") && !Has(md, "color"), "script or style text shown");
  Check(!Has(md, "remote.png") && !Has(md, "remote]") && Has(md, "Remote pictures are not fetched."), "remote picture kept");

  // The picture is in the archive and is a PNG.
  Check(book.pictures.size() == 2 && Has(md, "![A blue square](<epub-picture:0>)"), "picture missing");
  // A picture standing for a character keeps its size in em.
  Check(Has(md, "A rare ![](<epub-picture:1> \"em:0.8x0\") glyph."), "character picture size lost");
  const auto png = book.Picture(0);
  Check(png.size() > 8 && png[0] == 0x89 && png[1] == 'P' && png[2] == 'N' && png[3] == 'G', "picture is not a PNG");
  Check(book.Picture(5).empty(), "a picture beyond the list should be empty");

  // Rendered, the pictures are placed and marked, the character picture
  // keeps 0.8 em of the text around it, and the headings are found where
  // the contents expect them.
  bool asked = false;
  RenderOptions options;
  options.pictures = [&](const std::u16string& target) {
    asked = true;
    return target == u"epub-picture:0" || target == u"epub-picture:1";
  };
  options.zoomPercent = 150;
  const auto document = RenderMarkdown(md, options);
  Check(asked && document.pictures.size() == 2, "pictures not drawn");
  Check(std::count(document.text.begin(), document.text.end(), u'\xfffc') == 2, "picture not in the text");
  Check(RtfText(document.rtf) == document.text, "book RTF differs from the predicted text");
  const auto& square = document.pictures[0];
  const auto& glyph = document.pictures[1];
  Check(square.emWidth == 0 && square.emHeight == 0, "ordinary picture sized in em");
  // 12 pt body text at 150 %: one em is 18 pt.
  Check(glyph.emWidth == 0.8 && glyph.emHeight == 0 && glyph.emPoints == 18, "character picture not sized to the text");
  const auto picture = md.find("![A blue square]");
  Check(std::any_of(document.sources.begin(), document.sources.end(),
    [&](const SourceMark& mark) { return mark.offset > picture && mark.offset < picture + 40; }),
    "picture place not marked");
  // "Part Two" is only a contents entry; the text has five headings.
  Check(document.headings.size() == 5, "wrong rendered heading count");

  double width = 0, height = 0;
  Check(ParseEmTitle("em:1x0.5", width, height) && width == 1 && height == 0.5, "em title");
  Check(!ParseEmTitle("em:0x0", width, height) && !ParseEmTitle("em:60x1", width, height) &&
          !ParseEmTitle("A title", width, height) && !ParseEmTitle("em:1x", width, height),
    "bad em titles accepted");
}

void CheckLegacy(const fs::path& data) {
  const auto book = Read(data / "legacy.epub");
  Check(book.title == u"Old Book", "wrong legacy title");
  Check(book.contents.size() == 3, "legacy.epub should have 3 contents entries");
  Check(book.contents[0].title == u"Beginning" && book.contents[0].level == 1, "wrong NCX entry");
  Check(book.contents[1].title == u"Middle & More" && book.contents[1].level == 2, "NCX entity or level");
  Check(book.contents[2].title == u"Ending" && book.contents[2].level == 1, "wrong NCX entry");
  // Chapter1.html is listed as chapter1.html; the windows-1252 text and
  // named entities come out as UTF-8.
  Check(StartsAt(book, book.contents[2].offset, "# Ending"), "file name case not ignored");
  Check(Has(book.markdown, "Caf\xc3\xa9") && Has(book.markdown, "\xe2\x80\x94") && Has(book.markdown, "\xc2\xa9 2001"),
    "encoding or entities wrong");
  Check(Has(book.markdown, "Unknown \\&bogus; entity stays."), "unknown entity lost");
  Check(Has(book.markdown, "a\\\nbreak."), "upper-case BR lost");
}

// Converted books keep chapters out of the table of contents: on contents
// pages of links, or only as styled paragraphs.
void CheckSupplemented(const fs::path& data) {
  const auto book = Read(data / "converted.epub");
  const char16_t* titles[] = {u"卷一　晚清", u"自序", u"第一章　开始", u"第二章　继续", u"卷二　共和", u"第三章　转折",
    u"第四章　结局", u"后记"};
  const unsigned levels[] = {1, 2, 2, 2, 1, 2, 2, 2};
  Check(book.contents.size() == 8, "converted.epub should have 8 contents entries");
  for (size_t i = 0; i < 8; ++i)
    Check(book.contents[i].title == titles[i] && book.contents[i].level == levels[i], "wrong supplemented entry");
  // The paragraphs they lead to are shown as headings; the volumes' own
  // entries are left as they are.
  Check(StartsAt(book, book.contents[3].offset, "## 第二章　继续\n"), "chapter from a contents page misplaced");
  Check(!StartsAt(book, book.contents[0].offset, "#"), "an entry of the book's own contents changed");
  // A chapter run together into one paragraph is split at the old "　　"
  // indents, even inside emphasis; a single "　" is text.
  Check(Has(book.markdown, "他走了。\n\n她留下。\n\n*天黑*\n\n*了*，一　人。\n"), "run-together paragraphs not split");

  const auto styled = Read(data / "styled.epub");
  Check(styled.contents.size() == 3, "styled.epub should have 3 contents entries");
  Check(styled.contents[0].title == u"Part One" && styled.contents[0].level == 1, "wrong styled part");
  Check(styled.contents[1].title == u"Chapter 1" && styled.contents[1].level == 2, "wrong styled chapter");
  Check(styled.contents[2].title == u"Chapter 2: The Road" && styled.contents[2].level == 2, "wrong styled chapter");
  Check(StartsAt(styled, styled.contents[2].offset, "## Chapter 2: The Road"), "styled chapter misplaced");
  Check(StartsAt(styled, styled.contents[0].offset, "# Part One"), "styled part not a heading");
}

// The book's CSS sets a few things apart in other fonts; its body font,
// rules it cannot match and fonts not installed change nothing.
void CheckFonts(const fs::path& data) {
  // Without a font check only the generic monospace family, always
  // Menlo on the Mac, is set apart.
  Check(Read(data / "fonts.epub").fonts.faces == std::vector<std::u16string>{u"Menlo"}, "fonts without a font check");
  const auto book = Read(data / "fonts.epub", FakeFonts);
  const auto& faces = book.fonts.faces;
  Check(faces.size() == 2 && faces[0] == u"Georgia" && faces[1] == u"Courier New", "wrong book fonts");
  std::vector<std::string> georgia, courier, reader;
  for (const auto& run : book.fonts.runs) {
    Check(run.start < run.end && run.end <= book.markdown.size(), "font run out of range");
    const auto text = book.markdown.substr(run.start, run.end - run.start);
    if (run.face == 1) georgia.push_back(text);
    else if (run.face == 2) courier.push_back(text);
    else reader.push_back(text);
  }
  Check((georgia == std::vector<std::string>{"Quoted aside words.", "styled", "Body again.", "\\- not a list"}), "wrong Georgia runs");
  Check((courier == std::vector<std::string>{"aside", "typed"}), "wrong Courier New runs");
  // Inside the Georgia div, the p rule names the body font again.
  Check((reader == std::vector<std::string>{"Body again."}), "wrong runs back in the reader's font");
  Check(Has(book.markdown, "# Title\n"), "heading lost");
  for (size_t i = 1; i < book.fonts.runs.size(); ++i)
    Check(book.fonts.runs[i - 1].start <= book.fonts.runs[i].start, "font runs not sorted");

  // The reader's fonts are \f0 and \f1, so the book's start at \f2.
  RenderOptions options;
  options.theme = Theme::AyuLight;
  options.fonts = &book.fonts;
  const auto document = RenderMarkdown(book.markdown, options);
  const auto table = document.rtf.substr(0, document.rtf.find("}}") + 2);
  Check(Has(table, "{\\f2\\fnil") && Has(table, " Georgia;}{\\f3\\fnil") && Has(table, " Courier New;}"),
    "book fonts not in the font table");
  Check(Has(document.rtf, "{\\f2 Quoted }{\\f3 aside}{\\f2  words.}"), "nested font runs not written");
  Check(Has(document.rtf, "{\\f3 typed}"), "style attribute font not written");
  Check(!Has(document.rtf, "Title}") && !Has(document.rtf, "Plain words.}") && !Has(document.rtf, "Body again.}") &&
    Has(document.rtf, "Body again."), "font in a heading or plain text");
  options.fonts = nullptr;
  const auto plain = RenderMarkdown(book.markdown, options);
  Check(!Has(plain.rtf, "Georgia") && plain.text == document.text, "fonts changed the text");
  Check(RtfText(document.rtf) == document.text, "fonts RTF differs from the predicted text");

  const std::string chinese = "\xe5\xbc\x95 \xe6\xad\xa3\xe6\x96\x87";  // "引 正文"
  const TextFonts quote{{u"Kaiti SC"}, {{0, 3, 1}}};
  options.fonts = &quote;
  const auto mixed = RenderMarkdown(chinese, options);
  Check(Has(mixed.rtf, "{\\f2\\fnil\\fcharset0 Kaiti SC;}") && Has(mixed.rtf, "{\\f2 \\u24341?} \\u27491?"),
    "Chinese run not written");

  // A Chinese book names its fonts in Chinese and Windows' English names;
  // both find the Mac's own KaiTi.
  const std::string css = "p.kt { font-family: \"\xe6\xa5\xb7\xe4\xbd\x93\"; } p.win { font-family: KaiTi_GB2312; }";
  const std::string chapter =
    "<html><body><p class=\"kt\">\xe5\xbc\x95</p><p>x</p><p class=\"win\">y</p><p>z</p></body></html>";
  const std::string opf =
    "<package><metadata><title>K</title></metadata><manifest>"
    "<item id=\"c\" href=\"s.css\" media-type=\"text/css\"/>"
    "<item id=\"one\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>"
    "<spine><itemref idref=\"one\"/></spine></package>";
  const auto chinaBook = Parse(StoredZip({{"mimetype", "application/epub+zip"},
    {"META-INF/container.xml", "<container><rootfiles><rootfile full-path=\"p.opf\"/></rootfiles></container>"},
    {"p.opf", opf}, {"s.css", css}, {"one.xhtml", chapter}}), FakeFonts);
  Check(chinaBook.fonts.faces == std::vector<std::u16string>{u"Kaiti SC"} && chinaBook.fonts.runs.size() == 2,
    "Chinese font names not mapped to installed fonts");
}

void CheckFailures(const fs::path& data) {
  const auto message = [](const auto& read) {
    try {
      read();
    } catch (const std::runtime_error& error) {
      return std::string(error.what());
    }
    return std::string();
  };
  Check(message([&] { Read(data / "drm.epub"); }) == "This EPUB is protected (DRM) and cannot be shown.",
    "wrong DRM message");
  Check(message([&] { Read(data / "damaged.epub"); }) == "This is not an EPUB book.", "wrong damaged message");
  Check(message([&] { Read(data / "missing.epub"); }) == "The file cannot be read.", "wrong missing message");
  Check(message([] { Parse("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << >>\n%%EOF\n"); }) == "This is not an EPUB book.",
    "a PDF read as a book");
  Check(message([] { Parse(StoredZip({{"mimetype", "application/epub+zip"}, {"META-INF/container.xml", "<container/>"}})); }) ==
      "This EPUB has no package file.",
    "wrong no-package message");
  // Files that inflate hugely: each is unpacked once however often the
  // spine lists it, and all of them together have a budget.
  const std::string container =
    "<container><rootfiles><rootfile full-path=\"p.opf\"/></rootfiles></container>";
  const std::string chapter = "<html><body><p>Only once.</p></body></html>";
  std::string spine;
  for (int i = 0; i < 40; ++i) spine += "<itemref idref=\"one\"/><itemref idref=\"same\"/>";
  const auto repeated = Parse(StoredZip({{"mimetype", "application/epub+zip"}, {"META-INF/container.xml", container},
    {"p.opf", "<package><manifest><item id=\"one\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/>"
              "<item id=\"same\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>"
              "<spine>" + spine + "</spine></package>"},
    {"one.xhtml", Deflate(chapter)}}, {{"one.xhtml", static_cast<uint32_t>(chapter.size())}}));
  const auto& text = repeated.markdown;
  Check(Has(text, "Only once.") && text.find("Only once.") == text.rfind("Only once."), "a repeated chapter shown again");

  const std::string blank(60u << 20, ' ');
  const auto packed = Deflate(blank);
  std::string manifest;
  std::vector<std::pair<std::string, std::string>> files{{"mimetype", "application/epub+zip"},
                                                         {"META-INF/container.xml", container}};
  std::map<std::string, uint32_t> sizes{{"one.xhtml", static_cast<uint32_t>(chapter.size())}};
  for (int i = 0; i < 9; ++i) {
    const auto name = "s" + std::to_string(i) + ".css";
    manifest += "<item id=\"c" + std::to_string(i) + "\" href=\"" + name + "\" media-type=\"text/css\"/>";
    files.emplace_back(name, packed);
    sizes[name] = static_cast<uint32_t>(blank.size());
  }
  files.emplace_back("p.opf", "<package><manifest>" + manifest +
    "<item id=\"one\" href=\"one.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>"
    "<spine><itemref idref=\"one\"/></spine></package>");
  files.emplace_back("one.xhtml", Deflate(chapter));
  const auto bomb = StoredZip(files, sizes);
  Check(bomb.size() < (2u << 20), "the test book is small");
  Check(message([&] { Parse(bomb); }) == "This EPUB unpacks to too much data to show.", "no limit on unpacked data");

  Check(IsEpubFile("x.EPUB") && IsEpubFile("dir/y.epub") && !IsEpubFile("x.pdf") && !IsEpubFile("epub"), "EPUB detection");
}

} // namespace

int main() {
  try {
    const fs::path data = MACMR_TEST_DATA;
    CheckBook(data);
    CheckLegacy(data);
    CheckSupplemented(data);
    CheckFonts(data);
    CheckFailures(data);
    std::cout << "EPUB tests passed\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "EPUB test failed: " << error.what() << "\n";
    return 1;
  }
}
