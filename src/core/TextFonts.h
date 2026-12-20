/************************************************************************
 *
 *  MacMR - Text in Other Fonts
 *
 *  FILE:      core/TextFonts.h
 *
 *  PURPOSE:   Runs of Markdown that the renderer sets in another installed
 *             font, such as an EPUB book's quotes in KaiTi, and the em
 *             sized pictures books use for rare characters. Port of the
 *             TextFonts and PictureEmTitle parts of WinMR src/document.h.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#pragma once

#include <cstddef>
#include <string>
#include <string_view>
#include <vector>

namespace macmr::core {

// Text shown in another font. `faces` are installed font family names; a
// run's `face` is 1 based, 0 being the reader's own font (to undo an outer
// run). Runs are byte ranges of the Markdown, each inside or apart from the
// others. Headings and code keep the reader's fonts.
struct FontRun {
  size_t start = 0;
  size_t end = 0;
  unsigned face = 0;
};
struct TextFonts {
  std::vector<std::u16string> faces;
  std::vector<FontRun> runs;          // sorted by start, outer runs first
};

// Walks the runs as the renderer reads the Markdown front to back; going
// back starts over, so any order works but forward is linear.
class FaceCursor {
public:
  explicit FaceCursor(const TextFonts* fonts) : fonts_(fonts) {}

  bool Active() const { return fonts_ != nullptr && !fonts_->runs.empty(); }

  // The face of the innermost run holding Markdown byte `offset` (0 for
  // the reader's font), and in `until` where that may change: the next run
  // start or the end of this one (npos when nothing follows).
  unsigned At(size_t offset, size_t& until);

private:
  const TextFonts* fonts_;
  std::vector<const FontRun*> open_;
  size_t next_ = 0;
  size_t last_ = 0;
};

// The RTF font table entries for `fonts.faces`, numbered from \f<first>.
std::string RtfFontTable(const TextFonts& fonts, unsigned first);

// A picture whose title starts with this is sized in em of the text around
// it, "em:WxH" (0 for a side that follows the picture's aspect ratio), as
// books draw rare characters. The title is not shown.
inline constexpr std::string_view PictureEmTitle = "em:";

// Reads "em:WxH"; false when `title` is not one, or both sides are 0.
bool ParseEmTitle(std::string_view title, double& width, double& height);

} // namespace macmr::core
