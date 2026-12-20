/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/EpubInternal.h
 *
 *  PURPOSE:   Private to the EPUB reader: what Epub.cpp, EpubArchive.cpp,
 *             EpubStyles.cpp and EpubConverter.cpp share - limits, text
 *             and path helpers, the tokenizer, the ZIP Archive, the CSS
 *             font Styles and the XHTML to Markdown Converter. Not for use
 *             outside those files.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#pragma once

#include "core/Epub.h"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <stdexcept>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace macmr::core::epub {

inline constexpr uintmax_t MaxBookBytes = 512u << 20;    // the .epub file
inline constexpr size_t MaxPartBytes = 64u << 20;        // one unpacked file in it
inline constexpr size_t MaxUnpackedBytes = 512u << 20;   // all files inflated from it
inline constexpr size_t MaxMarkdownBytes = 64u << 20;    // the whole book as Markdown
inline constexpr size_t MaxContents = 10000;
inline constexpr unsigned MaxDepth = 32;

std::runtime_error Damaged();
bool StartsWith(std::string_view text, std::string_view prefix);
bool StartsWith(std::string_view text, char ch);
bool EndsWith(std::string_view text, std::string_view suffix);
std::string Lower(std::string_view text);   // ASCII letters only

// ===================== Text and paths =======================

// UTF-8 to UTF-16 that never throws; the parts are made valid by Utf8,
// so the fallback is only a guard.
std::u16string Widen(std::string_view text);

// UTF-16 to UTF-8 that never throws: a lone surrogate becomes U+FFFD.
std::string Narrow(std::u16string_view text);

// A part's text as UTF-8: UTF-8 (the EPUB rule), UTF-16 with a byte order
// mark, or Windows-1252 for old books that are neither.
std::string Utf8(std::string bytes);

// Decodes HTML character references (&amp; &#160; &nbsp; ...).
std::string Decode(std::string_view text);

std::string PercentDecode(std::string_view text);

std::string Directory(std::string_view file);

// "http:", "mailto:" and the like; a single letter is a drive, not a scheme.
bool HasScheme(std::string_view href);

// An archive path from `href` (without its fragment) relative to
// `directory`, with "." and ".." resolved.
std::string Join(std::string_view directory, std::string_view href);

// The canonical "path" or "path#fragment" key of an in-book link target;
// "#fragment" alone is in `current`, the file that holds the link.
std::string TargetKey(const Archive& archive, std::string_view directory, std::string_view href,
  std::string_view current = {});

bool HasWord(std::string_view text, std::string_view word);

// ===================== Tokenizer =======================

struct Tag {
  std::string name;   // local name in lower case: "p", "navpoint", "title" for dc:title
  std::vector<std::pair<std::string, std::string>> attributes;   // names in lower case, values decoded
  bool closing = false;
  bool empty = false; // <br/>, or an HTML void element

  // `name` exactly, else any prefix ("xlink:href" for "href").
  const std::string* Attribute(std::string_view wanted) const {
    for (const auto& [key, value] : attributes) if (key == wanted) return &value;
    for (const auto& [key, value] : attributes) {
      if (key.size() > wanted.size() && EndsWith(key, wanted) && key[key.size() - wanted.size() - 1] == ':') return &value;
    }
    return nullptr;
  }
  std::string Value(std::string_view wanted) const {
    const auto* value = Attribute(wanted);
    return value ? *value : std::string();
  }
};

bool Space(char ch);

bool VoidElement(std::string_view name);

// Calls `onTag` for each start and end tag (a self-closing or void element
// gets both) and `onText` for decoded text between them. Comments,
// declarations and processing instructions are skipped, and so is the text
// of script and style elements.
void Scan(std::string_view xml, const std::function<void(const Tag&)>& onTag,
  const std::function<void(std::string_view)>& onText);

// Whitespace collapsed to single spaces and trimmed.
std::string Collapse(std::string_view text);

