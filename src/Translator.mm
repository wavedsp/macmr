/************************************************************************
 *
 *  MacMR - Translation
 *
 *  FILE:      Translator.mm
 *
 *  PURPOSE:   The reader's side of the dictionary: loading it, the hover
 *             timer, the popup's life and the right-click menu. WinMR's
 *             Translation section of main.cpp.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#import "Translator.h"

#import "AppShared.h"
#import "TranslatePopup.h"

#include <algorithm>
#include <mutex>
#include <string>

namespace {

enum class DictionaryState { Idle, Loading, Ready, Missing };

// What the background load hands back to the main thread.
struct Loaded {
  std::mutex lock;
  std::shared_ptr<const macmr::core::Dictionary> dictionary;
};

struct ReaderTranslation {
  macmr::core::Translation translation;
  std::u16string note;
  NSUInteger start = 0;    // the reader characters it is about
  NSUInteger end = 0;
};

constexpr NSTimeInterval kRestTime = 0.5;     // the mouse resting on a word
constexpr NSTimeInterval kWatchTime = 0.1;    // checks for the mouse leaving it
constexpr NSUInteger kMaxSelection = 200;
constexpr NSUInteger kAround = 64;

bool SameIgnoringCase(const std::u16string& a, const std::u16string& b) {
  return [NsUtf16(a) caseInsensitiveCompare:NsUtf16(b)] == NSOrderedSame;
}

} // namespace

@implementation MmrTranslator {
  __weak MmrController* controller_;
  __weak MmrReaderView* reader_;
  MmrTranslatePopup* popup_;
  DictionaryState state_;
  std::shared_ptr<const macmr::core::Dictionary> dictionary_;
  std::shared_ptr<Loaded> loaded_;
  dispatch_group_t loading_;
  NSTrackingArea* tracking_;
  NSTimer* restTimer_;
  NSTimer* watchTimer_;
  NSPoint mouse_;           // where the mouse rests, in the reader's coordinates
  BOOL pinned_;             // opened from the menu: stays until a click, key or scroll
  NSUInteger popupStart_;
  NSUInteger popupEnd_;
  int misses_;              // watch ticks with the mouse off those characters
  id eventMonitor_;
}

- (instancetype)initWithController:(MmrController*)controller reader:(MmrReaderView*)reader {
  self = [super init];
  if (self) {
    controller_ = controller;
    reader_ = reader;
    popup_ = [[MmrTranslatePopup alloc] init];
    state_ = DictionaryState::Idle;
    tracking_ = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                     NSTrackingInVisibleRect
               owner:self
            userInfo:nil];
    [reader addTrackingArea:tracking_];
    NSNotificationCenter* centre = NSNotificationCenter.defaultCenter;
    [centre addObserver:self selector:@selector(hideFor:) name:NSApplicationDidResignActiveNotification object:nil];
    [centre addObserver:self selector:@selector(hideFor:) name:NSWindowDidResignKeyNotification object:nil];
    [centre addObserver:self selector:@selector(hideFor:) name:NSViewBoundsDidChangeNotification
                 object:reader.enclosingScrollView.contentView];
    [centre addObserver:self selector:@selector(hideFor:) name:NSTextStorageDidProcessEditingNotification
                 object:reader.textStorage];
  }
  return self;
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [restTimer_ invalidate];
  [watchTimer_ invalidate];
  if (eventMonitor_) [NSEvent removeMonitor:eventMonitor_];
  MmrReaderView* reader = reader_;
  if (reader) [reader removeTrackingArea:tracking_];
}

- (MmrTranslatePopup*)popup {
  return popup_;
}

- (BOOL)popupVisible {
  return popup_.visible;
}

// ===================== Dictionary =====================

- (void)useDictionary:(std::shared_ptr<const macmr::core::Dictionary>)dictionary {
  dictionary_ = std::move(dictionary);
  state_ = dictionary_ ? DictionaryState::Ready : DictionaryState::Missing;
}

// Starts reading CC-CEDICT from the bundle, once; the reader never waits.
- (void)startDictionary {
  if (state_ != DictionaryState::Idle) return;
  NSString* path = [NSBundle.mainBundle pathForResource:@(macmr::core::kDictionaryFileName) ofType:nil];
  if (path == nil) {
    state_ = DictionaryState::Missing;
    return;
  }
  state_ = DictionaryState::Loading;
  loaded_ = std::make_shared<Loaded>();
  loading_ = dispatch_group_create();
  auto loaded = loaded_;
  const fs::path file = path.fileSystemRepresentation;
  dispatch_group_async(loading_, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    std::shared_ptr<const macmr::core::Dictionary> dictionary;
    try {
      dictionary = macmr::core::Dictionary::Load(file);
    } catch (const std::exception& error) {
      NSLog(@"MacMR: the dictionary could not be read: %s", error.what());
    }
    std::lock_guard<std::mutex> hold(loaded->lock);
    loaded->dictionary = std::move(dictionary);
  });
  __weak MmrTranslator* weakSelf = self;
  dispatch_group_notify(loading_, dispatch_get_main_queue(), ^{
    [weakSelf finishDictionary];
  });
}

- (void)finishDictionary {
  if (state_ != DictionaryState::Loading) return;
  {
    std::lock_guard<std::mutex> hold(loaded_->lock);
    dictionary_ = std::move(loaded_->dictionary);
  }
  loaded_.reset();
  state_ = dictionary_ ? DictionaryState::Ready : DictionaryState::Missing;
}

- (BOOL)waitForDictionary {
  [self startDictionary];
  if (state_ == DictionaryState::Loading) {
    dispatch_group_wait(loading_, DISPATCH_TIME_FOREVER);
    [self finishDictionary];
  }
  return dictionary_ != nullptr;
}

// ===================== Reader =====================

- (BOOL)active {
  MmrController* controller = controller_;
  MmrReaderView* reader = reader_;
  if (controller == nil || reader == nil) return NO;
  return controller->showingDocument_ && !reader.hiddenOrHasHiddenAncestor;
}

- (BOOL)hoverEnabled {
  MmrController* controller = controller_;
  if (controller == nil) return NO;
  const auto* tab = controller->state_->model.Current();
  return tab != nullptr && tab->hoverTranslate;
}

// The character under `point` (reader coordinates), or NSNotFound when the
// point is beside the text rather than on it.
- (NSUInteger)characterAt:(NSPoint)point {
  MmrReaderView* reader = reader_;
  NSLayoutManager* layout = reader.layoutManager;
  NSTextContainer* container = reader.textContainer;
  if (layout == nil || container == nil || reader.textStorage.length == 0) return NSNotFound;
  const NSPoint origin = reader.textContainerOrigin;
  const NSPoint inside = NSMakePoint(point.x - origin.x, point.y - origin.y);
  CGFloat fraction = 0;
  const NSUInteger glyph = [layout glyphIndexForPoint:inside inTextContainer:container
                       fractionOfDistanceThroughGlyph:&fraction];
  if (glyph >= layout.numberOfGlyphs) return NSNotFound;
  const NSRect box = [layout boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:container];
  if (!NSPointInRect(inside, box)) return NSNotFound;
  return [layout characterIndexForGlyphAtIndex:glyph];
}

// The screen rectangle of reader characters [start, end).
- (NSRect)screenRectFrom:(NSUInteger)start to:(NSUInteger)end {
  MmrReaderView* reader = reader_;
  NSLayoutManager* layout = reader.layoutManager;
  const NSUInteger length = reader.textStorage.length;
  start = std::min(start, length);
  end = std::clamp(end, start, length);
  const NSRange glyphs = [layout glyphRangeForCharacterRange:NSMakeRange(start, end - start) actualCharacterRange:nullptr];
  NSRect box = [layout boundingRectForGlyphRange:glyphs inTextContainer:reader.textContainer];
  box = NSOffsetRect(box, reader.textContainerOrigin.x, reader.textContainerOrigin.y);
  box = NSIntersectionRect(box, reader.visibleRect);
  return [reader.window convertRectToScreen:[reader convertRect:box toView:nil]];
}

// The translation of the selection or the word at `index`. A hover
// translates an English word by itself, but Chinese only when it is
// selected: Chinese has no spaces, so the word under the mouse is a guess,
// while a selection says what is meant. Empty `words` for nothing.
- (ReaderTranslation)translationAt:(NSUInteger)index hover:(BOOL)hover {
  ReaderTranslation result;
  MmrReaderView* reader = reader_;
  NSString* text = reader.textStorage.string;
  if (!dictionary_ || index == NSNotFound || index >= text.length) return result;
  const NSRange selection = reader.selectedRange;
  if (selection.length != 0 && NSLocationInRange(index, selection)) {
    result.start = selection.location;
    result.end = NSMaxRange(selection);
    if (selection.length > kMaxSelection) {
      result.note = u"The selection is too long to translate.";
      return result;
    }
    result.translation = macmr::core::TranslateText(*dictionary_, U16([text substringWithRange:selection]), 12);
    if (result.translation.words.empty()) result.note = u"Not found in the dictionary.";
    return result;
  }
  const NSUInteger from = index > kAround ? index - kAround : 0;
  const NSUInteger to = std::min<NSUInteger>(text.length, index + kAround);
  const std::u16string around = U16([text substringWithRange:NSMakeRange(from, to - from)]);
  const size_t position = index - from;
  if (position >= around.size()) return result;
  const auto target = macmr::core::WordAt(around, position);
  if (!target.length || (hover && target.chinese)) return result;
  result.translation = macmr::core::TranslateAt(*dictionary_, around, position, hover ? 4 : 8);
  if (result.translation.words.empty()) return result;
  result.start = from + result.translation.start;
  result.end = result.start + result.translation.length;
  if (!result.translation.chinese) {
    const auto word = around.substr(result.translation.start, result.translation.length);
    if (!SameIgnoringCase(word, result.translation.query)) result.note = word + u" \u2192 " + result.translation.query;
  }
  return result;
}

- (BOOL)show:(const ReaderTranslation&)found pinned:(BOOL)pinned {
  MmrController* controller = controller_;
  MmrReaderView* reader = reader_;
  if (controller == nil || reader == nil) return NO;
  if (found.translation.words.empty() && found.note.empty()) return NO;
  popupStart_ = found.start;
  popupEnd_ = std::max(found.end, found.start + 1);
  [popup_ showTranslation:found.translation
                     note:found.note
                     word:[self screenRectFrom:popupStart_ to:popupEnd_]
                  palette:*controller->state_->palette
                   parent:reader.window];
  pinned_ = pinned;
  misses_ = 0;
  [watchTimer_ invalidate];
  watchTimer_ = nil;
  if (!pinned) {
    __weak MmrTranslator* weakSelf = self;
    watchTimer_ = [NSTimer scheduledTimerWithTimeInterval:kWatchTime repeats:YES block:^(NSTimer*) {
      [weakSelf watchPopup];
    }];
  }
  [self watchEvents];
  return YES;
}

- (BOOL)translateAtIndex:(NSUInteger)index hover:(BOOL)hover {
  return [self show:[self translationAt:index hover:hover] pinned:!hover];
}

// While the popup is up, a click, a key or the wheel anywhere closes it;
// Esc closes only it.
- (void)watchEvents {
  if (eventMonitor_) return;
  __weak MmrTranslator* weakSelf = self;
  eventMonitor_ = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskLeftMouseDown |
                                                                NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown |
                                                                NSEventMaskScrollWheel
                                                        handler:^NSEvent*(NSEvent* event) {
    MmrTranslator* strongSelf = weakSelf;
    if (strongSelf == nil) return event;
    const BOOL escape = event.type == NSEventTypeKeyDown && event.keyCode == 53;
    return [strongSelf dismiss] && escape ? nil : event;
  }];
}

- (void)hide {
  [restTimer_ invalidate];
  restTimer_ = nil;
  [watchTimer_ invalidate];
  watchTimer_ = nil;
  if (eventMonitor_) {
    [NSEvent removeMonitor:eventMonitor_];
    eventMonitor_ = nil;
  }
  [popup_ hide];
  pinned_ = NO;
}

- (BOOL)dismiss {
  const BOOL shown = popup_.visible;
  [self hide];
  return shown;
}

- (void)hideFor:(NSNotification*)notification {
  (void)notification;
  if (popup_.visible || restTimer_ != nil) [self hide];
}

// ===================== Hover =====================

- (void)mouseMoved:(NSEvent*)event {
  MmrReaderView* reader = reader_;
  [restTimer_ invalidate];
  restTimer_ = nil;
  if (reader == nil || ![self hoverEnabled] || NSEvent.pressedMouseButtons != 0 || ![self active]) return;
  [self startDictionary];
  if (state_ == DictionaryState::Missing) return;
  mouse_ = [reader convertPoint:event.locationInWindow fromView:nil];
  [self restartTimer:kRestTime];
}

- (void)mouseExited:(NSEvent*)event {
  (void)event;
  [restTimer_ invalidate];
  restTimer_ = nil;
}

- (void)mouseEntered:(NSEvent*)event {
  (void)event;
}

- (void)restartTimer:(NSTimeInterval)delay {
  [restTimer_ invalidate];
  __weak MmrTranslator* weakSelf = self;
  restTimer_ = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer*) {
    [weakSelf rested];
  }];
}

// The mouse has rested on the text.
- (void)rested {
  restTimer_ = nil;
  if (state_ == DictionaryState::Loading) {
    [self restartTimer:0.2];   // ask again once it is read
    return;
  }
  MmrReaderView* reader = reader_;
  if (![self hoverEnabled] || !dictionary_ || ![self active] || !NSApp.active || !reader.window.keyWindow) return;
  const NSUInteger index = [self characterAt:mouse_];
  if (index == NSNotFound) return;
  if (popup_.visible && index >= popupStart_ && index < popupEnd_) return;   // already shown
  const ReaderTranslation found = [self translationAt:index hover:YES];
  if (found.translation.words.empty() && found.end <= found.start) return;
  [self show:found pinned:NO];
}

// A hover translation closes once the mouse leaves its word for a moment.
- (void)watchPopup {
  if (!popup_.visible || pinned_) {
    [watchTimer_ invalidate];
    watchTimer_ = nil;
    return;
  }
  const NSRect word = NSInsetRect([self screenRectFrom:popupStart_ to:popupEnd_], -4, -4);
  misses_ = NSPointInRect(NSEvent.mouseLocation, word) ? 0 : misses_ + 1;
  if (misses_ >= 3) [self hide];
}

- (NSString*)smokeTest {
  if (![self waitForDictionary]) return @"skipped";
  const auto chinese = macmr::core::TranslateText(*dictionary_, u"中国");
  if (chinese.words.empty() || chinese.words.front().pinyin.empty()) return @"fail";
  MmrReaderView* reader = reader_;
  NSString* text = reader.textStorage.string;
  const NSRange saved = reader.selectedRange;
  [reader setSelectedRange:NSMakeRange(0, 0)];
  BOOL shown = NO;
  BOOL tried = NO;
  for (NSUInteger i = 0; i < text.length && !shown; ++i) {
    const unichar c = [text characterAtIndex:i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
      tried = YES;
      shown = [self translateAtIndex:i hover:YES];
    }
  }
  // A book with no English word: translate a selection of its first two
  // Chinese characters instead.
  for (NSUInteger i = 0; !shown && i + 1 < text.length; ++i) {
    if (macmr::core::IsHan([text characterAtIndex:i]) && macmr::core::IsHan([text characterAtIndex:i + 1])) {
      tried = YES;
      [reader setSelectedRange:NSMakeRange(i, 2)];
      shown = [self translateAtIndex:i hover:YES];
      break;
    }
  }
  shown = shown && popup_.shownText.length != 0;
  [self hide];
  [reader setSelectedRange:saved];
  if (!tried) return @"skipped";
  return shown ? @"pass" : @"fail";
}

// ===================== Menu =====================

- (NSMenu*)menuForEvent:(NSEvent*)event {
  [self hide];
  MmrReaderView* reader = reader_;
  const NSPoint point = [reader convertPoint:event.locationInWindow fromView:nil];
  NSUInteger index = [self characterAt:point];
  if (index == NSNotFound && reader.selectedRange.length != 0) index = reader.selectedRange.location;
  const BOOL ready = [self waitForDictionary] && [self active];
  const ReaderTranslation found = ready ? [self translationAt:index hover:NO] : ReaderTranslation{};

  NSString* label = @"Translate";
  if (!dictionary_) {
    label = @"Translate (no dictionary)";
  } else if (!found.translation.words.empty()) {
    NSString* shown = found.translation.chinese
                          ? NsUtf16(found.translation.query)
                          : [reader.textStorage.string substringWithRange:NSMakeRange(found.start, found.end - found.start)];
    NSMutableString* clean = [shown mutableCopy];
    for (NSUInteger i = 0; i < clean.length; ++i) {
      if ([clean characterAtIndex:i] < u' ' || [clean characterAtIndex:i] == 0x2028 || [clean characterAtIndex:i] == 0x2029)
        [clean replaceCharactersInRange:NSMakeRange(i, 1) withString:@" "];
    }
    if (clean.length > 24) shown = [[clean substringToIndex:23] stringByAppendingString:@"\u2026"];
    else shown = clean;
    label = [NSString stringWithFormat:@"Translate \u201c%@\u201d", shown];
  }

  NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
  menu.autoenablesItems = NO;
  NSMenuItem* translate = [menu addItemWithTitle:label action:@selector(translateFromMenu:) keyEquivalent:@""];
  translate.target = self;
  translate.enabled = !found.translation.words.empty();
  translate.representedObject = @(index);
  [menu addItem:NSMenuItem.separatorItem];
  NSMenuItem* copy = [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  copy.target = reader;
  copy.enabled = reader.selectedRange.length != 0;
  NSMenuItem* all = [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
  all.target = reader;
  [menu addItem:NSMenuItem.separatorItem];
  NSMenuItem* hover = [menu addItemWithTitle:@"Translate on Hover" action:@selector(toggleHover:) keyEquivalent:@""];
  hover.target = self;
  hover.state = [self hoverEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
  hover.enabled = dictionary_ != nullptr;
  return menu;
}

- (void)translateFromMenu:(NSMenuItem*)item {
  [self translateAtIndex:[item.representedObject unsignedIntegerValue] hover:NO];
}

- (void)toggleHover:(NSMenuItem*)item {
  (void)item;
  MmrController* controller = controller_;
  if (controller == nil) return;
  auto* tab = controller->state_->model.Current();
  if (tab == nullptr) return;
  tab->hoverTranslate = !tab->hoverTranslate;
  controller->state_->model.Remember(*tab);
  [self hide];
  [controller save];
}

@end
