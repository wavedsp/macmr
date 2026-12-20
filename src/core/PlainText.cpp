/************************************************************************
 *
 *  MacMR - Plain Text Books
 *
 *  FILE:      core/PlainText.cpp
 *
 *  PURPOSE:   Chapter lines, contents lists and hard wrapping of plain
 *             text books. See PlainText.h. Port of WinMR src/document.cpp
 *             ("Chapter headings for plain text" and "Plain text books as
 *             Markdown"), with std::wstring turned into std::u16string and
 *             the C library's wide character classes, which depend on the
 *             locale off Windows, replaced by fixed ASCII tests.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#include "core/PlainText.h"

#include "core/MdDocument.h"

#include <algorithm>
#include <map>
#include <stdexcept>
#include <utility>
#include <vector>

namespace macmr::core {

namespace {

using View = std::u16string_view;
constexpr auto npos = View::npos;

bool StartsWith(View text, View prefix) {
  return text.size() >= prefix.size() && text.compare(0, prefix.size(), prefix) == 0;
}

bool EndsWith(View text, View suffix) {
  return text.size() >= suffix.size() && text.compare(text.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool StartsWith(std::string_view text, std::string_view prefix) {
  return text.size() >= prefix.size() && text.compare(0, prefix.size(), prefix) == 0;
}

bool EndsWith(std::string_view text, std::string_view suffix) {
  return text.size() >= suffix.size() && text.compare(text.size() - suffix.size(), suffix.size(), suffix) == 0;
}

bool Contains(View set, char16_t ch) { return set.find(ch) != npos; }

char16_t AsciiLower(char16_t ch) { return ch >= u'A' && ch <= u'Z' ? static_cast<char16_t>(ch + 32) : ch; }

char16_t AsciiUpper(char16_t ch) { return ch >= u'a' && ch <= u'z' ? static_cast<char16_t>(ch - 32) : ch; }

bool AsciiAlnum(char16_t ch) {
  return (ch >= u'0' && ch <= u'9') || (ch >= u'a' && ch <= u'z') || (ch >= u'A' && ch <= u'Z');
}

} // namespace

// ===================== Plain text paragraphs =======================

/*****************************************************************************
 * FirstCharacter, WideCharacter, IndentedLine
 *
 *****************************************************************************/
char32_t FirstCharacter(std::string_view text) {
  if (text.empty()) return 0;
  const auto lead = static_cast<unsigned char>(text[0]);
  const size_t length = lead >= 0xf0 ? 4 : lead >= 0xe0 ? 3 : lead >= 0xc0 ? 2 : 1;
  if (length == 1 || text.size() < length) return lead;
  char32_t value = lead & (0x7f >> length);
  for (size_t i = 1; i < length; ++i) value = value << 6 | (static_cast<unsigned char>(text[i]) & 0x3f);
  return value > 0xffff ? 0xd800 : value;
}

bool WideCharacter(char32_t ch) {
  return (ch >= 0x1100 && ch <= 0x115f) || (ch >= 0x2e80 && ch <= 0xa4cf) || (ch >= 0xac00 && ch <= 0xd7a3) ||
    (ch >= 0xf900 && ch <= 0xfaff) || (ch >= 0xfe30 && ch <= 0xfe4f) || (ch >= 0xff00 && ch <= 0xff60) ||
    (ch >= 0xd800 && ch <= 0xdbff);
}

bool IndentedLine(std::string_view line) {
  return StartsWith(line, "\xe3\x80\x80") || StartsWith(line, "\t") || StartsWith(line, "  ");
}

/*****************************************************************************
 * HardWrapped
 *
 * Looks at the widths of lines followed by another line: when most of them
 * reach about the same column, the text was wrapped by its editor.
 *
 *****************************************************************************/
bool HardWrapped(std::string_view text) {
  std::vector<size_t> widths;   // in columns, of each line followed by another line
  size_t previous = 0;          // width of the line before, 0 when blank
  for (size_t start = 0; start < text.size();) {
    auto end = text.find('\n', start);
    if (end == std::string_view::npos) end = text.size();
    auto line = text.substr(start, end - start);
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) line.remove_suffix(1);
    size_t width = 0;
    for (size_t at = 0; at < line.size();) {
      const auto lead = static_cast<unsigned char>(line[at]);
      const size_t length = lead >= 0xf0 ? 4 : lead >= 0xe0 ? 3 : lead >= 0xc0 ? 2 : 1;
      width += WideCharacter(FirstCharacter(line.substr(at))) ? 2 : 1;
      at += length;
    }
    auto rest = line;
    while (!rest.empty() && (rest[0] == ' ' || rest[0] == '\t' || StartsWith(rest, "\xe3\x80\x80")))
      rest.remove_prefix(rest[0] == ' ' || rest[0] == '\t' ? 1 : 3);
    if (rest.empty()) width = 0;    // blank, perhaps with ideographic spaces
    if (previous && width) widths.push_back(previous);
    previous = width;
    start = end + 1;
  }
  if (widths.size() < 8) return false;
  std::sort(widths.begin(), widths.end());
  const size_t limit = widths[widths.size() * 95 / 100];    // the wrap column, give or take a long line
  if (limit > 160) return false;
  const auto full = std::count_if(widths.begin(), widths.end(), [&](size_t width) { return width * 4 >= limit * 3; });
  // Short paragraphs leave many short last lines, but still half the lines
  // or more end right at the wrap column.
  const auto atLimit = std::count_if(widths.begin(), widths.end(), [&](size_t width) { return width + 2 >= limit; });
  return static_cast<size_t>(full) * 4 >= widths.size() * 3 || static_cast<size_t>(atLimit) * 2 >= widths.size();
}

