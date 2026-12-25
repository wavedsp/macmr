/************************************************************************
 *
 *  MacMR - PDF Bookmark Titles
 *
 *  FILE:      core/PdfTitle.h
 *
 *  PURPOSE:   Repairs PDF bookmark titles that lost a byte.
 *
 *  Update:    2026.12 Ported from WinMR src/pdfoutline.cpp
 *
 ************************************************************************/

#pragma once

#include <string>
#include <string_view>

namespace macmr::core {

// Some PDF writers lose the byte 09 of a UTF-16 bookmark title, as in U+4E09
// (three), which misreads everything after it. An odd length gives that away:
// this puts the byte back where the title reads best. Takes the string as
// stored in the PDF; empty when it is not damaged or reads well nowhere.
std::u16string RestoredTitle(std::string_view bytes);

} // namespace macmr::core
