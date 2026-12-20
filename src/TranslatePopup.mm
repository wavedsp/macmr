/************************************************************************
 *
 *  MacMR - Translation Popup
 *
 *  FILE:      TranslatePopup.mm
 *
 *  PURPOSE:   A borderless, non-activating panel that ignores the mouse,
 *             laid out as WinMR's: per word the headword (large, title
 *             colour) and its pinyin (accent), then the senses (text
 *             colour) joined by bullets; a muted note and "+N more" at the
 *             foot; thin rules between words, all on the theme's surface
 *             colour with an accent-tinted border.
 *
 *  Update:    2026.12 Ported from WinMR
 *
 ************************************************************************/

#import "TranslatePopup.h"

#import "AppShared.h"

#include <algorithm>
#include <vector>

namespace {

constexpr size_t kMaxSenses = 400;   // characters of senses shown per word
constexpr CGFloat kPad = 10;
constexpr CGFloat kMaxText = 440;
constexpr CGFloat kMinWidth = 140;
constexpr CGFloat kMaxWidth = 560;

struct PopupLine {
  enum class Kind { Headword, Senses, Note, Rule } kind;
  NSAttributedString* text = nil;
  NSRect box = NSZeroRect;
};

} // namespace

@interface MmrTranslateView : NSView {
@public
  std::vector<PopupLine> lines;
  macmr::core::Palette palette;
}
@end

@implementation MmrTranslateView
- (BOOL)isFlipped {
  return YES;
}
- (void)drawRect:(NSRect)dirty {
  (void)dirty;
  NSColor* border = Colour(Mix(palette.surface, palette.accent, 45));
  [Colour(palette.surface) setFill];
  NSRectFill(self.bounds);
  for (const auto& line : lines) {
    if (line.kind == PopupLine::Kind::Rule) {
      [border setFill];
      NSRectFill(NSMakeRect(line.box.origin.x, NSMidY(line.box), line.box.size.width, 1));
    } else {
      [line.text drawWithRect:line.box
                      options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine];
    }
  }
  [border setStroke];
  NSFrameRectWithWidth(self.bounds, 1);
}
@end

@interface MmrTranslatePanel : NSPanel
@end

@implementation MmrTranslatePanel
- (BOOL)canBecomeKeyWindow {
  return NO;
}
- (BOOL)canBecomeMainWindow {
  return NO;
}
@end

@implementation MmrTranslatePopup {
  MmrTranslatePanel* panel_;
  MmrTranslateView* view_;
  NSString* shownText_;
}

- (NSWindow*)window {
  return panel_;
}

- (NSString*)shownText {
  return shownText_ ?: @"";
}

- (BOOL)visible {
  return panel_ != nil && panel_.visible;
}

- (void)hide {
  if (self.visible) {
    [panel_.parentWindow removeChildWindow:panel_];
    [panel_ orderOut:nil];
  }
}

- (void)makePanel {
  if (panel_) return;
  panel_ = [[MmrTranslatePanel alloc] initWithContentRect:NSMakeRect(0, 0, kMinWidth, 40)
                                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                  backing:NSBackingStoreBuffered
                                                    defer:YES];
  panel_.releasedWhenClosed = NO;
  panel_.hidesOnDeactivate = YES;
  panel_.ignoresMouseEvents = YES;
  panel_.hasShadow = YES;
  panel_.floatingPanel = YES;
  panel_.becomesKeyOnlyIfNeeded = YES;
  panel_.level = NSPopUpMenuWindowLevel;
  panel_.animationBehavior = NSWindowAnimationBehaviorNone;
  view_ = [[MmrTranslateView alloc] initWithFrame:NSMakeRect(0, 0, kMinWidth, 40)];
  panel_.contentView = view_;
}

static NSAttributedString* Styled(NSString* text, NSFont* font, NSColor* colour) {
  return [[NSAttributedString alloc] initWithString:text
                                         attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: colour}];
}

