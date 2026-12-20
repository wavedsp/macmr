/************************************************************************
 *
 *  MacMR - Book Converter
 *
 *  FILE:      core/Convert.h
 *
 *  PURPOSE:   The portable part of macmr-convert, a command line tool
 *             that converts the .txt and .epub books in a folder to
 *             Markdown (.md) files beside them, for MacMR or any other
 *             Markdown viewer.
 *
 *             Text is decoded as MacMR reads it (UTF-8, UTF-16, GB18030)
 *             and its chapters are found from the whole book
 *             (PlainTextToMarkdown). EPUB books are converted as MacMR
 *             shows them; their pictures go to a "<name>.images" folder,
 *             links within the book lead to anchors, and the table of
 *             contents becomes headings.
 *
 *             Shrinking pictures needs an image codec, which the core
 *             does not have: the tool passes one in (ImageIO).
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR convert.cpp
 *
 ************************************************************************/

#pragma once

#include <filesystem>
#include <functional>
#include <ostream>
#include <string>
#include <string_view>
#include <vector>

namespace macmr::core::convert {

// The longest side a converted picture keeps, in pixels.
inline constexpr unsigned kMaxPictureSide = 1600;

// The size a picture is shrunk to: pictures of 512 pixels or more (not
// small inline glyphs) are brought to 96 dpi, then the longest side to
// 1600. Returns false when the picture keeps its size.
bool ShrunkSize(unsigned width, unsigned height, double dpiX, double dpiY, unsigned& targetWidth,
                unsigned& targetHeight);

// Gives a picture's file bytes shrunk as ShrunkSize says, re-encoded as
// JPEG for a JPEG and PNG otherwise, or nothing to keep the original.
using PictureScaler = std::function<std::vector<unsigned char>(const std::vector<unsigned char>& original)>;

// A plain text book as Markdown.
std::string ConvertText(const std::filesystem::path& path);

// An EPUB book as Markdown, its pictures written to "<target stem>.images"
// beside `target`; `pictures` is how many were written.
std::string ConvertEpub(const std::filesystem::path& path, const std::filesystem::path& target, size_t& pictures,
                        const PictureScaler& scale = {});

// The ATX headings in Markdown.
size_t CountHeadings(std::string_view markdown);

// The whole tool: arguments (without the program name), progress lines to
// `out`. Returns the exit code: 0, 1 when a book failed, 2 for bad
// arguments.
int Run(const std::vector<std::string>& arguments, std::ostream& out, const PictureScaler& scale = {});

} // namespace macmr::core::convert
