/************************************************************************
 *
 *  MacMR - Books in Tabs
 *
 *  FILE:      core/TabBook.cpp
 *
 *  PURPOSE:   The EPUB parts of the tab model (see TabModel.h, "Books"):
 *             a book's table of contents as the sidebar's headings, the
 *             first fold to the top level, and links within the book.
 *             Port of WinMR main.cpp's ReaderPosition, NumberSlug,
 *             ApplyContents, ParentSlugs and JumpToAnchor.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "core/TabModel.h"

#include <algorithm>

namespace macmr::core {

namespace {

// The slug of the next entry at `level` in a contents tree: its path of
// sibling numbers ("2.1.3").
std::u16string NumberSlug(std::vector<unsigned>& numbers, unsigned level) {
  numbers.resize(std::max(1u, level), 0);
  ++numbers.back();
  std::string slug;
  for (const auto number : numbers) slug += (slug.empty() ? "" : ".") + std::to_string(number);
  return FromUtf8(slug);
}

} // namespace

void UseBook(const std::shared_ptr<const epub::Book>& book, RenderOptions& options) {
  options.pictures = [book](const std::u16string& target) {
    size_t index = 0;
    return epub::PictureIndex(target, index) && index < book->pictures.size();
  };
  options.fonts = &book->fonts;
}

long ReaderPosition(const Document& document, size_t offset) {
  const auto mark = std::lower_bound(document.sources.begin(), document.sources.end(), offset,
    [](const SourceMark& candidate, size_t wanted) { return candidate.offset < wanted; });
  return mark == document.sources.end() ? static_cast<long>(document.text.size()) : mark->position;
}

void ApplyContents(Document& document, const epub::Book& book) {
  if (book.contents.empty()) return;
  std::vector<Heading> headings;
  std::vector<unsigned> numbers;
  for (const auto& entry : book.contents) {
    Heading heading;
    heading.title = entry.title;
    heading.slug = NumberSlug(numbers, entry.level);
    heading.level = entry.level;
    heading.position = heading.sourcePosition = ReaderPosition(document, entry.offset);
    headings.push_back(std::move(heading));
  }
  document.headings = std::move(headings);
}

std::set<std::u16string> ParentSlugs(const Document& document, size_t limit) {
  std::set<std::u16string> slugs;
  for (const long parent : OutlineParents(document, limit)) {
    if (parent >= 0) slugs.insert(document.headings[static_cast<size_t>(parent)].slug);
  }
  return slugs;
}

long BookLinkPosition(const Tab& tab, std::u16string_view target) {
  size_t index = 0;
  if (!tab.book || !epub::LinkIndex(target, index) || index >= tab.book->anchors.size() ||
      tab.book->anchors[index] == std::string::npos)
    return -1;
  const long predicted = ReaderPosition(tab.document, tab.book->anchors[index]);
  // The reader's actual text drifts from the prediction; the nearest entry
  // of the contents at or before it shows by how much.
  long drift = 0;
  for (const auto& heading : tab.document.headings) {
    if (heading.sourcePosition <= predicted) drift = heading.position - heading.sourcePosition;
  }
  return std::max(0L, predicted + drift);
}

} // namespace macmr::core