// ===================== Chapter headings for plain text =======================

/*****************************************************************************
 * IsPlainText
 *
 *****************************************************************************/
bool IsPlainText(const std::filesystem::path& path) {
  auto extension = path.extension().string();
  for (auto& ch : extension) {
    if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch + 32);
  }
  return extension == ".txt";
}

namespace {

// The longest line, in characters, that can name a chapter.
constexpr size_t kMaxChapterLine = 40;

bool LineSpace(char16_t ch) { return ch == u' ' || ch == u'\t' || ch == u'\r' || ch == u'\x3000' || ch == u'\xa0'; }

View TrimLine(View line) {
  while (!line.empty() && LineSpace(line.front())) line.remove_prefix(1);
  while (!line.empty() && LineSpace(line.back())) line.remove_suffix(1);
  return line;
}

bool Digit(char16_t ch) { return (ch >= u'0' && ch <= u'9') || (ch >= u'\xff10' && ch <= u'\xff19'); }

unsigned DigitValue(char16_t ch) { return ch >= u'\xff10' ? ch - u'\xff10' : ch - u'0'; }

bool Numeral(char16_t ch) {
  return Digit(ch) || Contains(u"零〇一二三四五六七八九十百千两壹贰叁肆伍陆柒捌玖拾佰", ch);
}

// What may follow the number of a chapter or a named section: nothing,
// a space, or punctuation that leads into its title.
bool Boundary(View rest) {
  return rest.empty() || Contains(u" \t\x3000:：、.．·—–-－(（", rest.front());
}

bool StartsWithAscii(View text, View word, bool anyCase) {
  if (text.size() < word.size()) return false;
  for (size_t i = 0; i < word.size(); ++i) {
    const char16_t a = text[i], b = word[i];
    if (a == b) continue;
    if (!anyCase || a > 127 || AsciiLower(a) != AsciiLower(b)) return false;
  }
  return true;
}

// "Chapter" or "CHAPTER", but not "chapter", which starts ordinary text.
bool StartsWithWord(View text, View word) {
  std::u16string upper(word);
  for (auto& ch : upper) ch = AsciiUpper(ch);
  return StartsWithAscii(text, word, false) || StartsWithAscii(text, upper, false);
}

// The number of an English chapter: 12, XII or Twelve.
bool ChapterNumber(View token) {
  while (!token.empty() && (token.back() == u'.' || token.back() == u':')) token.remove_suffix(1);
  if (token.empty()) return false;
  if (std::all_of(token.begin(), token.end(), [](char16_t ch) { return ch >= u'0' && ch <= u'9'; })) return true;
  const bool upper = std::all_of(token.begin(), token.end(), [](char16_t ch) { return Contains(u"IVXLCDM", ch); });
  const bool lower = std::all_of(token.begin(), token.end(), [](char16_t ch) { return Contains(u"ivxlcdm", ch); });
  if (upper || lower) return true;
  static constexpr View words[] = {u"one", u"two", u"three", u"four", u"five", u"six", u"seven", u"eight",
    u"nine", u"ten", u"eleven", u"twelve", u"thirteen", u"fourteen", u"fifteen", u"sixteen", u"seventeen",
    u"eighteen", u"nineteen", u"twenty", u"thirty", u"forty", u"fifty", u"first", u"second", u"third",
    u"fourth", u"fifth", u"sixth", u"seventh", u"eighth", u"ninth", u"tenth", u"last"};
  for (const auto word : words) {
    if (token.size() == word.size() && StartsWithAscii(token, word, true)) return true;
  }
  return false;
}

// ChapterRank, and whether the line is English; English chapter words also
// start ordinary sentences, so plain text needs a blank line before them.
unsigned Rank(View line, bool& latin) {
  latin = false;
  line = TrimLine(line);
  if (line.empty() || line.size() > kMaxChapterLine) return 0;
  // "1. 第一章 ..." is an entry of a contents list, not the chapter itself.
  size_t digits = 0;
  while (digits < line.size() && Digit(line[digits])) ++digits;
  if (digits && digits < line.size() && Contains(u".)、．", line[digits])) return 0;
  // A sentence that happens to start with "第三章" or "Chapter 3" is text.
  if (Contains(u"。！？，；!?,;", line.back())) return 0;

  const auto numbered = [&](size_t at) {   // numerals at `at`, then a boundary
    size_t end = at;
    while (end < line.size() && Numeral(line[end])) ++end;
    return end > at && Boundary(line.substr(end)) ? end : 0;
  };
  if (line[0] == u'第') {
    size_t end = 1;
    while (end < line.size() && Numeral(line[end])) ++end;
    if (end > 1 && end < line.size() && Boundary(line.substr(end + 1))) {
      const char16_t unit = line[end];
      if (Contains(u"部卷篇集册", unit)) return 1;
      if (unit == u'章' || unit == u'回') return 2;
      if (unit == u'节' || unit == u'節') return 3;
    }
  }
  if (line[0] == u'卷' && numbered(1)) return 1;
  static constexpr View named[] = {u"序言", u"序章", u"自序", u"代序", u"前言", u"引子", u"引言", u"楔子",
    u"导言", u"目录", u"目錄", u"尾声", u"尾聲", u"后记", u"後記", u"跋", u"结束语", u"結束語", u"结语", u"附录",
    u"附錄", u"序"};
  for (const auto name : named) {
    if (!StartsWith(line, name)) continue;
    size_t end = name.size();
    while (end < line.size() && Numeral(line[end])) ++end;
    if (Boundary(line.substr(end))) return 2;
  }
  for (const View ending : {View(u"（代序）"), View(u"（代跋）"), View(u"(代序)"), View(u"(代跋)")}) {
    if (EndsWith(line, ending)) return 2;
  }

  latin = true;
  for (const View name : {View(u"Chapter"), View(u"Part"), View(u"Book")}) {
    if (!StartsWithWord(line, name) || line.size() <= name.size() || line[name.size()] != u' ') continue;
    auto rest = line.substr(name.size() + 1);
    const auto token = rest.substr(0, rest.find(u' '));
    // "Chapter 3." is a chapter; "Chapter 3 was written later." is not.
    if (line.back() == u'.' && token.size() < rest.size()) continue;
    if (ChapterNumber(token)) return name == u"Chapter" ? 2 : 1;
  }
  for (const View name : {View(u"Prologue"), View(u"Epilogue"), View(u"Preface"), View(u"Contents"),
    View(u"Introduction"), View(u"Foreword"), View(u"Afterword"), View(u"Appendix")}) {
    if (!StartsWithWord(line, name)) continue;
    auto rest = line.substr(name.size());
    if (rest.empty() || rest == u"." || rest == u":") return 2;
    if (name == u"Appendix" && rest.front() == u' ') return 2;
  }
  latin = false;
  return 0;
}

// The number of a chapter line such as "1.“犯强汉者，虽远必诛！”" or
// "12、梦溪拾英", 0 for other lines. Such a line is a chapter only in a run
// numbered 1, 2, 3 (see AddChapterHeadings). The title follows the number
// at once, so a Markdown list item ("1. text") is never one.
unsigned SequenceNumber(View line) {
  if (line.size() > kMaxChapterLine) return 0;
  unsigned number = 0;
  size_t at = 0;
  for (; at < line.size() && at < 3 && Digit(line[at]); ++at) number = number * 10 + DigitValue(line[at]);
  if (!at || at + 1 >= line.size() || !Contains(u".．、", line[at])) return 0;
  const auto title = line.substr(at + 1);
  if (title.front() < 128 || LineSpace(title.front()) || Digit(title.front())) return 0;
  if (Contains(u"。，；：", title.back())) return 0;
  bool latin = false;
  if (Rank(title, latin)) return 0;   // "1.第一章 ..." is an entry of a contents list
  return number;
}

} // namespace

