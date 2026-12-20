/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/EpubConverter.cpp
 *
 *  PURPOSE:   The XHTML to Markdown converter: headings, paragraphs,
 *             emphasis, lists, quotes, code, tables, pictures, links and
 *             font runs, chapter by chapter. Port of WinMR src/epub.cpp.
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

namespace macmr::core::epub {

namespace {

// Font markers in a paragraph being built: FontOpen, the face number and
// FontFace start a run in that face (0 for the reader's own); FontClose
// ends it. Write takes them out and records the runs.
constexpr char FontOpen = '\x01', FontFace = '\x02', FontClose = '\x03';

// The last character `text` shows before `end`, markers aside; 0 when none.
char LastShown(const std::string& text, size_t end) {
  while (end) {
    const char ch = text[end - 1];
    if (ch == FontClose) {
      --end;
    } else if (ch == FontFace) {
      const auto open = text.rfind(FontOpen, end - 1);
      if (open == std::string::npos) return 0;
      end = open;
    } else return ch;
  }
  return 0;
}

// How many bytes of markers start `text`.
size_t MarkerPrefix(std::string_view text) {
  size_t at = 0;
  while (at < text.size()) {
    if (text[at] == FontClose) ++at;
    else if (text[at] == FontOpen) {
      const auto end = text.find(FontFace, at);
      if (end == std::string_view::npos) break;
      at = end + 1;
    } else break;
  }
  return at;
}

std::string WithoutMarkers(std::string_view text) {
  std::string result;
  for (size_t at = 0; at < text.size(); ++at) {
    if (const auto skip = MarkerPrefix(text.substr(at))) at += skip - 1;
    else result += text[at];
  }
  return result;
}

} // namespace

Converter::Converter(const Archive& source) : archive(source) {}

void Converter::UseStyles(const Styles& sheet) {
  styles = &sheet;
  for (const char* tag : {"html", "body", "div", "p"}) {
    if (auto face = sheet.Resolve(sheet.Family(tag, {}, {})); !face.empty()) baseFaces.insert(std::move(face));
  }
}

void Converter::FinishFonts() {
  std::vector<size_t> order(fontRuns.size());
  for (size_t i = 0; i < order.size(); ++i) order[i] = i;
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
    const auto& x = fontRuns[a];
    const auto& y = fontRuns[b];
    if (x.start != y.start) return x.start < y.start;
    if (x.end != y.end) return x.end > y.end;
    return runDepths[a] < runDepths[b];
  });
  std::vector<FontRun> sorted;
  for (const auto i : order) sorted.push_back(fontRuns[i]);
  fontRuns = std::move(sorted);
  runDepths.clear();
}

void Converter::Chapter(const std::string& path, std::string_view xhtml) {
  if (!out.empty()) Write("---");
  file = path;
  directory = Directory(path);
  ids.emplace(path, out.size());
  elements.clear();
  containers.clear();
  lists.clear();
  spans.clear();
  fontStack.clear();
  skip = svg = pre = code = table = 0;
  heading = 0;
  cell = false;
  line.clear();
  space = false;
  plain.clear();
  plainSpace = linked = false;
  pageLinks.clear();
  openLink = std::string::npos;
  textBytes = linkBytes = 0;
  Scan(xhtml, [this](const Tag& tag) { tag.closing ? Close(tag.name) : Open(tag); },
    [this](std::string_view text) { Text(text); });
  while (!elements.empty()) Close(elements.back().name);
  EndParagraph();
  if (pageLinks.size() >= 3 && linkBytes * 10 >= textBytes * 6) {
    contentsPages.emplace_back(ids[path], out.size());
    for (auto& link : pageLinks) {
      if (!link.title.empty()) contentsLinks.push_back(std::move(link));
    }
  }
  if (out.size() > MaxMarkdownBytes) throw std::runtime_error("This book is too large to show.");
}

void Converter::OpenFont(const Tag& tag) {
  const auto family = styles->Family(tag.name, tag.Value("class"), tag.Value("style"));
  if (family.empty()) return;
  const auto resolved = styles->Resolve(family);
  unsigned face = 0;
  if (!resolved.empty() && baseFaces.count(resolved) == 0) {
    const auto found = std::find(fontFaces.begin(), fontFaces.end(), resolved);
    face = static_cast<unsigned>(found - fontFaces.begin()) + 1;
    if (found == fontFaces.end()) fontFaces.push_back(resolved);
  }
  if (face == (fontStack.empty() ? 0u : fontStack.back())) return;
  OpenSpan(FontOpen + std::to_string(face) + FontFace, std::string(1, FontClose));
  fontStack.push_back(face);
  elements.back().font = true;
}

