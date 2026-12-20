/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/EpubArchive.cpp
 *
 *  PURPOSE:   The ZIP reader over an .epub file's bytes (stored and
 *             deflated entries, through zlib), with the per-book budget
 *             of unpacked data, and Book::Picture. Port of WinMR
 *             src/epub.cpp.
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

#include <zlib.h>

namespace macmr::core::epub {

std::runtime_error Damaged() { return std::runtime_error("The EPUB file is damaged."); }

bool StartsWith(std::string_view text, std::string_view prefix) {
  return text.substr(0, prefix.size()) == prefix;
}
bool StartsWith(std::string_view text, char ch) { return !text.empty() && text.front() == ch; }
bool EndsWith(std::string_view text, std::string_view suffix) {
  return text.size() >= suffix.size() && text.substr(text.size() - suffix.size()) == suffix;
}

std::string Lower(std::string_view text) {
  std::string result(text);
  for (auto& ch : result) if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch - 'A' + 'a');
  return result;
}

Archive::Archive(std::string bytes) : data(std::move(bytes)) {
  if (data.size() < 22) throw std::runtime_error("This is not an EPUB book.");
  // The end-of-directory record is the last thing in the file, followed
  // only by a comment of up to 64 KB.
  size_t end = std::string::npos;
  for (size_t at = data.size() - 22;; --at) {
    if (U32(at) == 0x06054b50) { end = at; break; }
    if (at == 0 || data.size() - at > 22 + 0xffff) break;
  }
  if (end == std::string::npos) throw std::runtime_error("This is not an EPUB book.");
  const unsigned count = U16(end + 10);
  const uint32_t offset = U32(end + 16);
  if (count == 0xffff || offset == 0xffffffff) throw std::runtime_error("ZIP64 EPUB files are not supported.");
  size_t at = offset;
  for (unsigned i = 0; i < count; ++i) {
    if (at > end || end - at < 46 || U32(at) != 0x02014b50) throw Damaged();
    const Item item{U16(at + 8), U16(at + 10), U32(at + 20), U32(at + 24), U32(at + 42)};
    const size_t nameSize = U16(at + 28);
    if (end - at - 46 < nameSize) throw Damaged();
    std::string name = data.substr(at + 46, nameSize);
    lower.emplace(Lower(name), name);
    items.emplace(std::move(name), item);
    at += 46 + nameSize + U16(at + 30) + U16(at + 32);
  }
}

const std::string* Archive::Name(std::string_view name) const {
  if (const auto found = items.find(name); found != items.end()) return &found->first;
  if (const auto found = lower.find(Lower(name)); found != lower.end()) return &found->second;
  return nullptr;
}

std::optional<std::string> Archive::Read(std::string_view name, size_t limit) const {
  const auto* actual = Name(name);
  if (!actual) return std::nullopt;
  const auto& item = items.find(*actual)->second;
  if (item.flags & 1) throw std::runtime_error("This EPUB is protected (DRM) and cannot be shown.");
  if (item.local > data.size() || data.size() - item.local < 30 || U32(item.local) != 0x04034b50) throw Damaged();
  const size_t start = item.local + 30 + U16(item.local + 26) + U16(item.local + 28);
  if (start > data.size() || item.packed > data.size() - start) throw Damaged();
  if (item.size > limit) throw std::runtime_error("A file in the EPUB is too large to show.");
  const std::string_view packed(data.data() + start, item.packed);
  if (item.method == 0) {
    if (packed.size() != item.size) throw Damaged();
    return std::string(packed);
  }
  if (item.method != 8) throw std::runtime_error("The EPUB uses a compression method MacMR does not know.");
  {
    // Each file counts once against the book's budget, so a small file
    // that inflates hugely cannot be unpacked again and again.
    const std::lock_guard<std::mutex> lock(mutex);
    if (charged.find(*actual) == charged.end()) {
      if (item.size > MaxUnpackedBytes - unpacked)
        throw std::runtime_error("This EPUB unpacks to too much data to show.");
      unpacked += item.size;
      charged.insert(*actual);
    }
  }
  std::string output(item.size, '\0');
  if (output.empty()) return output;
  z_stream stream{};
  if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) throw Damaged();
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(packed.data()));
  stream.avail_in = static_cast<uInt>(packed.size());
  stream.next_out = reinterpret_cast<Bytef*>(output.data());
  stream.avail_out = static_cast<uInt>(output.size());
  const int result = inflate(&stream, Z_FINISH);
  const auto produced = stream.total_out;
  inflateEnd(&stream);
  if (result != Z_STREAM_END || produced != output.size()) throw Damaged();
  return output;
}

unsigned Archive::U16(size_t at) const {
  return static_cast<unsigned char>(data[at]) | static_cast<unsigned>(static_cast<unsigned char>(data[at + 1])) << 8;
}

uint32_t Archive::U32(size_t at) const { return U16(at) | static_cast<uint32_t>(U16(at + 2)) << 16; }

std::vector<unsigned char> Book::Picture(size_t index) const {
  if (!archive || index >= pictures.size()) return {};
  try {
    const auto bytes = archive->Read(pictures[index], 32u << 20);
    if (!bytes) return {};
    return {bytes->begin(), bytes->end()};
  } catch (const std::exception&) {
    return {};
  }
}

} // namespace macmr::core::epub