/*****************************************************************************
 * ChapterRank
 *
 *****************************************************************************/
unsigned ChapterRank(std::u16string_view line) {
  bool latin = false;
  return Rank(line, latin);
}

namespace {

struct ChapterLine {
  size_t start, end;      // bytes, without the line end
  unsigned rank;          // 0 for the title
  std::u16string title;
  unsigned number = 0;    // of a numbered chapter, see SequenceNumber
};

// The chapter lines of plain text, as AddChapterHeadings marks them.
// `markdown` is set, and nothing returned, when the text already has a
// Markdown heading, unless `anyText`.
std::vector<ChapterLine> FindChapterLines(std::string_view text, bool& markdown, bool anyText = false) {
  using Line = ChapterLine;
  markdown = false;
  std::vector<Line> found;
  bool fence = false, blankBefore = true, titled = false;
  for (size_t next = 0; next < text.size();) {
    const size_t lineStart = next;
    next = text.find('\n', lineStart);
    if (next == std::string_view::npos) next = text.size();
    size_t end = next;
    if (end > lineStart && text[end - 1] == '\r') --end;
    ++next;
    const auto line = text.substr(lineStart, end - lineStart);
    size_t indent = 0;
    while (indent < line.size() && indent < 4 && line[indent] == ' ') ++indent;
    const auto body = line.substr(indent);
    if (indent < 4 && (StartsWith(body, "```") || StartsWith(body, "~~~"))) fence = !fence;
    if (fence) { blankBefore = false; continue; }
    // A file that already has Markdown headings is left as it is.
    if (indent < 4 && StartsWith(body, "#")) {
      size_t hashes = 0;
      while (hashes < body.size() && body[hashes] == '#') ++hashes;
      if (hashes <= 6 && (hashes == body.size() || body[hashes] == ' ' || body[hashes] == '\t')) {
        if (!anyText) { markdown = true; return {}; }
        blankBefore = false;
        titled = true;
        continue;
      }
    }
    const bool afterBlank = blankBefore;
    blankBefore = false;
    if (line.size() > kMaxChapterLine * 4) { titled = true; continue; }
    std::u16string wide;
    try { wide = FromUtf8(line); } catch (const std::exception&) { titled = true; continue; }
    const auto trimmed = TrimLine(wide);
    if (trimmed.empty()) { blankBefore = true; continue; }
    if (const unsigned number = afterBlank ? SequenceNumber(trimmed) : 0) {
      found.push_back({lineStart, end, 2, std::u16string(trimmed), number});
      titled = true;
      continue;
    }
    bool latin = false;
    const unsigned rank = Rank(trimmed, latin);
    if (rank && (!latin || afterBlank)) found.push_back({lineStart, end, rank, std::u16string(trimmed)});
    else if (!titled && trimmed.size() <= kMaxChapterLine) found.push_back({lineStart, end, 0, std::u16string(trimmed)});
    titled = true;
  }
  // Numbered lines are chapters only in a run of at least three, numbered
  // 1, 2, 3 and so on; a new 1 starts another run, and the longest wins, so
  // a short contents list before the chapters does not count.
  std::vector<size_t> run, best;
  for (size_t i = 0; i < found.size(); ++i) {
    if (!found[i].number) continue;
    if (!run.empty() && found[i].number == found[run.back()].number + 1) run.push_back(i);
    else if (found[i].number == 1) run = {i};
    if (run.size() >= best.size()) best = run;
  }
  for (size_t i = found.size(); i-- > 0;) {
    const bool chapter = best.size() >= 3 && std::find(best.begin(), best.end(), i) != best.end();
    if (found[i].number && !chapter) found.erase(found.begin() + static_cast<std::ptrdiff_t>(i));
  }
  // A contents list written as plain lines names each chapter twice; the
  // chapter itself is the last one.
  std::vector<Line> headings;
  for (size_t i = 0; i < found.size(); ++i) {
    const bool repeated = found[i].rank && std::any_of(found.begin() + static_cast<std::ptrdiff_t>(i) + 1, found.end(),
      [&](const Line& later) { return later.rank && later.title == found[i].title; });
    if (!repeated) headings.push_back(std::move(found[i]));
  }
  return headings;
}

} // namespace