Converter::Kind Converter::KindOf(const Tag& tag) {
  const auto& name = tag.name;
  static const char* const skipped[] = {"head", "script", "style", "title", "template", "rp", "noscript"};
  static const char* const blocks[] = {"p", "div", "section", "article", "header", "footer", "aside", "nav", "main",
    "figure", "figcaption", "address", "center", "body", "html", "dl", "dt", "dd", "caption", "details", "summary",
    "hgroup", "legend", "fieldset", "form", "option"};
  static const char* const spans[] = {"b", "strong", "i", "em", "cite", "dfn", "var", "del", "s", "strike"};
  const auto in = [&](const auto& list) {
    return std::any_of(std::begin(list), std::end(list), [&](const char* known) { return name == known; });
  };
  if (tag.Attribute("hidden")) return Kind::Skip;
  // Printed page numbers (<span epub:type="pagebreak">12</span>) are not text.
  if (HasWord(tag.Value("epub:type"), "pagebreak") || HasWord(tag.Value("role"), "doc-pagebreak")) return Kind::Skip;
  if (in(skipped)) return Kind::Skip;
  if (name.size() == 2 && name[0] == 'h' && name[1] >= '1' && name[1] <= '6') return Kind::Heading;
  if (name == "blockquote") return Kind::Quote;
  if (name == "ul" || name == "ol" || name == "menu") return Kind::List;
  if (name == "li") return Kind::Item;
  if (name == "pre" || name == "listing" || name == "xmp") return Kind::Pre;
  if (name == "code" || name == "kbd" || name == "samp" || name == "tt") return Kind::Code;
  if (in(spans)) return Kind::Span;
  if (name == "a") return Kind::Link;
  if (name == "svg") return Kind::Svg;
  if (name == "table") return Kind::Table;
  if (name == "tr") return Kind::Row;
  if (name == "td" || name == "th") return Kind::Cell;
  if (in(blocks)) return Kind::Block;
  return Kind::Other;
}