// ===================== ZIP archive =======================

class Archive {
public:
  explicit Archive(std::string bytes);

  // The archive's own spelling of `name`; names are matched without case
  // as a fallback, since books are often made on Windows or macOS.
  const std::string* Name(std::string_view name) const;

  // nullopt for a missing file; throws when it cannot be unpacked.
  std::optional<std::string> Read(std::string_view name, size_t limit = MaxPartBytes) const;

private:
  struct Item {
    unsigned flags;
    unsigned method;
    uint32_t packed;      // compressed size
    uint32_t size;        // unpacked size
    uint32_t local;       // offset of the local header
  };
  unsigned U16(size_t at) const;
  uint32_t U32(size_t at) const;

  std::string data;
  std::map<std::string, Item, std::less<>> items;
  std::map<std::string, std::string, std::less<>> lower;
  mutable std::mutex mutex;
  mutable size_t unpacked = 0;
  mutable std::set<std::string, std::less<>> charged;
};

// ===================== Book fonts =======================

// A little of the book's CSS: the font-family of simple selectors ("p",
// ".kt", "span.quote") and of style attributes, with @font-face names.
// Sizes, colours, spacing and everything else keep the reader's look.
class Styles {
public:
  void AddSheet(std::string_view css);

  // The font-family list an element asks for, empty when it inherits.
  std::string Family(const std::string& tag, const std::string& classes, const std::string& style) const;

  // The installed font a font-family list names, or nothing for the
  // reader's own (a generic family, or none of them installed).
  explicit Styles(const FontCheck& check);

  std::u16string Resolve(const std::string& family) const;

private:
  struct Selector {
    std::string tag;
    std::vector<std::string> classes;
    int specificity;
    std::string family;
  };
  const FontCheck& installed;
  std::vector<Selector> rules;
  std::map<std::string, std::vector<std::string>> faces;   // @font-face family, lower case: its local() names

  static std::string_view Trim(std::string_view text);

  static std::string Unquote(std::string_view text);

  static size_t BlockEnd(const std::string& text, size_t open);

  // Splits on `separator` outside quotes and brackets.
  static std::vector<std::string> Split(std::string_view text, char separator);

  static std::vector<std::string> List(const std::string& family);

  // The font-family a declaration block sets, from "font-family" or the
  // "font" shorthand ([style] [weight] size[/line-height] family).
  static std::string Declared(std::string_view body);

  void Rule(std::string_view selectors, std::string_view body);

  void FontFace(std::string_view body);

  // An installed font by name, as the platform lists it. Chinese books
  // name their fonts in Chinese, and Windows books name Windows fonts; a
  // Mac has the same faces under other names, tried in turn.
  std::u16string Installed(const std::string& name) const;
};

// ===================== XHTML to Markdown =======================

class Converter {
public:
  explicit Converter(const Archive& source);

  std::string out;
  std::map<std::string, size_t> ids;            // "path" and "path#id" to Markdown offsets
  std::vector<std::string> links;               // target key of each "#epub-N" link
  std::vector<std::string> pictures;            // archive name of each picture
  // A link of a contents page: a chapter that is mostly links within the
  // book, which a book whose own table of contents is sparse still has.
  struct ContentsLink {
    std::string title;
    std::string key;
  };
  std::vector<ContentsLink> contentsLinks;
  std::vector<std::pair<size_t, size_t>> contentsPages;   // where each is in `out`
  // A short paragraph that names a chapter ("第一章 ..."), for a book whose
  // chapter titles are styled paragraphs rather than headings.
  struct Styled {
    std::string title;
    unsigned rank;
    size_t offset;
  };
  std::vector<Styled> styled;
  size_t headings = 0;                          // headings written
  // Text in the book's own fonts, by Markdown offset; outer runs first.
  std::vector<std::u16string> fontFaces;
  std::vector<FontRun> fontRuns;