/*****************************************************************************
 * AddChapterHeadings
 *
 * Levels close up over ranks the book does not use: a novel with chapters
 * but no volumes has its chapters at level 2 under the title, or 1.
 *
 *****************************************************************************/
std::string AddChapterHeadings(std::string text) {
  std::vector<LineEdit> edits;
  return AddChapterHeadings(std::move(text), edits);
}

std::string AddChapterHeadings(std::string text, std::vector<LineEdit>& edits) {
  using Line = ChapterLine;
  edits.clear();
  bool markdown = false;
  auto headings = FindChapterLines(text, markdown);
  const auto chapters = std::count_if(headings.begin(), headings.end(), [](const Line& line) { return line.rank != 0; });
  if (chapters < 2) return text;
  const bool title = !headings.empty() && headings.front().rank == 0;
  bool used[4] = {};
  for (const auto& line : headings) used[line.rank] = true;
  std::string result;
  size_t copied = 0;
  size_t lineNumber = 1;
  for (const auto& line : headings) {
    unsigned level = 1;
    if (line.rank) {
      level = title ? 2 : 1;
      for (unsigned rank = 1; rank < line.rank; ++rank) level += used[rank] ? 1 : 0;
    }
    lineNumber += static_cast<size_t>(std::count(text.begin() + static_cast<std::ptrdiff_t>(copied),
      text.begin() + static_cast<std::ptrdiff_t>(line.start), '\n'));
    const auto removed = static_cast<long>(FromUtf8(std::string_view(text).substr(line.start, line.end - line.start)).size());
    edits.push_back({lineNumber, removed, static_cast<long>(level + 1 + line.title.size())});
    result.append(text, copied, line.start - copied);
    result += std::string(level, '#') + " " + ToUtf8(line.title);
    copied = line.end;
  }
  result.append(text, copied, std::string::npos);
  return result;
}

/*****************************************************************************
 * FilePlace
 *
 *****************************************************************************/
SourcePlace FilePlace(SourcePlace place, const std::vector<LineEdit>& edits) {
  for (const auto& edit : edits) {
    if (edit.line > place.line) break;
    if (edit.line == place.line) {
      place.offset -= static_cast<long>(place.column) - 1;
      place.column = 1;
      break;
    }
    place.offset += edit.removed - edit.added;
  }
  return place;
}