void Converter::Open(const Tag& tag) {
  if (skip) {
    if (!tag.empty) elements.push_back({tag.name, Kind::Other});
    return;
  }
  // Ids are link targets; a link lands at the start of the block that holds it.
  for (const auto* key : {"id", "name"}) {
    if (const auto* id = tag.Attribute(key); id && !id->empty() && (key[0] == 'i' || tag.name == "a"))
      ids.emplace(file + "#" + *id, out.size());
  }
  if (tag.name == "img" || (tag.name == "image" && svg)) {
    Picture(tag.Value(tag.name == "img" ? "src" : "href"), tag.Value("alt"), EmSize(tag));
    if (!tag.empty) elements.push_back({tag.name, Kind::Other});
    return;
  }
  if (tag.name == "br") {
    Break();
    elements.push_back({tag.name, Kind::Other});
    return;
  }
  if (tag.name == "hr") {
    EndParagraph();
    if (!cell) Write("---");
    elements.push_back({tag.name, Kind::Other});
    return;
  }
  auto kind = KindOf(tag);
  if (pre && kind != Kind::Skip) kind = Kind::Other;   // only the text matters in a code block
  if (code && kind != Kind::Skip) kind = Kind::Other;
  if (table > 1 && (kind == Kind::Table || kind == Kind::Row || kind == Kind::Cell)) kind = Kind::Block;
  elements.push_back({tag.name, kind});
  switch (kind) {
    case Kind::Skip: ++skip; break;
    case Kind::Svg: ++svg; break;
    case Kind::Block:
      EndParagraph();
      if (tag.name == "dt") OpenSpan("**", "**");
      break;
    case Kind::Heading:
      EndParagraph();
      if (!cell) heading = static_cast<unsigned>(tag.name[1] - '0');
      break;
    case Kind::Quote:
      EndParagraph();
      if (!cell) containers.push_back({true, {}});
      break;
    case Kind::List: {
      EndParagraph();
      const auto start = tag.Value("start");
      lists.push_back({tag.name == "ol", start.empty() ? 1u : static_cast<unsigned>(std::clamp(atoi(start.c_str()), 0, 999999999))});
      ++listCount;
      break;
    }
    case Kind::Item: {
      EndParagraph();
      if (cell) break;
      std::string marker;
      if (!lists.empty() && lists.back().ordered) marker = std::to_string(lists.back().next++) + (listCount % 2 ? ". " : ") ");
      else marker = listCount % 2 ? "- " : "* ";
      containers.push_back({false, marker});
      break;
    }
    case Kind::Pre:
      EndParagraph();
      ++pre;
      codeText.clear();
      break;
    case Kind::Code:
      Reopen();
      WriteSpace();
      ++code;
      codeText.clear();
      break;
    case Kind::Span: {
      const auto& name = tag.name;
      if (name == "b" || name == "strong") OpenSpan("**", "**");
      else if (name == "del" || name == "s" || name == "strike") OpenSpan("~~", "~~");
      else OpenSpan("*", "*");
      break;
    }
    case Kind::Link: {
      const auto href = tag.Value("href");
      const bool inLink = std::any_of(spans.begin(), spans.end(), [](const Span& span) { return span.opener == "["; });
      if (href.empty() || inLink) {
        elements.back().kind = Kind::Other;
        break;
      }
      OpenSpan("[", "](<" + Target(href) + ">)");
      linked = true;
      if (!HasScheme(href)) {
        pageLinks.push_back({{}, links.back()});
        openLink = pageLinks.size() - 1;
      }
      break;
    }
    case Kind::Table:
      if (++table == 1) {
        EndParagraph();
        rows.clear();
      }
      break;
    case Kind::Row:
      if (table == 1) {
        EndCell();
        rows.emplace_back();
      }
      break;
    case Kind::Cell:
      if (table == 1) {
        EndCell();
        if (rows.empty()) rows.emplace_back();
        cell = true;
        line.clear();
        space = false;
      }
      break;
    default: break;
  }
  // Not in headings, which keep the reader's heading font, nor in code.
  if (styles && kind != Kind::Skip && kind != Kind::Svg && !heading && !pre && !code) OpenFont(tag);
}

void Converter::Close(const std::string& name) {
  const auto found = std::find_if(elements.rbegin(), elements.rend(), [&](const Element& element) {
    return element.name == name;
  });
  if (found == elements.rend()) return;   // a stray end tag
  const auto count = static_cast<size_t>(found - elements.rbegin()) + 1;
  for (size_t i = 0; i < count; ++i) {
    const auto element = elements.back();
    elements.pop_back();
    End(element);
  }
}

void Converter::End(const Element& element) {
  if (skip) {
    if (element.kind == Kind::Skip) --skip;
    return;
  }
  if (element.font) {     // opened last, so closed first
    CloseSpan();
    if (!fontStack.empty()) fontStack.pop_back();
  }
  switch (element.kind) {
    case Kind::Svg: --svg; break;
    case Kind::Block:
      if (element.name == "dt") CloseSpan();
      EndParagraph();
      break;
    case Kind::Heading:
      EndParagraph();
      heading = 0;
      break;
    case Kind::Quote:
      EndParagraph();
      if (!cell && !containers.empty()) {
        containers.pop_back();
        // A truly blank line, so what follows cannot continue the quote.
        if (!EndsWith(out, "\n\n")) out += '\n';
      }
      break;
    case Kind::List:
      EndParagraph();
      if (!lists.empty()) lists.pop_back();
      break;
    case Kind::Item:
      EndParagraph();
      if (!cell && !containers.empty()) containers.pop_back();
      break;
    case Kind::Pre:
      if (--pre == 0) CodeBlock();
      break;
    case Kind::Code:
      if (--code == 0) CodeSpan();
      break;
    case Kind::Span:
      CloseSpan();
      break;
    case Kind::Link:
      openLink = std::string::npos;
      CloseSpan();
      break;
    case Kind::Table:
      if (--table == 0) {
        EndCell();
        WriteTable();
      }
      break;
    case Kind::Cell:
      if (table == 1) EndCell();
      break;
    default: break;
  }
}

