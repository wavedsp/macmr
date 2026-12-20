/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/Epub.cpp
 *
 *  PURPOSE:   See epub.h. Text and path helpers, a forgiving HTML/XML
 *             tokenizer (EPUB 2 books are often not well-formed XML, and use
 *             HTML entities an XML parser rejects), and the package and table
 *             of contents readers that put a book together. The ZIP reader
 *             is EpubArchive.cpp, the CSS fonts EpubStyles.cpp and the XHTML
 *             to Markdown converter EpubConverter.cpp. Port of WinMR src/epub.cpp; the font
 *             list WinMR read from Windows comes from the caller's
 *             FontCheck instead.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "core/EpubInternal.h"
#include "core/MdDocument.h"
#include "core/PlainText.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>

#include <fstream>
#include <memory>

namespace macmr::core::epub {

bool IsEpubFile(const std::filesystem::path& path) {
  return Lower(path.extension().string()) == ".epub";
}

namespace {

bool Numbered(std::u16string_view target, std::string_view prefix, size_t& index) {
  if (target.size() <= prefix.size() || target.size() > prefix.size() + 9) return false;
  for (size_t i = 0; i < prefix.size(); ++i) {
    if (target[i] != static_cast<char16_t>(prefix[i])) return false;
  }
  size_t value = 0;
  for (size_t i = prefix.size(); i < target.size(); ++i) {
    if (target[i] < u'0' || target[i] > u'9') return false;
    value = value * 10 + static_cast<size_t>(target[i] - u'0');
  }
  index = value;
  return true;
}

} // namespace

bool LinkIndex(std::u16string_view target, size_t& index) {
  if (!target.empty() && target.front() == u'#') target.remove_prefix(1);
  return Numbered(target, LinkPrefix, index);
}

bool PictureIndex(std::u16string_view target, size_t& index) {
  return Numbered(target, PicturePrefix, index);
}

// ===================== Text and paths =======================

// UTF-8 to UTF-16 that never throws; the parts are made valid by Utf8,
// so the fallback is only a guard.
std::u16string Widen(std::string_view text) {
  try {
    return FromUtf8(text);
  } catch (const std::exception&) {
    return DecodeWindows1252(text);
  }
}

// UTF-16 to UTF-8 that never throws: a lone surrogate becomes U+FFFD.
std::string Narrow(std::u16string_view text) {
  std::u16string clean;
  clean.reserve(text.size());
  for (size_t i = 0; i < text.size(); ++i) {
    const char16_t ch = text[i];
    if (ch >= 0xd800 && ch <= 0xdbff && i + 1 < text.size() && text[i + 1] >= 0xdc00 && text[i + 1] <= 0xdfff) {
      clean += ch;
      clean += text[++i];
    } else if (ch >= 0xd800 && ch <= 0xdfff) clean += u'\ufffd';
    else clean += ch;
  }
  return ToUtf8(clean);
}

// A part's text as UTF-8: UTF-8 (the EPUB rule), UTF-16 with a byte order
// mark, or Windows-1252 for old books that are neither.
std::string Utf8(std::string bytes) {
  if (StartsWith(bytes, "\xEF\xBB\xBF")) bytes.erase(0, 3);
  else if (StartsWith(bytes, "\xFF\xFE") || StartsWith(bytes, "\xFE\xFF")) {
    const bool big = bytes[0] == '\xFE';
    std::u16string wide;
    for (size_t i = 2; i + 1 < bytes.size(); i += 2) {
      const auto a = static_cast<unsigned char>(bytes[i]);
      const auto b = static_cast<unsigned char>(bytes[i + 1]);
      wide += static_cast<char16_t>(big ? (a << 8 | b) : (b << 8 | a));
    }
    return Narrow(wide);
  }
  if (IsValidUtf8(bytes)) return bytes;
  return Narrow(DecodeWindows1252(bytes));
}

// Decodes HTML character references (&amp; &#160; &nbsp; ...).
std::string Decode(std::string_view text) {
  if (text.find('&') == std::string_view::npos) return std::string(text);
  std::string result;
  result.reserve(text.size());
  for (size_t i = 0; i < text.size();) {
    if (text[i] == '&') {
      const auto semicolon = text.find(';', i + 1);
      if (semicolon != std::string_view::npos && semicolon - i <= 40 && semicolon > i + 1) {
        const auto entity = text.substr(i, semicolon - i + 1);
        const bool plain = std::all_of(entity.begin() + 1, entity.end() - 1, [](char ch) {
          return (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '#';
        });
        if (plain) {
          result += Narrow(DecodeHtmlEntity(entity));
          i = semicolon + 1;
          continue;
        }
      }
    }
    result += text[i++];
  }
  return result;
}

std::string PercentDecode(std::string_view text) {
  std::string result;
  const auto digit = [](char ch) {
    if (ch >= '0' && ch <= '9') return ch - '0';
    if (ch >= 'a' && ch <= 'f') return ch - 'a' + 10;
    if (ch >= 'A' && ch <= 'F') return ch - 'A' + 10;
    return -1;
  };
  for (size_t i = 0; i < text.size(); ++i) {
    if (text[i] == '%' && i + 2 < text.size() && digit(text[i + 1]) >= 0 && digit(text[i + 2]) >= 0) {
      result += static_cast<char>(digit(text[i + 1]) * 16 + digit(text[i + 2]));
      i += 2;
    } else result += text[i];
  }
  return result;
}

std::string Directory(std::string_view file) {
  const auto slash = file.rfind('/');
  return slash == std::string_view::npos ? std::string() : std::string(file.substr(0, slash + 1));
}

// "http:", "mailto:" and the like; a single letter is a drive, not a scheme.
bool HasScheme(std::string_view href) {
  const auto colon = href.find(':');
  if (colon == std::string_view::npos || colon < 2) return false;
  return std::all_of(href.begin(), href.begin() + static_cast<std::ptrdiff_t>(colon), [](char ch) {
    return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '+' || ch == '-' || ch == '.';
  });
}

// An archive path from `href` (without its fragment) relative to
// `directory`, with "." and ".." resolved.
std::string Join(std::string_view directory, std::string_view href) {
  const auto decoded = PercentDecode(href);
  const std::string combined = StartsWith(decoded, '/') ? decoded.substr(1) : std::string(directory) + decoded;
  std::vector<std::string> parts;
  size_t start = 0;
  while (start <= combined.size()) {
    auto end = combined.find('/', start);
    if (end == std::string::npos) end = combined.size();
    const auto part = combined.substr(start, end - start);
    if (part == "..") { if (!parts.empty()) parts.pop_back(); }
    else if (!part.empty() && part != ".") parts.push_back(part);
    start = end + 1;
  }
  std::string result;
  for (const auto& part : parts) result += (result.empty() ? "" : "/") + part;
  return result;
}

// The canonical "path" or "path#fragment" key of an in-book link target;
// "#fragment" alone is in `current`, the file that holds the link.
std::string TargetKey(const Archive& archive, std::string_view directory, std::string_view href,
  std::string_view current) {
  const auto hash = href.find('#');
  auto file = href.substr(0, hash);
  if (const auto query = file.find('?'); query != std::string_view::npos) file = file.substr(0, query);
  std::string path(current);
  if (!file.empty()) path = Join(directory, file);
  if (const auto* actual = archive.Name(path)) path = *actual;
  if (hash == std::string_view::npos) return path;
  return path + "#" + PercentDecode(href.substr(hash + 1));
}

bool HasWord(std::string_view text, std::string_view word) {
  size_t start = 0;
  while (start < text.size()) {
    auto end = text.find(' ', start);
    if (end == std::string_view::npos) end = text.size();
    if (text.substr(start, end - start) == word) return true;
    start = end + 1;
  }
  return false;
}

// ===================== Tokenizer =======================

bool Space(char ch) { return ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\f'; }

bool VoidElement(std::string_view name) {
  static const char* const names[] = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
    "param", "source", "track", "wbr"};
  return std::any_of(std::begin(names), std::end(names), [&](const char* known) { return name == known; });
}

// Calls `onTag` for each start and end tag (a self-closing or void element
// gets both) and `onText` for decoded text between them. Comments,
// declarations and processing instructions are skipped, and so is the text
// of script and style elements.
void Scan(std::string_view xml, const std::function<void(const Tag&)>& onTag,
  const std::function<void(std::string_view)>& onText) {
  size_t i = 0;
  const auto find = [&](std::string_view what, size_t from) {
    const auto at = xml.find(what, from);
    return at == std::string_view::npos ? xml.size() : at;
  };
  while (i < xml.size()) {
    if (xml[i] != '<') {
      const auto next = find("<", i);
      onText(Decode(xml.substr(i, next - i)));
      i = next;
      continue;
    }
    const auto rest = xml.substr(i);
    if (StartsWith(rest, "<!--")) { i = std::min(xml.size(), find("-->", i + 4) + 3); continue; }
    if (StartsWith(rest, "<![CDATA[")) {
      const auto end = find("]]>", i + 9);
      onText(xml.substr(i + 9, end - i - 9));
      i = std::min(xml.size(), end + 3);
      continue;
    }
    if (rest.size() > 1 && (rest[1] == '!' || rest[1] == '?')) { i = std::min(xml.size(), find(">", i) + 1); continue; }
    size_t j = i + 1;
    Tag tag;
    if (j < xml.size() && xml[j] == '/') { tag.closing = true; ++j; }
    const size_t nameStart = j;
    while (j < xml.size() && (isalnum(static_cast<unsigned char>(xml[j])) || (xml[j] && strchr(":-_.", xml[j])))) ++j;
    if (j == nameStart) {
      onText("<");
      ++i;
      continue;
    }
    tag.name = Lower(xml.substr(nameStart, j - nameStart));
    if (const auto colon = tag.name.rfind(':'); colon != std::string::npos) tag.name.erase(0, colon + 1);
    while (j < xml.size()) {
      while (j < xml.size() && Space(xml[j])) ++j;
      if (j >= xml.size()) break;
      if (xml[j] == '>') { ++j; break; }
      if (xml[j] == '/') { tag.empty = true; ++j; continue; }
      const size_t keyStart = j;
      while (j < xml.size() && !Space(xml[j]) && xml[j] != '=' && xml[j] != '>' && xml[j] != '/') ++j;
      if (j == keyStart) { ++j; continue; }
      auto key = Lower(xml.substr(keyStart, j - keyStart));
      while (j < xml.size() && Space(xml[j])) ++j;
      std::string_view value;
      if (j < xml.size() && xml[j] == '=') {
        ++j;
        while (j < xml.size() && Space(xml[j])) ++j;
        if (j < xml.size() && (xml[j] == '"' || xml[j] == '\'')) {
          const auto end = find(std::string_view(&xml[j], 1), j + 1);
          value = xml.substr(j + 1, end - j - 1);
          j = std::min(xml.size(), end + 1);
        } else {
          const size_t valueStart = j;
          while (j < xml.size() && !Space(xml[j]) && xml[j] != '>') ++j;
          value = xml.substr(valueStart, j - valueStart);
        }
      }
      tag.attributes.emplace_back(std::move(key), Decode(value));
    }
    i = j;
    if (tag.closing) {
      if (!VoidElement(tag.name)) onTag(tag);
      continue;
    }
    if (VoidElement(tag.name)) tag.empty = true;
    onTag(tag);
    if (tag.empty) {
      Tag end;
      end.name = tag.name;
      end.closing = true;
      onTag(end);
    } else if (tag.name == "script" || tag.name == "style") {
      // Raw text up to the matching end tag, which is then read normally.
      size_t at = find("</", i);
      while (at < xml.size() && Lower(xml.substr(at + 2, tag.name.size())) != tag.name) at = find("</", at + 2);
      i = at;
    }
  }
}

// Whitespace collapsed to single spaces and trimmed.
std::string Collapse(std::string_view text) {
  std::string result;
  bool space = false;
  for (const char ch : text) {
    if (Space(ch)) { space = true; continue; }
    if (space && !result.empty()) result += ' ';
    space = false;
    result += ch;
  }
  return result;
}

namespace {

// ===================== Package and contents =======================

struct Item {
  std::string path;
  std::string type;
  std::string properties;
};

struct Pending {
  std::string title;
  std::string href;
  unsigned level;
  bool done = false;
};

// EPUB 3: the <nav epub:type="toc"> of the navigation document.
std::vector<Pending> NavContents(std::string_view xhtml) {
  std::vector<Pending> entries;
  std::vector<size_t> open;     // index in `entries` of each open <li>
  int navs = 0, tocNav = 0;     // open <nav> elements; the toc's depth, 0 when outside
  unsigned depth = 0;           // <ol> nesting inside the toc
  bool finished = false;
  Scan(xhtml, [&](const Tag& tag) {
    if (finished) return;
    if (tag.name == "nav") {
      if (!tag.closing) {
        ++navs;
        if (!tocNav && HasWord(tag.Value("epub:type"), "toc")) tocNav = navs;
      } else {
        if (navs == tocNav) finished = true;
        --navs;
      }
      return;
    }
    if (!tocNav) return;
    if (tag.name == "ol" || tag.name == "ul") {
      if (!tag.closing) {
        ++depth;
        if (!open.empty()) entries[open.back()].done = true;
      } else if (depth) --depth;
    } else if (tag.name == "li") {
      if (!tag.closing) {
        if (entries.size() >= MaxContents) { finished = true; return; }
        entries.push_back({{}, {}, std::clamp(depth, 1u, MaxDepth)});
        open.push_back(entries.size() - 1);
      } else if (!open.empty()) {
        entries[open.back()].done = true;
        open.pop_back();
      }
    } else if (tag.name == "a" && !tag.closing && !open.empty() && !entries[open.back()].done) {
      auto& entry = entries[open.back()];
      if (entry.href.empty()) entry.href = tag.Value("href");
    }
  }, [&](std::string_view text) {
    if (finished || !tocNav || open.empty() || entries[open.back()].done) return;
    entries[open.back()].title += text;
  });
  return entries;
}

// EPUB 2: the navMap of the NCX file.
std::vector<Pending> NcxContents(std::string_view xml) {
  std::vector<Pending> entries;
  std::vector<size_t> open;
  bool label = false;           // inside <navLabel><text>
  bool inLabel = false;
  Scan(xml, [&](const Tag& tag) {
    if (tag.name == "navpoint") {
      if (!tag.closing) {
        if (entries.size() >= MaxContents) return;
        if (!open.empty()) entries[open.back()].done = true;
        entries.push_back({{}, {}, std::clamp(static_cast<unsigned>(open.size() + 1), 1u, MaxDepth)});
        open.push_back(entries.size() - 1);
      } else if (!open.empty()) {
        entries[open.back()].done = true;
        open.pop_back();
      }
    } else if (tag.name == "navlabel") inLabel = !tag.closing;
    else if (tag.name == "text") label = !tag.closing && inLabel;
    else if (tag.name == "content" && !tag.closing && !open.empty() && !entries[open.back()].done) {
      auto& entry = entries[open.back()];
      if (entry.href.empty()) entry.href = tag.Value("src");
    }
  }, [&](std::string_view text) {
    if (label && !open.empty() && !entries[open.back()].done) entries[open.back()].title += text;
  });
  return entries;
}

std::string Required(const Archive& archive, std::string_view name) {
  auto bytes = archive.Read(name);
  if (!bytes) throw Damaged();
  return Utf8(std::move(*bytes));
}

// Font obfuscation is listed in encryption.xml too; it hides only fonts,
// which are never read. Anything else means the text is encrypted.
void CheckProtection(const Archive& archive) {
  if (archive.Name("META-INF/rights.xml")) throw std::runtime_error("This EPUB is protected (DRM) and cannot be shown.");
  const auto encryption = archive.Read("META-INF/encryption.xml");
  if (!encryption) return;
  bool protectedText = false;
  Scan(Utf8(*encryption), [&](const Tag& tag) {
    if (tag.name != "encryptionmethod" || tag.closing) return;
    const auto algorithm = tag.Value("algorithm");
    if (algorithm != "http://www.idpf.org/2008/embedding" && algorithm != "http://ns.adobe.com/pdf/enc#RC")
      protectedText = true;
  }, [](std::string_view) {});
  if (protectedText) throw std::runtime_error("This EPUB is protected (DRM) and cannot be shown.");
}

// Whether a Markdown paragraph line shows just `title`: emphasis, escapes
// and link targets aside, and not already a heading, quote or list item.
bool IsTitleLine(std::string_view line, const std::u16string& title) {
  if (line.empty() || strchr("#> -+|`", line[0]) || StartsWith(line, "* ")) return false;
  std::string shown;
  for (size_t i = 0; i < line.size(); ++i) {
    const char ch = line[i];
    if (ch == '\\' && i + 1 < line.size()) shown += line[++i];
    else if (ch == '!' && i + 1 < line.size() && line[i + 1] == '[') return false;    // a picture
    else if (ch == ']' && i + 1 < line.size() && line[i + 1] == '(') {
      const auto close = line.find(')', i);
      if (close == std::string_view::npos) return false;
      i = close;
    } else if (!strchr("*_[", ch)) shown += ch;
  }
  const auto squeeze = [](std::string_view text) {
    std::string result;
    for (const char ch : text) if (!Space(ch)) result += ch;
    return result;
  };
  return !shown.empty() && squeeze(shown) == squeeze(Narrow(title));
}

} // namespace

Book Parse(std::string bytes, const FontCheck& fonts) {
  Book book;
  auto archive = std::make_shared<const Archive>(std::move(bytes));
  CheckProtection(*archive);

  // META-INF/container.xml names the package file.
  std::string package;
  Scan(Required(*archive, "META-INF/container.xml"), [&](const Tag& tag) {
    if (tag.name == "rootfile" && !tag.closing && package.empty()) {
      const auto type = tag.Value("media-type");
      if (type.empty() || type == "application/oebps-package+xml") package = tag.Value("full-path");
    }
  }, [](std::string_view) {});
  if (package.empty()) throw std::runtime_error("This EPUB has no package file.");
  package = Join("", package);
  const auto packageDirectory = Directory(package);

  // The package: title, manifest, and the spine (the reading order).
  std::map<std::string, Item> manifest;
  std::vector<std::string> spine;
  std::string ncxId;
  bool metadata = false, title = false;
  std::string titleText;
  Scan(Required(*archive, package), [&](const Tag& tag) {
    if (tag.name == "metadata") metadata = !tag.closing;
    else if (tag.name == "title" && metadata) {
      title = !tag.closing && titleText.empty();
    } else if (tag.name == "item" && !tag.closing) {
      const auto href = tag.Value("href");
      if (!href.empty()) {
        auto path = Join(packageDirectory, href.substr(0, href.find('#')));
        if (const auto* actual = archive->Name(path)) path = *actual;
        manifest[tag.Value("id")] = {path, Lower(tag.Value("media-type")), tag.Value("properties")};
      }
    } else if (tag.name == "spine" && !tag.closing) ncxId = tag.Value("toc");
    else if (tag.name == "itemref" && !tag.closing) spine.push_back(tag.Value("idref"));
  }, [&](std::string_view text) {
    if (title) titleText += text;
  });
  book.title = Widen(Collapse(titleText));

  // Each file is read once, however many ids or itemrefs name it.
  Styles styles(fonts);
  std::set<std::string> sheets;
  for (const auto& [id, item] : manifest) {
    if (item.type != "text/css" || !sheets.insert(item.path).second) continue;
    if (const auto css = archive->Read(item.path)) styles.AddSheet(Utf8(*css));
  }
  Converter converter(*archive);
  converter.UseStyles(styles);
  size_t chapters = 0;
  std::set<std::string> read;
  for (const auto& id : spine) {
    const auto found = manifest.find(id);
    if (found == manifest.end()) continue;
    const auto& item = found->second;
    if (item.type != "application/xhtml+xml" && item.type != "text/html" && item.type != "application/xml" &&
      item.type != "text/xml" && !item.type.empty())
      continue;
    if (!read.insert(item.path).second) continue;
    auto part = archive->Read(item.path);
    if (!part) continue;
    converter.Chapter(item.path, Utf8(std::move(*part)));
    ++chapters;
  }
  if (!chapters) throw std::runtime_error("This EPUB has no readable chapters.");

  const auto offsetOf = [&](const std::string& key) -> size_t {
    if (const auto found = converter.ids.find(key); found != converter.ids.end()) return found->second;
    if (const auto hash = key.find('#'); hash != std::string::npos) {
      if (const auto found = converter.ids.find(key.substr(0, hash)); found != converter.ids.end()) return found->second;
    }
    return std::string::npos;
  };
  for (const auto& key : converter.links) book.anchors.push_back(offsetOf(key));

  // The table of contents: EPUB 3 nav, else the EPUB 2 NCX.
  std::vector<Pending> entries;
  std::string contentsDirectory;
  for (const auto& [id, item] : manifest) {
    if (!HasWord(item.properties, "nav")) continue;
    if (const auto nav = archive->Read(item.path)) {
      entries = NavContents(Utf8(*nav));
      contentsDirectory = Directory(item.path);
    }
    break;
  }
  if (entries.empty()) {
    auto ncx = manifest.find(ncxId);
    if (ncx == manifest.end()) {
      ncx = std::find_if(manifest.begin(), manifest.end(), [](const auto& entry) {
        return entry.second.type == "application/x-dtbncx+xml";
      });
    }
    if (ncx != manifest.end()) {
      if (const auto xml = archive->Read(ncx->second.path)) {
        entries = NcxContents(Utf8(*xml));
        contentsDirectory = Directory(ncx->second.path);
      }
    }
  }
  // An entry without a target of its own (a heading in the nav) leads to
  // where the next entry does.
  size_t next = std::string::npos;
  std::vector<Entry> contents;
  for (auto it = entries.rbegin(); it != entries.rend(); ++it) {
    const auto text = Collapse(it->title);
    size_t offset = std::string::npos;
    if (!it->href.empty() && !HasScheme(it->href)) offset = offsetOf(TargetKey(*archive, contentsDirectory, it->href));
    if (offset == std::string::npos) offset = next;
    if (text.empty() || offset == std::string::npos) continue;
    next = offset;
    contents.push_back({Widen(text), it->level, offset});
  }
  std::reverse(contents.begin(), contents.end());

  // Many converted books list only their parts, or nothing, in the table of
  // contents, and keep the chapters on contents pages or as styled
  // paragraphs. Those fill it in when they name more places than the book's
  // own contents (or, without one, its headings) does, each nested under
  // the entry it falls in.
  std::vector<Entry> added;     // the entries supplement adds, at their final level
  const auto supplement = [&](std::vector<Entry> found) {
    std::set<size_t> offsets;
    std::set<std::u16string> titles;
    for (const auto& entry : contents) {
      offsets.insert(entry.offset);
      titles.insert(entry.title);
    }
    std::vector<Entry> fresh;
    for (auto& entry : found) {
      if (entry.title.empty() || entry.offset == std::string::npos || titles.count(entry.title) != 0 ||
        !offsets.insert(entry.offset).second)
        continue;
      fresh.push_back(std::move(entry));
    }
    if (fresh.size() <= contents.size() || (contents.empty() && fresh.size() <= converter.headings)) return false;
    std::vector<std::pair<Entry, bool>> all;     // the entry, and whether it is new
    for (auto& entry : contents) all.emplace_back(std::move(entry), false);
    for (auto& entry : fresh) all.emplace_back(std::move(entry), true);
    std::stable_sort(all.begin(), all.end(), [](const auto& a, const auto& b) { return a.first.offset < b.first.offset; });
    contents.clear();
    unsigned parent = 0;
    for (auto& [entry, isNew] : all) {
      if (isNew) entry.level = std::min(parent + entry.level, MaxDepth);
      else parent = entry.level;
      if (isNew) added.push_back(entry);
      contents.push_back(std::move(entry));
      if (contents.size() >= MaxContents) break;
    }
    return true;
  };
  // A "back to the contents" link leads to a contents page, not a chapter.
  const auto onContentsPage = [&](size_t offset) {
    return std::any_of(converter.contentsPages.begin(), converter.contentsPages.end(),
      [&](const auto& page) { return offset >= page.first && offset < page.second; });
  };
  std::vector<Entry> linked;
  for (const auto& link : converter.contentsLinks) {
    const auto offset = offsetOf(link.key);
    if (!onContentsPage(offset)) linked.push_back({Widen(link.title), 1, offset});
  }
  if (!supplement(std::move(linked))) {
    bool used[4] = {};
    for (const auto& paragraph : converter.styled) used[paragraph.rank] = true;
    std::vector<Entry> styled;
    for (const auto& paragraph : converter.styled) {
      unsigned level = 1;
      for (unsigned rank = 1; rank < paragraph.rank; ++rank) level += used[rank] ? 1 : 0;
      styled.push_back({Widen(paragraph.title), level, paragraph.offset});
    }
    if (styled.size() >= 2) supplement(std::move(styled));
  }
  // Levels may skip (a nav that starts at depth 2); each entry is at most
  // one deeper than the one before, so the sidebar tree stays well formed.
  unsigned previous = 0;
  for (auto& entry : contents) {
    entry.level = std::min(entry.level, previous + 1);
    previous = entry.level;
  }
  // The paragraphs those entries lead to become headings, so they look
  // like chapter titles; every later offset moves along with the text.
  std::vector<std::pair<size_t, size_t>> inserted;   // where, and how many bytes
  std::sort(added.begin(), added.end(), [](const Entry& a, const Entry& b) { return a.offset < b.offset; });
  std::string& out = converter.out;
  std::string promoted;
  size_t copied = 0;
  for (const auto& entry : added) {
    const auto start = entry.offset;
    if (start < copied || start >= out.size() || (start && out[start - 1] != '\n')) continue;
    const auto end = out.find('\n', start);
    if (end == std::string::npos || out.compare(end, 2, "\n\n") || !IsTitleLine(std::string_view(out).substr(start, end - start), entry.title))
      continue;
    const auto marks = std::string(std::min(entry.level, 6u), '#') + " ";
    promoted.append(out, copied, start - copied);
    promoted += marks;
    copied = start;
    inserted.emplace_back(start, marks.size());
  }
  if (!inserted.empty()) {
    promoted.append(out, copied, std::string::npos);
    out = std::move(promoted);
    const auto moved = [&](size_t offset) {
      if (offset == std::string::npos) return offset;
      size_t shift = 0;
      for (const auto& [at, size] : inserted) {
        if (at >= offset) break;
        shift += size;
      }
      return offset + shift;
    };
    for (auto& anchor : book.anchors) anchor = moved(anchor);
    for (auto& entry : contents) entry.offset = moved(entry.offset);
    for (auto& run : converter.fontRuns) {
      run.start = moved(run.start);
      run.end = moved(run.end);
    }
  }
  converter.FinishFonts();
  book.fonts.faces = std::move(converter.fontFaces);
  book.fonts.runs = std::move(converter.fontRuns);
  book.contents = std::move(contents);
  book.markdown = std::move(converter.out);
  book.pictures = std::move(converter.pictures);
  book.archive = std::move(archive);
  return book;
}

Book Read(const std::filesystem::path& path, const FontCheck& fonts) {
  std::error_code error;
  const auto size = std::filesystem::file_size(path, error);
  if (error) throw std::runtime_error("The file cannot be read.");
  if (size > MaxBookBytes) throw std::runtime_error("This book is too large to show.");
  std::ifstream input(path, std::ios::binary);
  std::string bytes(static_cast<size_t>(size), '\0');
  if (!input.read(bytes.data(), static_cast<std::streamsize>(bytes.size()))) throw std::runtime_error("The file cannot be read.");
  return Parse(std::move(bytes), fonts);
}

} // namespace macmr::core::epub