// ===================== Plain text books as Markdown =======================

namespace {

constexpr unsigned kContentsEntry = 1;   // in BookLevels: a line of a contents list
constexpr unsigned kSubtitle = 100;      // the subtitle of the heading above

bool ClauseEnd(char16_t ch) { return Contains(u"。，；：,;:.", ch); }

// The last character but closing quotes: "“好。”" ends a sentence.
char16_t LastMark(View line) {
  while (line.size() > 1 && Contains(u"”’」』\"'）)", line.back())) line.remove_suffix(1);
  return line.empty() ? 0 : line.back();
}

// Without a leading "12." or "12、".
View WithoutNumber(View line) {
  size_t at = 0;
  while (at < line.size() && at < 3 && Digit(line[at])) ++at;
  if (at && at + 1 < line.size() && Contains(u".．、)）", line[at])) return TrimLine(line.substr(at + 1));
  return line;
}

// The length of a part number at the end, "(2)" or "（下）", else 0.
size_t PartSuffix(View line) {
  if (line.empty() || (line.back() != u')' && line.back() != u'）')) return 0;
  const auto open = line.find_last_of(u"(（");
  if (open == npos || open == 0) return 0;
  const auto inner = line.substr(open + 1, line.size() - open - 2);
  if (inner.empty() || inner.size() > 3) return 0;
  const bool part = std::all_of(inner.begin(), inner.end(), [](char16_t ch) {
    return Numeral(ch) || Contains(u"上中下续續", ch);
  });
  return part ? line.size() - open : 0;
}

// A title of a contents list without its number and part.
std::u16string ContentsTitle(View line) {
  line = WithoutNumber(TrimLine(line));
  if (const size_t part = PartSuffix(line)) line = TrimLine(line.substr(0, line.size() - part));
  return std::u16string(line);
}

// The number at the start of `text` (12, １２ or 十二, up to 999) and its
// length, 0 when there is none.
size_t ParseNumber(View text, unsigned& value, bool& chinese) {
  value = 0;
  chinese = false;
  size_t at = 0;
  if (!text.empty() && Digit(text[0])) {
    while (at < text.size() && Digit(text[at])) {
      value = value * 10 + DigitValue(text[at]);
      if (++at > 3) return 0;
    }
    return at;
  }
  static constexpr View units = u"一二三四五六七八九";
  unsigned total = 0, current = 0;
  for (; at < text.size() && at < 6; ++at) {
    const char16_t ch = text[at];
    if (ch == u'〇' || ch == u'零') current = 0;
    else if (ch == u'两') current = 2;
    else if (const auto unit = units.find(ch); unit != npos) current = static_cast<unsigned>(unit) + 1;
    else if (ch == u'十') { total += (current ? current : 1) * 10; current = 0; }
    else if (ch == u'百') { total += (current ? current : 1) * 100; current = 0; }
    else break;
  }
  value = total + current;
  chinese = true;
  return value ? at : 0;
}

// The heading level of each line of a book (0 for text, kContentsEntry for
// a line of its contents list), from the whole text: chapter lines as
// AddChapterHeadings finds them, the titles of a contents list where they
// come again, and series of short lines numbered 1, 2, 3 after the same
// words ("煮酒论英雄之一", "之二", ...). `eligible` limits the lines that may
// become headings.
std::vector<unsigned> BookLevels(std::string_view text, const std::vector<std::u16string>& lines,
  const std::vector<size_t>& starts, bool wrapped, const std::vector<bool>& eligible) {
  const size_t count = lines.size();
  std::vector<unsigned> levels(count, 0);
  std::vector<bool> afterBlank(count, true);
  for (size_t i = 1; i < count; ++i) afterBlank[i] = TrimLine(lines[i - 1]).empty();
  const auto free = [&](size_t i) { return eligible[i] && !levels[i]; };

  // A contents list: three or more short lines in a row in the first third
  // of the book, whose titles come again later on lines of their own; a
  // title that comes again ("(2)", "（下）") is a part of that chapter.
  // Hard wrapped text has rows of short lines anywhere, so it is skipped.
  bool contents = false;
  if (!wrapped) {
    const auto entry = [&](size_t i) {
      const auto line = TrimLine(lines[i]);
      return eligible[i] && !line.empty() && line.size() <= kMaxChapterLine && !ClauseEnd(LastMark(line));
    };
    size_t bestStart = 0, bestEnd = 0;
    for (size_t i = 0; i < std::max<size_t>(count / 3, 1) && i < count;) {
      if (!entry(i)) { ++i; continue; }
      size_t end = i;
      while (end < count && entry(end)) ++end;
      if (end - i > bestEnd - bestStart) { bestStart = i; bestEnd = end; }
      i = end;
    }
    if (bestEnd - bestStart >= 3) {
      std::vector<std::u16string> titles;
      for (size_t i = bestStart; i < bestEnd; ++i) {
        auto title = ContentsTitle(lines[i]);
        if (title.size() >= 2 && std::find(titles.begin(), titles.end(), title) == titles.end()) titles.push_back(title);
      }
      std::vector<std::pair<size_t, size_t>> matches;   // line, title
      std::vector<bool> matched(titles.size());
      for (size_t i = bestEnd; i < count; ++i) {
        const auto line = TrimLine(lines[i]);
        if (!eligible[i] || line.empty() || line.size() > 60 || ClauseEnd(LastMark(line))) continue;
        const auto key = WithoutNumber(line);
        size_t best = titles.size();
        for (size_t t = 0; t < titles.size(); ++t) {
          if (!StartsWith(key, titles[t])) continue;
          const auto rest = key.substr(titles[t].size());
          if (!rest.empty() && !LineSpace(rest.front()) && rest.front() != u'(' && rest.front() != u'（') continue;
          if (best == titles.size() || titles[t].size() > titles[best].size()) best = t;
        }
        if (best == titles.size()) continue;
        matches.emplace_back(i, best);
        matched[best] = true;
      }
      const auto found = static_cast<size_t>(std::count(matched.begin(), matched.end(), true));
      if (found >= 3 && found * 3 >= titles.size()) {
        contents = true;
        for (size_t i = bestStart; i < bestEnd; ++i) levels[i] = kContentsEntry;
        std::vector<bool> seen(titles.size());
        for (const auto& [line, title] : matches) {
          levels[line] = seen[title] ? 3 : 2;
          seen[title] = true;
        }
      }
    }
  }

  // Chapter lines (第一章, 序言, Chapter 3, a numbered run).
  {
    bool markdown = false;
    const auto found = FindChapterLines(text, markdown, true);
    bool volumes = false;
    for (const auto& line : found) volumes = volumes || line.rank == 1;
    for (const auto& line : found) {
      if (!line.rank) continue;
      const auto i = static_cast<size_t>(std::upper_bound(starts.begin(), starts.end(), line.start) - starts.begin()) - 1;
      if (i < count && free(i)) levels[i] = line.rank == 1 ? 2 : line.rank + (volumes ? 1 : 0);
    }
  }

  // A named part spaced out: "前 言".
  for (size_t i = 0; i < count; ++i) {
    const auto line = TrimLine(lines[i]);
    if (!free(i) || line.size() > 10 || line.find_first_of(u" \x3000") == npos) continue;
    if (wrapped && !afterBlank[i]) continue;
    std::u16string joined;
    for (const char16_t ch : line) if (!LineSpace(ch)) joined += ch;
    bool latin = false;
    if (Rank(joined, latin) && !latin) levels[i] = 2;
  }

  // Series: short lines that number the same words 1, 2, 3, at least three,
  // spread through the book rather than a list. When a contents list gave
  // the chapters, a series is the sections of one ("大战之一").
  struct Candidate {
    size_t line;
    unsigned value;
    std::u16string label;   // the words and the number, "煮酒论英雄之三"
  };
  std::map<std::u16string, std::vector<Candidate>> series;
  const auto shortLine = [&](size_t i) {
    const auto line = TrimLine(lines[i]);
    return free(i) && !line.empty() && line.size() <= 50 && !ClauseEnd(LastMark(line)) && (afterBlank[i] || !wrapped);
  };
  for (size_t i = 0; i < count; ++i) {
    if (!shortLine(i)) continue;
    const auto line = TrimLine(lines[i]);
    bool latin = false;
    if (Rank(line, latin)) continue;
    for (size_t at = 0; at < line.size() && at <= 15; ++at) {
      if (Contains(u"。，；：！？,;!?", line[at])) break;
      if (!Numeral(line[at]) || (at && Numeral(line[at - 1]))) continue;
      unsigned value = 0;
      bool chinese = false;
      const size_t length = ParseNumber(line.substr(at), value, chinese);
      if (!length || !value) continue;
      const char16_t next = at + length < line.size() ? line[at + length] : 0;
      if (next < 128 && (AsciiAlnum(next) || next == u'%')) continue;
      if (next && Contains(u"年月日号岁%", next)) continue;
      if (!at && chinese && !Contains(u"、.．　 ", next)) continue;
      std::u16string key;   // "追捕 （" and "追捕（" are one series
      for (const char16_t ch : line.substr(0, at)) if (!LineSpace(ch)) key += ch;
      series[key].push_back({i, value, std::u16string(line.substr(0, at + length))});
    }
  }
  std::vector<std::u16string> labels;
  for (const auto& [prefix, candidates] : series) {
    std::vector<const Candidate*> run, best;
    for (const auto& candidate : candidates) {
      if (!run.empty() && candidate.value == run.back()->value + 1 && candidate.line > run.back()->line) run.push_back(&candidate);
      else if (candidate.value == 1) run = {&candidate};
      if (run.size() >= best.size()) best = run;
    }
    if (best.size() < 3 || best.back()->line - best.front()->line < 8 * (best.size() - 1)) continue;
    // Parts of one chapter, "半明半灭大明朝(2)", go under the first.
    const bool parts = !prefix.empty() && (prefix.back() == u'(' || prefix.back() == u'（');
    for (const auto* candidate : best) {
      if (free(candidate->line))
        levels[candidate->line] = (contents ? 3 : 2) + (parts && candidate != best.front() ? 1 : 0);
      if (!prefix.empty()) labels.push_back(candidate->label);
    }
  }
  // Another line naming one of them ("二读五胡录，煮酒论英雄之七（下）") is a part.
  for (size_t i = 0; i < count && !labels.empty(); ++i) {
    if (!shortLine(i)) continue;
    const auto line = TrimLine(lines[i]);
    for (const auto& label : labels) {
      const auto at = line.find(label);
      if (at == npos) continue;
      const size_t end = at + label.size();
      if (end < line.size() && Numeral(line[end])) continue;
      levels[i] = 3;
      break;
    }
  }

  // Last, in a book with no chapters found: titles with a subtitle after a
  // dash ("梦幻帝京――汴梁的生活"), or only the subtitle ("――岳飞之死"),
  // on a paragraph of their own. A subtitle line under a short title line
  // belongs to it. "——张祜《洛阳春望》" names the poet of a quote.
  if (std::count_if(levels.begin(), levels.end(), [](unsigned level) { return level >= 2; }) < 3) {
    const auto indented = [&](size_t i) { return i >= count || lines[i].empty() || LineSpace(lines[i][0]); };
    const auto paragraph = [&](size_t i) {
      return !wrapped || ((afterBlank[i] || indented(i)) && (i + 1 >= count || indented(i + 1)));
    };
    const auto titleEnd = [](View line) {
      const char16_t last = LastMark(line);
      return !ClauseEnd(last) && !Contains(u"！？!?…—―-", last) && line.find_first_of(u"。！？!?；;") == npos;
    };
    std::vector<size_t> found;
    for (size_t i = 0; i < count; ++i) {
      const auto line = TrimLine(lines[i]);
      if (!free(i) || line.empty() || line.size() > kMaxChapterLine || !paragraph(i) || !titleEnd(line)) continue;
      const auto dash = line.find_first_of(u"—―");
      if (dash == npos) continue;
      if (!dash && (line.back() == u'》' || line.find_first_not_of(u"—―") == npos)) continue;
      found.push_back(i);
    }
    if (found.size() >= 3 && found.back() - found.front() >= 8 * (found.size() - 1)) {
      for (const size_t i : found) {
        const auto line = TrimLine(lines[i]);
        size_t above = i;
        while (above && TrimLine(lines[above - 1]).empty() && i - above < 1) --above;
        if (above && line.find_first_of(u"—―") == 0) {
          const auto title = TrimLine(lines[above - 1]);
          if (free(above - 1) && !title.empty() && title.size() <= kMaxChapterLine && paragraph(above - 1) &&
              titleEnd(title) && title.find_first_of(u"—―（）()《》") == npos) {
            levels[above - 1] = 2;
            levels[i] = kSubtitle;
            continue;
          }
        }
        levels[i] = 2;
      }
    }
  }
  return levels;
}

// Splits UTF-8 text into lines (without CR LF) and where each starts. A line
// that is not valid UTF-8 becomes "\x1", which matches nothing.
void SplitLines(std::string_view text, std::vector<std::u16string>& lines, std::vector<size_t>& starts) {
  for (size_t start = 0; start <= text.size();) {
    auto end = text.find('\n', start);
    if (end == std::string_view::npos) end = text.size();
    auto line = text.substr(start, end - start);
    if (EndsWith(line, "\r")) line.remove_suffix(1);
    starts.push_back(start);
    try { lines.push_back(FromUtf8(line)); } catch (const std::exception&) { lines.push_back(u"\x1"); }
    start = end + 1;
  }
}

// Text as Markdown that shows it as written: characters Markdown would read
// as syntax are escaped, and at a line start so are list markers and rules.
std::string MarkdownText(View text, bool lineStart) {
  std::u16string result;
  for (const char16_t ch : text) {
    if (Contains(u"\\`*_[]<>|~&#", ch)) result += u'\\';
    result += ch;
  }
  if (lineStart && !result.empty()) {
    size_t digits = 0;
    while (digits < result.size() && result[digits] >= u'0' && result[digits] <= u'9') ++digits;
    if (Contains(u"-+=", result[0])) result.insert(0, 1, u'\\');
    else if (digits && digits < result.size() && (result[digits] == u'.' || result[digits] == u')'))
      result.insert(digits, 1, u'\\');
  }
  return ToUtf8(result);
}

} // namespace