void Converter::Text(std::string_view input) {
  if (skip || svg) return;
  // Control characters are not text, and some mark fonts here.
  std::string kept;
  for (const char ch : input) {
    if (static_cast<unsigned char>(ch) >= 9) kept += ch;
  }
  const std::string_view text = kept;
  if (pre) { codeText += text; return; }
  if (code) { codeText += text; return; }
  if (table && !cell) return;
  static constexpr std::string_view indent = "\xE3\x80\x80";   // U+3000
  for (size_t i = 0; i < text.size(); ++i) {
    const char ch = text[i];
    // Books made from plain text often lost their line breaks, leaving a
    // whole chapter in one paragraph with each old paragraph's "　　"
    // indent inside it: that indent starts a new paragraph.
    if (StartsWith(text.substr(i), indent) && StartsWith(text.substr(i + indent.size()), indent) && !heading &&
        !cell && openLink == std::string::npos) {
      if (const char last = LastShown(line, line.size()); last && last != '\n') {
        while (i < text.size() && (Space(text[i]) || StartsWith(text.substr(i), indent)))
          i += Space(text[i]) ? 1 : indent.size();
        --i;
        EndParagraph();
        continue;
      }
    }
    if (Space(ch)) { space = plainSpace = true; continue; }
    ++textBytes;
    if (plainSpace && !plain.empty()) plain += ' ';
    plain += ch;
    if (openLink != std::string::npos) {
      ++linkBytes;
      auto& title = pageLinks[openLink].title;
      if (plainSpace && !title.empty()) title += ' ';
      title += ch;
    }
    plainSpace = false;
    Reopen();
    WriteSpace();
    if (strchr("\\`*_[]<>#!|~&", ch)) line += '\\';
    line += ch;
  }
}

void Converter::WriteSpace() {
  if (!space) return;
  space = false;
  if (const char last = LastShown(line, line.size()); !last || last == '\n') return;
  const auto open = std::find_if(spans.begin(), spans.end(), [&](const Span& span) {
    return span.start != std::string::npos && span.end == line.size();
  });
  if (open == spans.end()) { line += ' '; return; }
  if (const char before = LastShown(line, open->start); before && before != ' ' && before != '\n') {
    line.insert(open->start, 1, ' ');
    for (auto& span : spans) {
      if (span.start != std::string::npos && span.start >= open->start) { ++span.start; ++span.end; }
    }
  }
}

void Converter::OpenSpan(std::string opener, std::string closer) {
  spans.push_back({std::move(opener), std::move(closer)});
}

void Converter::Reopen() {
  for (auto& span : spans) {
    if (span.start != std::string::npos) continue;
    if (space) WriteSpace();
    span.start = line.size();
    line += span.opener;
    span.end = line.size();
  }
}

void Converter::CloseSpan() {
  if (spans.empty()) return;
  const auto span = spans.back();
  spans.pop_back();
  Finish(span);
}

void Converter::Finish(const Span& span) {
  if (span.start == std::string::npos) return;
  if (line.size() == span.end) line.resize(span.start);   // nothing inside
  else line += span.closer;
}

void Converter::Break() {
  if (pre) { codeText += '\n'; return; }
  plainSpace = true;
  if (const char last = LastShown(line, line.size()); heading || cell || !last || last == '\n') {
    space = true;
    return;
  }
  space = false;
  line += "\\\n";
}

std::string Converter::EmSize(const Tag& tag) {
  const auto style = Lower(tag.Value("style"));
  const auto length = [&](std::string_view name) {
    for (size_t at = style.find(name); at != std::string::npos; at = style.find(name, at + 1)) {
      if (at && !strchr("; \t\n{", style[at - 1])) continue;
      size_t i = at + name.size();
      while (i < style.size() && Space(style[i])) ++i;
      if (i >= style.size() || style[i] != ':') continue;
      ++i;
      while (i < style.size() && Space(style[i])) ++i;
      char* end = nullptr;
      const double value = strtod(style.c_str() + i, &end);
      if (end != style.c_str() + i && StartsWith(std::string_view(end), "em") && value > 0 && value <= 50)
        return value;
    }
    return 0.0;
  };
  double width = length("width"), height = length("height");
  if (!width && !height && HasWord(Lower(tag.Value("class")), "gaiji")) height = 1;
  if (!width && !height) return {};
  char text[64];
  snprintf(text, sizeof text, "%gx%g", width, height);
  return std::string(PictureEmTitle) + text;
}

