/************************************************************************
 *
 *  MacMR - Book Converter
 *
 *  FILE:      core/Convert.cpp
 *
 *  PURPOSE:   See Convert.h. Port of WinMR convert.cpp, less its WIC
 *             picture code, which the tool supplies.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR convert.cpp
 *
 ************************************************************************/

#include "core/Convert.h"

#include "core/Epub.h"
#include "core/MdDocument.h"
#include "core/PlainText.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <vector>
#include <map>
#include <cstring>
#include <set>
#include <stdexcept>
#include <utility>

namespace macmr::core::convert {

namespace fs = std::filesystem;

namespace {

std::string Lower(std::string text) {
  for (auto& ch : text) {
    if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch - 'A' + 'a');
  }
  return text;
}

bool EndsWith(std::string_view text, std::string_view end) {
  return text.size() >= end.size() && text.substr(text.size() - end.size()) == end;
}

bool IsBook(const fs::path& path) {
  const auto extension = Lower(path.extension().string());
  return extension == ".txt" || extension == ".epub";
}

void WriteFile(const fs::path& path, std::string_view bytes) {
  std::ofstream file(path, std::ios::binary | std::ios::trunc);
  file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
  file.close();
  if (!file) throw std::runtime_error("Cannot write " + path.string() + ".");
}

std::string Escape(std::string_view text) {
  std::string result;
  for (const char ch : text) {
    if (std::string_view("\\`*_[]<>|~&#").find(ch) != std::string_view::npos) result += '\\';
    result += ch;
  }
  return result;
}

constexpr const char* kUsage =
  "macmr-convert - converts the .txt and .epub books in a folder to Markdown.\n"
  "\n"
  "Usage: macmr-convert [-r] [-f] [folder or file ...]\n"
  "\n"
  "  Each book gets a <name>.md beside it (and a <name>.images folder for the\n"
  "  pictures of an EPUB). The current folder is converted by default.\n"
  "  -r  also the folders below\n"
  "  -f  convert again, replacing an existing .md\n";

} // namespace

bool ShrunkSize(unsigned width, unsigned height, double dpiX, double dpiY, unsigned& targetWidth,
                unsigned& targetHeight) {
  if (!width || !height) return false;
  if (!(dpiX > 0) || !(dpiY > 0)) dpiX = dpiY = 96;
  targetWidth = width;
  targetHeight = height;
  // Small inline glyph pictures (gaiji) keep their source resolution:
  // normalising them before em sizing makes them needlessly blurry.
  if (std::max(width, height) >= 512) {
    if (dpiX > 96) targetWidth = std::max(1u, static_cast<unsigned>(std::lround(width * 96 / dpiX)));
    if (dpiY > 96) targetHeight = std::max(1u, static_cast<unsigned>(std::lround(height * 96 / dpiY)));
  }
  const unsigned limit = std::max(targetWidth, targetHeight);
  if (limit > kMaxPictureSide) {
    const double ratio = static_cast<double>(kMaxPictureSide) / limit;
    targetWidth = std::max(1u, static_cast<unsigned>(targetWidth * ratio));
    targetHeight = std::max(1u, static_cast<unsigned>(targetHeight * ratio));
  }
  return targetWidth < width || targetHeight < height;
}

size_t CountHeadings(std::string_view markdown) {
  size_t count = 0;
  for (size_t at = 0; at < markdown.size();) {
    if (markdown[at] == '#') {
      size_t hashes = 0;
      while (at + hashes < markdown.size() && markdown[at + hashes] == '#') ++hashes;
      if (hashes <= 6 && at + hashes < markdown.size() && markdown[at + hashes] == ' ') ++count;
    }
    const auto end = markdown.find('\n', at);
    if (end == std::string_view::npos) break;
    at = end + 1;
  }
  return count;
}

std::string ConvertText(const fs::path& path) {
  auto encoding = Encoding::Unknown;
  std::u16string title;
  try {
    title = FromUtf8(path.stem().string());
  } catch (const std::exception&) {
  }
  return PlainTextToMarkdown(ReadMarkdown(path, encoding), title);
}