- (void)showTranslation:(const macmr::core::Translation&)translation
                   note:(const std::u16string&)note
                   word:(NSRect)word
                palette:(const macmr::core::Palette&)palette
                 parent:(NSWindow*)parent {
  [self makePanel];
  NSFont* headFont = [NSFont fontWithName:@"PingFang SC" size:22] ?: [NSFont systemFontOfSize:22];
  NSFont* textFont = [NSFont systemFontOfSize:14];
  NSFont* smallFont = [NSFont systemFontOfSize:12];

  std::vector<PopupLine> lines;
  NSMutableArray<NSString*>* shown = [NSMutableArray array];
  for (size_t i = 0; i < translation.words.size(); ++i) {
    const auto& entry = translation.words[i];
    if (i) lines.push_back({PopupLine::Kind::Rule});
    NSMutableAttributedString* head = [Styled(NsUtf16(entry.headword), headFont, Colour(palette.title)) mutableCopy];
    if (!entry.pinyin.empty()) {
      [head appendAttributedString:Styled(@"  ", textFont, Colour(palette.accent))];
      [head appendAttributedString:Styled(NsUtf16(entry.pinyin), textFont, Colour(palette.accent))];
    }
    lines.push_back({PopupLine::Kind::Headword, head});
    [shown addObject:head.string];
    std::u16string senses;
    for (const auto& sense : entry.senses) {
      if (!senses.empty()) senses += u"  \u2022  ";
      senses += sense;
    }
    if (senses.size() > kMaxSenses) senses = senses.substr(0, kMaxSenses) + u"\u2026";
    lines.push_back({PopupLine::Kind::Senses, Styled(NsUtf16(senses), textFont, Colour(palette.foreground))});
    [shown addObject:NsUtf16(senses)];
  }
  std::u16string footer = note;
  if (translation.more) {
    if (!footer.empty()) footer += u"\n";
    footer += u"+";
    for (char c : std::to_string(translation.more)) footer += static_cast<char16_t>(c);
    footer += u" more";
  }
  if (!footer.empty()) {
    lines.push_back({PopupLine::Kind::Note, Styled(NsUtf16(footer), smallFont, Colour(palette.muted))});
    [shown addObject:NsUtf16(footer)];
  }

  // Measure, as WinMR's TranslationPopup::Measure does.
  CGFloat width = kMinWidth, y = kPad;
  for (auto& line : lines) {
    CGFloat lineWidth = 0, height = 0;
    switch (line.kind) {
    case PopupLine::Kind::Headword: {
      const NSSize size = line.text.size;
      lineWidth = std::ceil(size.width);
      height = std::ceil(size.height);
      break;
    }
    case PopupLine::Kind::Senses:
    case PopupLine::Kind::Note: {
      if (line.kind == PopupLine::Kind::Note) y += 4;
      const NSRect box = [line.text boundingRectWithSize:NSMakeSize(kMaxText, CGFLOAT_MAX)
                                                 options:NSStringDrawingUsesLineFragmentOrigin];
      lineWidth = std::ceil(box.size.width);
      height = std::ceil(box.size.height) + 2;
      break;
    }
    case PopupLine::Kind::Rule:
      height = 9;
      break;
    }
    line.box = NSMakeRect(kPad, y, lineWidth, height);
    width = std::max(width, lineWidth + 2 * kPad);
    y += height;
  }
  width = std::min(width, kMaxWidth);
  for (auto& line : lines) line.box.size.width = width - 2 * kPad;
  const NSSize size = NSMakeSize(width, y + kPad);

  view_->lines = std::move(lines);
  view_->palette = palette;
  shownText_ = [shown componentsJoinedByString:@"\n"];

  // Below the word, or above it when there is no room; always on screen.
  NSScreen* screen = parent.screen ?: NSScreen.mainScreen;
  for (NSScreen* candidate in NSScreen.screens) {
    if (NSPointInRect(NSMakePoint(NSMidX(word), NSMidY(word)), candidate.frame)) screen = candidate;
  }
  const NSRect work = screen ? screen.visibleFrame : NSMakeRect(0, 0, 10000, 10000);
  CGFloat x = std::clamp(NSMinX(word), NSMinX(work), std::max(NSMinX(work), NSMaxX(work) - size.width));
  CGFloat top = NSMinY(word) - 4; // screen coordinates grow upwards
  CGFloat bottom = top - size.height;
  if (bottom < NSMinY(work)) bottom = NSMaxY(word) + 4;
  bottom = std::clamp(bottom, NSMinY(work), std::max(NSMinY(work), NSMaxY(work) - size.height));
  [panel_ setFrame:NSMakeRect(x, bottom, size.width, size.height) display:NO];
  view_.frame = NSMakeRect(0, 0, size.width, size.height);
  view_.needsDisplay = YES;
  if (parent && panel_.parentWindow != parent) {
    [panel_.parentWindow removeChildWindow:panel_];
    [parent addChildWindow:panel_ ordered:NSWindowAbove];
  }
  [panel_ orderFront:nil];
}

@end