void Converter::Picture(const std::string& src, const std::string& alt, const std::string& title) {
  if (src.empty() || skip) return;
  if (HasScheme(src)) return;   // remote pictures are never fetched
  const auto key = TargetKey(archive, directory, src);
  if (!archive.Name(key)) return;
  if (table && !cell) return;
  Reopen();
  WriteSpace();
  pictures.push_back(key);
  line += "![";
  for (const char ch : Collapse(alt)) {
    if (static_cast<unsigned char>(ch) < 9) continue;
    if (strchr("\\`*_[]<>#!|~&", ch)) line += '\\';
    line += ch;
  }
  line += "](<" + std::string(PicturePrefix) + std::to_string(pictures.size() - 1) + ">" +
    (title.empty() ? "" : " \"" + title + "\"") + ")";
}

std::string Converter::Target(const std::string& href) {
  std::string target;
  if (HasScheme(href)) target = href;
  else {
    links.push_back(TargetKey(archive, directory, href, file));
    target = "#" + std::string(LinkPrefix) + std::to_string(links.size() - 1);
  }
  std::string safe;
  for (const char ch : target) {
    if (ch == '<') safe += "%3C";
    else if (ch == '>') safe += "%3E";
    else if (ch == '|') safe += "%7C";
    else if (ch == '\n' || ch == '\r' || static_cast<unsigned char>(ch) < 9) continue;
    else safe += ch;
  }
  return safe;
}

void Converter::CodeSpan() {
  const auto text = Collapse(codeText);
  codeText.clear();
  if (text.empty()) return;
  size_t longest = 0, run = 0;
  for (const char ch : text) {
    run = ch == '`' ? run + 1 : 0;
    longest = std::max(longest, run);
  }
  const std::string fence(longest + 1, '`');
  const bool pad = text.front() == '`' || text.back() == '`';
  line += fence + (pad ? " " : "") + (cell ? Escape(text, "|") : text) + (pad ? " " : "") + fence;
}

std::string Converter::Escape(const std::string& text, const char* special) {
  std::string result;
  for (const char ch : text) {
    if (strchr(special, ch)) result += '\\';
    result += ch;
  }
  return result;
}

void Converter::CodeBlock() {
  std::string text;
  for (const char ch : codeText) if (ch != '\r') text += ch;
  codeText.clear();
  if (StartsWith(text, '\n')) text.erase(0, 1);
  while (!text.empty() && Space(text.back())) text.pop_back();
  if (text.empty()) return;
  if (cell) {
    space = true;
    Text(text);
    return;
  }
  size_t longest = 0, run = 0;
  for (const char ch : text) {
    run = ch == '`' ? run + 1 : 0;
    longest = std::max(longest, run);
  }
  const std::string fence(std::max<size_t>(3, longest + 1), '`');
  Write(fence + "\n" + text + "\n" + fence);
}

void Converter::EndParagraph() {
  if (cell) {
    space = !line.empty();
    return;
  }
  // Spans stay open across the break and open again in the next paragraph.
  for (auto it = spans.rbegin(); it != spans.rend(); ++it) {
    Finish(*it);
  }
  for (auto& span : spans) span.start = std::string::npos;
  std::string text = std::move(line);
  line.clear();
  space = false;
  const auto words = std::move(plain);
  const bool hasLink = linked;
  plain.clear();
  plainSpace = linked = false;
  {
    // A trailing break or space goes, even inside font runs that end here.
    size_t tail = text.size();
    while (tail && text[tail - 1] == FontClose) --tail;
    const std::string closers = text.substr(tail);
    text.resize(tail);
    while (EndsWith(text, "\\\n")) text.resize(text.size() - 2);
    while (!text.empty() && text.back() == ' ') text.pop_back();
    text += closers;
  }
  if (!LastShown(text, text.size())) return;
  // Text that would read as Markdown at the start of a line: a list
  // marker, a numbered item, a rule or a setext underline.
  std::string safe;
  size_t start = 0;
  while (start < text.size()) {
    auto end = text.find('\n', start);
    if (end == std::string::npos) end = text.size();
    std::string part = text.substr(start, end - start);
    const auto lead = MarkerPrefix(part);
    size_t digits = 0;
    while (lead + digits < part.size() && part[lead + digits] >= '0' && part[lead + digits] <= '9') ++digits;
    if (lead < part.size() && strchr("-+=", part[lead])) part.insert(lead, 1, '\\');
    else if (digits && lead + digits < part.size() && (part[lead + digits] == '.' || part[lead + digits] == ')'))
      part.insert(lead + digits, 1, '\\');
    safe += part;
    if (end < text.size()) safe += '\n';
    start = end + 1;
  }
  if (heading) {
    safe = WithoutMarkers(safe);
    for (auto& ch : safe) if (ch == '\n') ch = ' ';
    Write(std::string(heading, '#') + " " + safe);
    ++headings;
    return;
  }
  if (containers.empty() && !hasLink && words.size() <= 160) {
    try {
      if (const auto rank = ChapterRank(FromUtf8(words))) styled.push_back({words, rank, out.size()});
    } catch (const std::exception&) {}
  }
  Write(safe);
}