namespace {

// The heading lines of `markdown` (ATX, outside fenced code) with the
// anchor each gets, as MacMR's renderer makes them when it lists the same
// headings, else GitHub style from the line itself.
std::vector<std::pair<size_t, std::string>> HeadingSlugs(const std::string& markdown) {
  std::vector<std::pair<size_t, std::string>> headings;
  std::vector<std::string> titles;
  std::string fence;
  size_t line = 0;
  for (size_t at = 0; at <= markdown.size(); ++line) {
    auto end = markdown.find('\n', at);
    if (end == std::string::npos) end = markdown.size();
    const std::string_view text(markdown.data() + at, end - at);
    const auto marker = text.substr(0, 3);
    if (marker == "```" || marker == "~~~") {
      if (fence.empty()) fence = std::string(marker);
      else if (marker == fence) fence.clear();
    } else if (fence.empty() && !text.empty() && text[0] == '#') {
      size_t hashes = 0;
      while (hashes < text.size() && text[hashes] == '#') ++hashes;
      if (hashes <= 6 && hashes < text.size() && text[hashes] == ' ') {
        auto title = text.substr(hashes + 1);
        while (!title.empty() && (title.back() == '#' || title.back() == ' ')) title.remove_suffix(1);
        std::string plain;
        for (size_t i = 0; i < title.size(); ++i) {
          if (title[i] == '\\' && i + 1 < title.size()) plain += title[++i];
          else if (!strchr("*_`", title[i])) plain += title[i];
        }
        headings.emplace_back(line, std::string());
        titles.push_back(plain);
      }
    }
    at = end + 1;
  }
  const auto document = RenderMarkdown(markdown);
  if (document.headings.size() == headings.size()) {
    for (size_t i = 0; i < headings.size(); ++i) headings[i].second = ToUtf8(document.headings[i].slug);
    return headings;
  }
  std::map<std::u16string, unsigned> slugs;
  for (size_t i = 0; i < headings.size(); ++i) {
    std::u16string base;
    try {
      base = Slug(FromUtf8(titles[i]));
    } catch (const std::exception&) {
    }
    auto slug = base;
    if (slugs.find(slug) != slugs.end()) {
      auto& repeat = slugs[base];
      do slug = base + u"-" + FromUtf8(std::to_string(++repeat));
      while (slugs.find(slug) != slugs.end());
    }
    slugs.emplace(slug, 0);
    headings[i].second = ToUtf8(slug);
  }
  return headings;
}

// Links within the book ("#epub-N") lead to the heading at or before the
// line they aim at, since raw HTML anchors are not read; `lines[N]` is that
// line, npos when the link leads out of the book (it then goes to the top).
std::string RewriteLinks(const std::string& markdown, const std::vector<size_t>& lines) {
  const auto headings = HeadingSlugs(markdown);
  const auto tag = "<#" + std::string(epub::LinkPrefix);
  std::string result;
  size_t copied = 0;
  for (size_t at = markdown.find(tag); at != std::string::npos; at = markdown.find(tag, at + 1)) {
    size_t digits = at + tag.size();
    while (digits < markdown.size() && markdown[digits] >= '0' && markdown[digits] <= '9') ++digits;
    if (digits == at + tag.size() || digits >= markdown.size() || markdown[digits] != '>') continue;
    const auto index = static_cast<size_t>(std::strtoull(markdown.c_str() + at + tag.size(), nullptr, 10));
    std::string target = "#";
    if (index < lines.size() && lines[index] != std::string::npos) {
      const auto after = std::upper_bound(headings.begin(), headings.end(), lines[index],
                                          [](size_t line, const auto& heading) { return line < heading.first; });
      if (after != headings.begin()) target += std::prev(after)->second;
    }
    result.append(markdown, copied, at - copied);
    result += "<" + target + ">";
    copied = digits + 1;
  }
  result.append(markdown, copied, std::string::npos);
  return result;
}

} // namespace

