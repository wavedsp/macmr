/************************************************************************
 *
 *  MacMR - Text in Other Fonts
 *
 *  FILE:      core/TextFonts.cpp
 *
 *  PURPOSE:   See TextFonts.h.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "core/TextFonts.h"

#include <algorithm>
#include <cstdlib>

namespace macmr::core {

unsigned FaceCursor::At(size_t offset, size_t& until) {
  until = std::string::npos;
  if (!Active()) return 0;
  if (offset < last_) {
    next_ = 0;
    open_.clear();
  }
  last_ = offset;
  const auto& all = fonts_->runs;
  while (true) {
    while (!open_.empty() && open_.back()->end <= offset) open_.pop_back();
    if (next_ < all.size() && all[next_].start <= offset) {
      if (all[next_].end > offset) open_.push_back(&all[next_]);
      ++next_;
      continue;
    }
    break;
  }
  if (next_ < all.size()) until = all[next_].start;
  if (!open_.empty()) until = std::min(until, open_.back()->end);
  const unsigned face = open_.empty() ? 0 : open_.back()->face;
  return face <= fonts_->faces.size() ? face : 0;
}

std::string RtfFontTable(const TextFonts& fonts, unsigned first) {
  std::string table;
  for (size_t i = 0; i < fonts.faces.size(); ++i) {
    table += "{\\f" + std::to_string(first + i) + "\\fnil\\fcharset0 ";
    for (const char16_t ch : fonts.faces[i]) {
      if (ch == u'\\' || ch == u'{' || ch == u'}' || ch == u';' || ch < 32) continue;
      if (ch < 127) table += static_cast<char>(ch);
      else table += "\\u" + std::to_string(static_cast<unsigned>(ch)) + "?";
    }
    table += ";}";
  }
  return table;
}

bool ParseEmTitle(std::string_view title, double& width, double& height) {
  if (title.substr(0, PictureEmTitle.size()) != PictureEmTitle) return false;
  const std::string rest(title.substr(PictureEmTitle.size()));
  char* end = nullptr;
  width = std::strtod(rest.c_str(), &end);
  if (end == rest.c_str() || *end != 'x') return false;
  const char* second = end + 1;
  height = std::strtod(second, &end);
  if (end == second || *end != '\0') return false;
  return width >= 0 && height >= 0 && width <= 50 && height <= 50 && (width > 0 || height > 0);
}

} // namespace macmr::core