/*****************************************************************************
 * PlainTextToMarkdown
 *
 *****************************************************************************/
std::string PlainTextToMarkdown(std::string_view text, std::u16string_view title) {
  std::vector<std::u16string> lines;
  std::vector<size_t> starts;
  SplitLines(text, lines, starts);
  const bool wrapped = HardWrapped(text);
  const auto levels = BookLevels(text, lines, starts, wrapped, std::vector<bool>(lines.size(), true));
  // A line well short of the wrap column ends its paragraph.
  const auto width = [](View line) {
    size_t columns = 0;
    for (const char16_t ch : line) columns += WideCharacter(ch) ? 2 : 1;
    return columns;
  };
  size_t wrapWidth = 0;
  if (wrapped) {
    std::vector<size_t> widths;
    for (const auto& line : lines) if (!TrimLine(line).empty()) widths.push_back(width(line));
    std::sort(widths.begin(), widths.end());
    if (!widths.empty()) wrapWidth = widths[widths.size() * 95 / 100];
  }

  std::string out;
  if (!title.empty()) out += "# " + MarkdownText(title, false) + "\n\n";
  std::string paragraph;
  bool contents = false;      // the paragraph is a contents list
  char16_t last = 0;          // the paragraph's last character
  bool full = false;          // the line before ran to the wrap column
  const auto flush = [&] {
    if (!paragraph.empty()) out += paragraph + "\n\n";
    paragraph.clear();
    contents = false;
  };
  for (size_t i = 0; i < lines.size(); ++i) {
    const auto line = TrimLine(lines[i]);
    const bool runsOn = full;
    full = width(lines[i]) * 2 >= wrapWidth;
    if (line.empty() || line == u"\x1") { flush(); continue; }
    if (levels[i] == kSubtitle) continue;
    if (levels[i] >= 2) {
      flush();
      std::u16string heading(line);
      for (size_t next = i + 1; next < lines.size() && next <= i + 2; ++next) {
        if (levels[next] != kSubtitle) continue;
        heading += TrimLine(lines[next]);
        break;
      }
      out += std::string(std::min(levels[i], 6u), '#') + " " + MarkdownText(heading, false) + "\n\n";
      continue;
    }
    if (levels[i] == kContentsEntry) {
      if (!contents) flush();
      if (!paragraph.empty()) paragraph += "\\\n";
      paragraph += MarkdownText(line, true);
      contents = true;
    } else if (wrapped && runsOn && !paragraph.empty() && !contents && !IndentedLine(ToUtf8(lines[i]))) {
      // A hard wrapped line runs on; Chinese needs no space between them.
      if (!WideCharacter(last) || !WideCharacter(line.front())) paragraph += ' ';
      paragraph += MarkdownText(line, false);
    } else {
      flush();
      paragraph = MarkdownText(line, true);
    }
    last = line.back();
  }
  flush();
  while (EndsWith(out, "\n\n")) out.pop_back();
  return out;
}