std::string ConvertEpub(const fs::path& path, const fs::path& target, size_t& pictures, const PictureScaler& scale) {
  auto book = epub::Read(path);
  auto& markdown = book.markdown;
  const auto lineStart = [&](size_t offset) {
    offset = std::min(offset, markdown.size());
    while (offset && markdown[offset - 1] != '\n') --offset;
    return offset;
  };

  // The line each link within the book leads to, before headings are added.
  std::vector<size_t> starts{0};
  for (size_t at = markdown.find('\n'); at != std::string::npos; at = markdown.find('\n', at + 1))
    starts.push_back(at + 1);
  const auto lineOf = [&](size_t offset) {
    return static_cast<size_t>(std::upper_bound(starts.begin(), starts.end(), offset) - starts.begin()) - 1;
  };
  std::vector<size_t> linkLines;
  for (const auto anchor : book.anchors)
    linkLines.push_back(anchor == std::string::npos ? anchor : lineOf(std::min(anchor, markdown.size())));

  // Headings for the entries of its table of contents that do not lead to
  // one. Raw HTML anchors are omitted: MacMR's Markdown reader disables HTML.
  std::vector<std::pair<size_t, std::string>> inserts;
  std::set<size_t> headed;
  for (const auto& entry : book.contents) {
    const size_t at = lineStart(entry.offset);
    if (at >= markdown.size() || markdown[at] == '#' || !headed.insert(at).second) continue;
    const auto title = ToUtf8(entry.title);
    if (title.empty()) continue;
    const std::string hashes(std::min(entry.level, 6u), '#');
    const auto end = markdown.find('\n', at);
    if (markdown.substr(at, end == std::string::npos ? std::string::npos : end - at) == Escape(title))
      inserts.emplace_back(at, hashes + " ");
    else
      inserts.emplace_back(at, hashes + " " + Escape(title) + "\n\n");
  }
  std::stable_sort(inserts.begin(), inserts.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
  for (auto it = inserts.rbegin(); it != inserts.rend(); ++it) markdown.insert(it->first, it->second);
  // A heading added at a line's start moves that line and those after it.
  for (auto& line : linkLines) {
    if (line == std::string::npos) continue;
    size_t moved = 0;
    for (const auto& [at, text] : inserts) {
      if (lineOf(at) > line) break;
      moved += static_cast<size_t>(std::count(text.begin(), text.end(), '\n'));
    }
    line += moved;
  }

  // Pictures go to "<name>.images/N-file.ext". The size a picture standing
  // for a character is drawn at stays as its title ("em:WxH"), which
  // MacMR and WinMR read; other viewers show it as a tooltip at most.
  const auto folderName = target.stem().string() + ".images";
  const auto folder = target.parent_path() / folderName;
  std::vector<std::string> files(book.pictures.size());
  pictures = 0;
  for (size_t i = 0; i < book.pictures.size(); ++i) {
    auto bytes = book.Picture(i);
    if (bytes.empty()) continue;
    const auto scaled = scale ? scale(bytes) : std::vector<unsigned char>{};
    if (!scaled.empty()) bytes = scaled;
    auto name = fs::path(book.pictures[i]).filename().string();
    if (name.empty()) name = "picture";
    if (!scaled.empty()) {
      const auto lower = Lower(name);
      const bool jpeg = EndsWith(lower, ".jpg") || EndsWith(lower, ".jpeg");
      name = fs::path(name).replace_extension(jpeg ? ".jpg" : ".png").string();
    }
    files[i] = std::to_string(i) + "-" + name;
    fs::create_directories(folder);
    WriteFile(folder / files[i], std::string_view(reinterpret_cast<const char*>(bytes.data()), bytes.size()));
    ++pictures;
  }
  const auto pictureTag = "<" + std::string(epub::PicturePrefix);
  std::string result;
  size_t copied = 0;
  for (size_t at = markdown.find(pictureTag); at != std::string::npos; at = markdown.find(pictureTag, at + 1)) {
    const auto close = markdown.find('>', at);
    if (close == std::string::npos) break;
    const auto index = static_cast<size_t>(std::strtoull(markdown.c_str() + at + pictureTag.size(), nullptr, 10));
    result.append(markdown, copied, at - copied);
    const auto& file = index < files.size() ? files[index] : std::string();
    result += "<" + (file.empty() ? std::string("missing") : folderName + "/" + file) + ">";
    copied = close + 1;
  }
  result.append(markdown, copied, std::string::npos);

  // A book made from plain text may have chapter lines that are no headings.
  result = AddParagraphChapters(std::move(result));
  // That keeps every line where it was, so the links can be aimed now.
  result = RewriteLinks(result, linkLines);
  if (result.empty() || result.back() != '\n') result += '\n';
  return result;
}

int Run(const std::vector<std::string>& arguments, std::ostream& out, const PictureScaler& scale) {
  bool recurse = false;
  bool force = false;
  std::vector<fs::path> inputs;
  for (const auto& argument : arguments) {
    const auto arg = Lower(argument);
    if (arg == "-r" || arg == "--recurse") recurse = true;
    else if (arg == "-f" || arg == "--force") force = true;
    else if (arg == "-h" || arg == "--help" || arg == "-?") {
      out << kUsage << "\n";
      return 0;
    } else if (!arg.empty() && arg[0] == '-') {
      out << "Unknown option " << argument << ".\n\n" << kUsage << "\n";
      return 2;
    } else inputs.emplace_back(argument);
  }
  if (inputs.empty()) inputs.emplace_back(".");

  std::vector<fs::path> books;
  for (const auto& input : inputs) {
    std::error_code error;
    if (fs::is_directory(input, error)) {
      const auto add = [&](const fs::directory_entry& entry) {
        if (entry.is_regular_file(error) && IsBook(entry.path())) books.push_back(entry.path());
      };
      if (recurse) {
        for (const auto& entry : fs::recursive_directory_iterator(input, error)) add(entry);
      } else {
        for (const auto& entry : fs::directory_iterator(input, error)) add(entry);
      }
    } else if (fs::is_regular_file(input, error) && IsBook(input)) {
      books.push_back(input);
    } else {
      out << "Not a folder, .txt or .epub file: " << input.string() << std::endl;
      return 2;
    }
  }
  std::sort(books.begin(), books.end());
  if (books.empty()) {
    out << "No .txt or .epub books found." << std::endl;
    return 0;
  }

  size_t converted = 0, skipped = 0, failed = 0;
  std::set<fs::path> written;
  for (const auto& book : books) {
    const auto target = fs::path(book).replace_extension(".md");
    if (written.count(target)) {
      out << "Skipped " << book.string() << ": " << target.filename().string()
          << " was just written from another book." << std::endl;
      ++skipped;
      continue;
    }
    std::error_code error;
    if (!force && fs::exists(target, error)) {
      out << "Skipped " << book.string() << ": " << target.filename().string() << " exists (-f converts again)."
          << std::endl;
      ++skipped;
      continue;
    }
    try {
      size_t pictures = 0;
      const bool isEpub = Lower(book.extension().string()) == ".epub";
      const auto markdown = isEpub ? ConvertEpub(book, target, pictures, scale) : ConvertText(book);
      WriteFile(target, markdown);
      written.insert(target);
      out << "Converted " << book.string() << " to " << target.filename().string() << " ("
          << CountHeadings(markdown) << " headings";
      if (pictures) out << ", " << pictures << " pictures";
      out << ")." << std::endl;
      ++converted;
    } catch (const std::exception& error) {
      out << "Failed " << book.string() << ": " << error.what() << std::endl;
      ++failed;
    }
  }
  out << converted << " converted, " << skipped << " skipped, " << failed << " failed." << std::endl;
  return failed ? 1 : 0;
}

} // namespace macmr::core::convert
