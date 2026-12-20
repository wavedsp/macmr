/************************************************************************
 *
 *  MacMR - Plain Text Books
 *
 *  FILE:      core/PlainText.h
 *
 *  PURPOSE:   Chapter headings and paragraphs for .txt files: finds the
 *             chapter lines of a plain text book (第一章, Chapter 3, ...)
 *             so it gets a contents sidebar, and tells the renderer how
 *             its lines make paragraphs. Port of the plain text half of
 *             WinMR src/document.cpp.
 *
 *             Text is std::u16string, as in MdDocument.h; a line length
 *             counts UTF-16 units exactly as WinMR's wchar_t did.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#pragma once

#include "core/MdDocument.h"

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace macmr::core {

// A .txt file: read as Markdown, but given chapter headings when it has none
// and rendered with RenderOptions::plainText.
bool IsPlainText(const std::filesystem::path& path);

// How a line names a part of a book: 1 for a part or volume (第一部, 卷二,
// Part 2), 2 for a chapter or a named section such as a preface (第三章,
// 第十回, 序言, 后记, Chapter 3, Epilogue), 3 for a section (第二节), and
// 0 for any other text. Only short lines count, and never an item of a
// numbered list, which is what a contents page in plain text looks like.
unsigned ChapterRank(std::u16string_view line);

// Turns the chapter lines of a plain text book into Markdown headings, so
// they are listed in the contents sidebar. The first line becomes the title
// when it is short. Text that already has a Markdown heading, or fewer than
// two chapter lines, is returned unchanged. Lines are only prefixed, never
// added or removed, so a line number in the result is one in the file.
std::string AddChapterHeadings(std::string text);

// A line AddChapterHeadings rewrote: its 1 based number and its length
// before and after, in UTF-16 units without the line end.
struct LineEdit {
  size_t line = 0;
  long removed = 0;
  long added = 0;
};

// The same, noting each line it rewrote in `edits` (in line order).
std::string AddChapterHeadings(std::string text, std::vector<LineEdit>& edits);

// A place found by LocateSource in text that AddChapterHeadings changed, as
// a place in the file itself. A place on a rewritten line goes to its start.
SourcePlace FilePlace(SourcePlace place, const std::vector<LineEdit>& edits);

// A plain text book (UTF-8) as a Markdown file for any Markdown viewer,
// under the heading `title` when one is given. Unlike AddChapterHeadings it
// looks at the whole book: besides chapter lines it finds the titles of a
// contents list where they come again (a title that comes again, "(2)",
// is a part of that chapter) and series of short lines numbering the same
// words 1, 2, 3 ("煮酒论英雄之一", "1壮丽的废墟"). Each line becomes a
// paragraph, or, in hard wrapped text, the lines between blank lines; the
// contents list keeps its lines.
std::string PlainTextToMarkdown(std::string_view text, std::u16string_view title = {});

// Makes headings of the chapter lines of Markdown whose paragraphs are
// single lines, such as a converted EPUB book, the same way. In a book with
// headings of its own (three or more), those found are parts of the heading
// before them.
std::string AddParagraphChapters(std::string markdown);

// ----- Used by the renderer for RenderOptions::plainText -----

// Plain text (UTF-8) is hard wrapped when its lines run on to the next at
// about the same width, up to 160 columns, as Project Gutenberg books do at
// 70; paragraphs are then apart by blank lines. Otherwise each line is a
// paragraph.
bool HardWrapped(std::string_view text);

// A line of plain text that starts a paragraph of its own: indented by an
// ideographic space, a tab or two spaces.
bool IndentedLine(std::string_view line);

// Chinese, Japanese and Korean characters, written two columns wide and with
// no spaces between words. A high surrogate stands for any character beyond
// the BMP.
bool WideCharacter(char32_t ch);

// The character at the start of UTF-8 text, 0 for none. Characters beyond
// the BMP come back as a high surrogate, enough to tell their class.
char32_t FirstCharacter(std::string_view text);

} // namespace macmr::core
