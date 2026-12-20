/************************************************************************
 *
 *  MacMR - Translation Popup
 *
 *  FILE:      TranslatePopup.h
 *
 *  PURPOSE:   The small window that shows a dictionary translation next to
 *             a word of the reader: each word in large type (simplified)
 *             with its pinyin, then its senses. It never takes the focus
 *             or the mouse, so reading and selecting go on underneath.
 *             WinMR's TranslationPopup.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#pragma once

#import <Cocoa/Cocoa.h>

#include "core/Dictionary.h"
#include "core/MdDocument.h"

#include <string>

@interface MmrTranslatePopup : NSObject
// Shows `translation` below `word` (screen coordinates), or above it when
// there is no room below. `note` is an extra muted line ("eating → eat",
// or why there is nothing to show).
- (void)showTranslation:(const macmr::core::Translation&)translation
                   note:(const std::u16string&)note
                   word:(NSRect)word
                palette:(const macmr::core::Palette&)palette
                 parent:(NSWindow*)parent;
- (void)hide;
@property(nonatomic, readonly) BOOL visible;
// What the popup shows, one line per headword, senses or note, for tests.
@property(nonatomic, readonly) NSString* shownText;
@property(nonatomic, readonly) NSWindow* window;
@end
