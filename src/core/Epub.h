/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/Epub.h
 *
 *  PURPOSE:   Reads an EPUB 2 or EPUB 3 book into Markdown, so the reader
 *             shows it like any Markdown file: find, text size, themes,
 *             printing and links all work unchanged. Port of WinMR
 *             src/epub.h.
 *
 *             An EPUB is a ZIP archive (unpacked with zlib) holding XHTML
 *             chapters, pictures and a package file that lists the reading
 *             order. Each chapter's headings, paragraphs, emphasis, lists,
 *             quotes, code, tables, pictures and links become Markdown. Of
 *             the publisher's CSS only fonts apply: simple tag and class
 *             rules and style attributes that set text apart in another
 *             installed font (a quote in KaiTi); the body font, sizes and
 *             colours stay the reader's. The book's own table of
 *             contents (EPUB 3 nav, or the EPUB 2 NCX) is kept for the
 *             contents sidebar. When it lists fewer entries than the book's
 *             own contents pages or its styled chapter paragraphs, those
 *             fill it in and the paragraphs they lead to become headings.
 *             A picture sized in em (a rare character drawn as a "gaiji")
 *             keeps that size.
 *
 *             Books protected by DRM cannot be read and are reported.
 *
 *             Which fonts are installed is the platform's business, so
 *             the caller passes a FontCheck; the core stays free of OS
 *             headers.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#pragma once

#include "core/TextFonts.h"

#include <cstddef>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace macmr::core::epub {

bool IsEpubFile(const std::filesystem::path& path);

// One entry of the book's table of contents.
struct Entry {
  std::u16string title;
  unsigned level = 1;     // nesting depth, 1 based
  size_t offset = 0;      // where its target starts in Book::markdown
};

class Archive;

struct Book {
  std::u16string title;             // dc:title, may be empty
  std::string markdown;             // the chapters in reading order, as UTF-8 Markdown
  std::vector<Entry> contents;      // empty when the book has no usable table of contents
  // Links within the book are written as "#epub-N" (LinkPrefix + N);
  // anchors[N] is the Markdown offset the link leads to, or npos when its
  // target is not in the book.
  std::vector<size_t> anchors;
  // Pictures are written as "epub-picture:N" (PicturePrefix + N) and
  // name pictures[N] in the archive.
  std::vector<std::string> pictures;
  // Text the book's CSS sets in another installed font (a quote in KaiTi).
  TextFonts fonts;
  std::shared_ptr<const Archive> archive;

  // The bytes of picture N, empty when it is missing or cannot be unpacked.
  std::vector<unsigned char> Picture(size_t index) const;
};

inline constexpr std::string_view LinkPrefix = "epub-";
inline constexpr std::string_view PicturePrefix = "epub-picture:";

// The installed font family `name` stands for, as the platform spells it
// ("courier new" gives "Courier New"), or empty when it is not installed.
// Names arrive as the book wrote them; Chinese names the platform lists in
// English are tried again through a table of known aliases.
using FontCheck = std::function<std::u16string(const std::u16string& name)>;

// Both throw std::runtime_error with a message fit for the status line:
// not an EPUB, damaged, protected by DRM, or too large. Without a font
// check every book font is taken as missing, so text keeps the reader's.
Book Read(const std::filesystem::path& path, const FontCheck& fonts = {});
Book Parse(std::string bytes, const FontCheck& fonts = {});      // the bytes of an .epub file

// "N" from "#epub-N" (with or without the '#') or "epub-picture:N"; false
// for anything else.
bool LinkIndex(std::u16string_view target, size_t& index);
bool PictureIndex(std::u16string_view target, size_t& index);

} // namespace macmr::core::epub