/*****************************************************************************
 * AddParagraphChapters
 *
 *****************************************************************************/
std::string AddParagraphChapters(std::string markdown) {
  std::vector<std::u16string> lines;
  std::vector<size_t> starts;
  SplitLines(markdown, lines, starts);
  // A paragraph of one line of text, not Markdown syntax.
  std::vector<bool> eligible(lines.size());
  for (size_t i = 0; i < lines.size(); ++i) {
    const auto& line = lines[i];
    if (line.empty() || Contains(u"#>|!`-*[< \t", line[0])) continue;
    if (line.back() == u'\\') continue;
    if ((i && !lines[i - 1].empty()) || (i + 1 < lines.size() && !lines[i + 1].empty())) continue;
    eligible[i] = true;
  }
  // Escapes go, so that "1\.标题" is read as "1.标题".
  std::vector<std::u16string> plain(lines.size());
  for (size_t i = 0; i < lines.size(); ++i) {
    if (!eligible[i]) continue;
    for (size_t at = 0; at < lines[i].size(); ++at) {
      if (lines[i][at] == u'\\' && at + 1 < lines[i].size()) ++at;
      plain[i] += lines[i][at];
    }
  }
  const auto levels = BookLevels(markdown, plain, starts, false, eligible);
  if (std::count_if(levels.begin(), levels.end(), [](unsigned level) { return level >= 2; }) < 2) return markdown;
  // A book with headings of its own keeps them; those found are parts of
  // the one before them ("追捕（2）" in "第一章").
  const auto headingLevel = [&](size_t i) -> unsigned {
    size_t hashes = 0;
    while (hashes < lines[i].size() && lines[i][hashes] == u'#') ++hashes;
    return hashes && hashes <= 6 && hashes < lines[i].size() && lines[i][hashes] == u' ' ? static_cast<unsigned>(hashes) : 0;
  };
  size_t own = 0;
  for (size_t i = 0; i < lines.size(); ++i) own += headingLevel(i) ? 1 : 0;
  unsigned above = 1;   // the level of the book's last heading
  std::string result;
  size_t copied = 0;
  for (size_t i = 0; i < lines.size(); ++i) {
    if (const auto level = headingLevel(i)) above = level;
    if (levels[i] < 2 || levels[i] == kSubtitle) continue;
    const unsigned level = own >= 3 ? above + levels[i] - 1 : levels[i];
    result.append(markdown, copied, starts[i] - copied);
    result += std::string(std::min(level, 6u), '#') + " ";
    copied = starts[i];
  }
  result.append(markdown, copied, std::string::npos);
  return result;
}

} // namespace macmr::core
