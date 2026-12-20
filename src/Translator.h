/************************************************************************
 *
 *  MacMR - Translation
 *
 *  FILE:      Translator.h
 *
 *  PURPOSE:   Chinese ⇄ English lookups in the reader, as WinMR has them:
 *             resting the mouse on an English word (or on selected
 *             Chinese) shows a TranslatePopup, and the reader's right-click
 *             menu offers Translate, Copy, Select All and Translate on
 *             Hover. CC-CEDICT is read from the app bundle on a background
 *             queue the first time the mouse moves over the text; without
 *             it nothing is offered.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#pragma once

#import <Cocoa/Cocoa.h>

#include "core/Dictionary.h"

#include <memory>

@class MmrController, MmrReaderView, MmrTranslatePopup;

@interface MmrTranslator : NSObject
- (instancetype)initWithController:(MmrController*)controller reader:(MmrReaderView*)reader;
// The reader's right-click menu.
- (NSMenu*)menuForEvent:(NSEvent*)event;
- (void)hide;
// Hides the popup if it is shown; YES if it was (Esc).
- (BOOL)dismiss;
@property(nonatomic, readonly) BOOL popupVisible;
@property(nonatomic, readonly) MmrTranslatePopup* popup;

// For tests and the smoke test: use `dictionary` instead of the bundle's,
// wait for the bundle's, and translate at a character as a hover (`hover`)
// or the menu's Translate would. YES if the popup was shown.
- (void)useDictionary:(std::shared_ptr<const macmr::core::Dictionary>)dictionary;
- (BOOL)waitForDictionary;
- (BOOL)translateAtIndex:(NSUInteger)index hover:(BOOL)hover;
// The smoke test's check with the bundle's dictionary: "pass", "skipped"
// when the bundle has none, or "fail".
- (NSString*)smokeTest;
@end