void Converter::Write(const std::string& block) {
  size_t start = 0;
  bool first = true;
  while (start <= block.size()) {
    auto end = block.find('\n', start);
    if (end == std::string::npos) end = block.size();
    std::string prefix;
    for (auto& container : containers) {
      if (container.quote) prefix += "> ";
      else prefix += first && !container.used ? container.marker : std::string(container.marker.size(), ' ');
    }
    out += prefix;
    Append(std::string_view(block).substr(start, end - start));
    out += '\n';
    first = false;
    for (auto& container : containers) container.used = true;
    start = end + 1;
  }
  std::string blank;
  for (const auto& container : containers) blank += container.quote ? "> " : std::string(container.marker.size(), ' ');
  while (!blank.empty() && blank.back() == ' ') blank.pop_back();
  out += blank + "\n";
}

void Converter::Append(std::string_view text) {
  for (size_t at = 0; at < text.size(); ++at) {
    const char ch = text[at];
    if (ch == FontOpen) {
      const auto end = text.find(FontFace, at);
      if (end == std::string_view::npos) break;
      openRuns.emplace_back(out.size(), static_cast<unsigned>(atoi(std::string(text.substr(at + 1, end - at - 1)).c_str())));
      at = end;
    } else if (ch == FontClose) {
      if (openRuns.empty()) continue;
      const auto [runStart, face] = openRuns.back();
      openRuns.pop_back();
      if (out.size() > runStart) {
        fontRuns.push_back({runStart, out.size(), face});
        runDepths.push_back(openRuns.size());
      }
    } else if (static_cast<unsigned char>(ch) >= 9) out += ch;
  }
}

void Converter::EndCell() {
  if (!cell) return;
  for (auto it = spans.rbegin(); it != spans.rend(); ++it) Finish(*it);
  for (auto& span : spans) span.start = std::string::npos;
  std::string text = std::move(line);
  line.clear();
  space = false;
  cell = false;
  plain.clear();
  plainSpace = linked = false;
  for (auto& ch : text) if (ch == '\n') ch = ' ';
  while (EndsWith(text, "\\ ")) text.resize(text.size() - 2);
  while (!text.empty() && text.back() == ' ') text.pop_back();
  if (rows.empty()) rows.emplace_back();
  rows.back().push_back(std::move(text));
}

void Converter::WriteTable() {
  rows.erase(std::remove_if(rows.begin(), rows.end(), [](const auto& row) { return row.empty(); }), rows.end());
  size_t columns = 0;
  for (const auto& row : rows) columns = std::max(columns, row.size());
  if (!columns) return;
  std::string block;
  const auto writeRow = [&](const std::vector<std::string>& row) {
    block += "|";
    for (size_t i = 0; i < columns; ++i) block += " " + (i < row.size() ? row[i] : std::string()) + " |";
    block += "\n";
  };
  writeRow(rows[0]);
  block += "|";
  for (size_t i = 0; i < columns; ++i) block += " --- |";
  block += "\n";
  for (size_t i = 1; i < rows.size(); ++i) writeRow(rows[i]);
  block.pop_back();
  rows.clear();
  Write(block);
}

} // namespace macmr::core::epub