  // The book's CSS. Its body and paragraph fonts are the reader's own, so
  // only text set apart (quotes in KaiTi, notes in FangSong) changes.
  void UseStyles(const Styles& sheet);

  // Sorts the runs: by start, the longer (outer) first, then by depth.
  void FinishFonts();

  void Chapter(const std::string& path, std::string_view xhtml);

private:
  enum class Kind { Other, Skip, Block, Heading, Quote, List, Item, Pre, Code, Span, Link, Svg, Table, Row, Cell };
  struct Element {
    std::string name;
    Kind kind;
    bool font = false;    // it opened a font span
  };
  struct Container {
    bool quote;           // "> ", else a list item with `marker`
    std::string marker;
    bool used = false;    // the item's first line is written
  };
  struct List {
    bool ordered;
    unsigned next;
  };
  // An open emphasis or link. `start` is where its opener is in `line`,
  // npos once a paragraph break has closed it (it opens again before the
  // next text).
  struct Span {
    std::string opener;
    std::string closer;
    size_t start = std::string::npos;
    size_t end = 0;
  };

  const Archive& archive;
  std::string file, directory;
  std::vector<Element> elements;
  std::vector<Container> containers;
  std::vector<List> lists;
  std::vector<Span> spans;
  unsigned listCount = 0;       // alternates bullets, so adjacent lists stay apart
  int skip = 0, svg = 0, pre = 0, code = 0, table = 0;
  unsigned heading = 0;
  std::string line;             // the open paragraph (or table cell), as Markdown
  bool space = false;           // whitespace seen and not yet written
  std::string codeText;         // inline code or a <pre> block being collected
  std::vector<std::vector<std::string>> rows;
  bool cell = false;
  std::string plain;            // the open paragraph's text, without Markdown
  bool plainSpace = false;
  bool linked = false;          // the open paragraph has a link
  std::vector<ContentsLink> pageLinks;          // this chapter's links within the book
  size_t openLink = std::string::npos;          // the one being read
  size_t textBytes = 0, linkBytes = 0;          // this chapter's text, and how much is in those links
  const Styles* styles = nullptr;
  std::set<std::u16string> baseFaces;
  std::vector<unsigned> fontStack;              // the faces of the open font spans
  std::vector<std::pair<size_t, unsigned>> openRuns;   // font runs being written: start in `out`, face
  std::vector<size_t> runDepths;                // how deep each of fontRuns is

  // Opens a font span when the element asks for a face other than the one
  // around it.
  void OpenFont(const Tag& tag);

  static Kind KindOf(const Tag& tag);

  void Open(const Tag& tag);

  void Close(const std::string& name);

  void End(const Element& element);

  // ----- inline text -----

  void Text(std::string_view input);

  // The pending space, unless it would land just inside an opener ("** x"):
  // then it goes before the openers instead.
  void WriteSpace();

  void OpenSpan(std::string opener, std::string closer);

  // Writes the openers of spans that are not yet in this paragraph; they
  // wait for text so that an empty span leaves no stray markers.
  void Reopen();

  void CloseSpan();

  void Finish(const Span& span);

  void Break();

  // A picture standing for a character the fonts may lack (a "gaiji") is
  // sized in em by its style, or is one em high by its class; returns the
  // Markdown title that keeps that size ("em:WxH"), or nothing.
  static std::string EmSize(const Tag& tag);

  void Picture(const std::string& src, const std::string& alt, const std::string& title = {});

  // The Markdown target of a link: web links as they are, links within the
  // book as "#epub-N".
  std::string Target(const std::string& href);

  void CodeSpan();

  static std::string Escape(const std::string& text, const char* special);

  void CodeBlock();

  // ----- blocks -----

  void EndParagraph();

  // Writes a block, each line behind the quote and list prefixes, followed
  // by a blank line.
  void Write(const std::string& block);

  // Adds text to `out`, turning font markers into runs.
  void Append(std::string_view text);

  void EndCell();

  void WriteTable();
};

} // namespace macmr::core::epub
