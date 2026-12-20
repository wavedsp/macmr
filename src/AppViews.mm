/************************************************************************
 *
 *  MacMR - Views
 *
 *  FILE:      AppViews.mm
 *
 *  PURPOSE:   The window's custom views: the root view, tab strip and
 *             toolbar, contents sidebar, divider, reader, status line, the
 *             PDF find bar and the print view. They draw from State and
 *             hand every command to the controller.
 *
 *  Update:    2026.12 Split from MacmrApp.mm
 *
 ************************************************************************/

#include "AppShared.h"

#include "HelpWindow.h"
#include "Translator.h"

#include <algorithm>
#include <cmath>

@implementation MmrHeadingNode
- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _children = [NSMutableArray array];
    }
    return self;
}
@end

@implementation MmrRootView

- (BOOL)isFlipped
{
    return YES;
}

/*****************************************************************************
 * resizeSubviewsWithOldSize
 *
 * Every pane depends on the tab rows, the sidebar width and the status line
 * at once, which autoresizing masks cannot express, so the controller lays
 * them all out whenever the window changes size.
 *
 *****************************************************************************/
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize
{
    (void)oldSize;
    [self.controller layoutViews];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    return [self.controller dragOperationFor:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender
{
    return [self.controller dragOperationFor:sender];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    [self.controller openDragged:sender];
    return YES;
}

@end

// What the mouse is over: a tab (and whether its close box) or a toolbar
// button, so it can be lit up as in WinMDV.
struct ChromeHot {
    int tab = -1;
    bool close = false;
    int button = -1;
    bool operator==(const ChromeHot& other) const
    {
        return tab == other.tab && close == other.close && button == other.button;
    }
};

// Commands that need an open file; without one they are drawn muted and
// never lit.
bool ToolAvailable(core::ToolCommand command, const State* state)
{
    // A book is read, not edited.
    if (command == core::ToolCommand::Edit && state->model.active >= 0 &&
        state->model.tabs[static_cast<size_t>(state->model.active)].epub) {
        return false;
    }
    return state->model.active >= 0 ||
           (command != core::ToolCommand::Edit && command != core::ToolCommand::Reload &&
            command != core::ToolCommand::Print);
}

@implementation MmrChromeView {
    ChromeHot hot_;
}

- (BOOL)isFlipped
{
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent*)event
{
    (void)event;
    return YES;
}

- (BOOL)mouseDownCanMoveWindow
{
    return NO;
}

/*****************************************************************************
 * drawRect
 *
 * Ten tabs a row, all the same width, so every open file always has a tab
 * on screen; names are cut with an ellipsis and the full path is the tab's
 * tooltip. Below the strip, WinMDV's seven toolbar buttons.
 *
 *****************************************************************************/
- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    const State* state = self.state;
    const core::Palette& palette = *state->palette;
    const NSRect bounds = self.bounds;
    const size_t count = state->model.tabs.size();
    const CGFloat strip = core::StripHeight(count);
    NSFont* font = UiFont();

    Fill(bounds, palette.background);
    Fill(NSMakeRect(0, 0, NSWidth(bounds), strip), palette.sidebar);

    const auto tabs = core::LayoutTabs(count, NSWidth(bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        const bool active = static_cast<int>(i) == state->model.active;
        const bool hot = static_cast<int>(i) == hot_.tab;
        Fill(NsRect(tabs[i].tab), active ? palette.surface : hot ? Mix(palette.sidebar, palette.surface, 70)
                                                                 : palette.sidebar);
        DrawLabel(NsUtf8(state->model.tabs[i].path.filename().string()), NsRect(tabs[i].label),
                  font, Colour(active || hot ? palette.foreground : palette.muted), NSTextAlignmentLeft);
        if (active) {
            Fill(NsRect(tabs[i].underline), palette.accent);
        }
        const bool hotClose = hot && hot_.close;
        if (hotClose) {
            Fill(NsRect(tabs[i].close), Mix(palette.surface, palette.accent, 25));
        }
        DrawLabel(@"×", NsRect(tabs[i].close), font, Colour(hotClose ? palette.foreground : palette.muted),
                  NSTextAlignmentCenter);
    }
    if (count == 0) {
        DrawLabel(@"MacMR", NSMakeRect(14, 0, 166, strip), font, Colour(palette.foreground),
                  NSTextAlignmentLeft);
    }

    const auto& buttons = core::ToolButtons();
    const auto rects = core::LayoutToolbar(strip);
    for (size_t i = 0; i < buttons.size() && i < rects.size(); ++i) {
        const core::ToolCommand command = buttons[i].command;
        NSString* label = command == core::ToolCommand::Theme ? NsUtf8(palette.name)
                                                              : NsUtf8(buttons[i].label);
        const bool lit = command == core::ToolCommand::Contents && state->view.tocVisible;
        // The mouse lights a button up and underlines it in the accent
        // colour; a button that needs an open file is muted while none is.
        const bool available = ToolAvailable(command, state);
        const bool hot = available && static_cast<int>(i) == hot_.button;
        const NSRect rect = NsRect(rects[i]);
        Fill(rect, hot ? Mix(palette.surface, palette.accent, palette.dark ? 22 : 18) : palette.surface);
        if (hot) {
            Fill(NSMakeRect(NSMinX(rect), NSMaxY(rect) - 2, NSWidth(rect), 2), palette.accent);
        }
        DrawLabel(label, rect, font,
                  Colour(!available ? palette.muted : lit ? palette.accent : palette.foreground),
                  NSTextAlignmentCenter);
    }
}

- (ChromeHot)hotAt:(NSPoint)point
{
    ChromeHot hot;
    const State* state = self.state;
    const auto tabs = core::LayoutTabs(state->model.tabs.size(), NSWidth(self.bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        if (tabs[i].tab.Contains(point.x, point.y) || tabs[i].close.Contains(point.x, point.y)) {
            hot.tab = static_cast<int>(i);
            hot.close = tabs[i].close.Contains(point.x, point.y);
            return hot;
        }
    }
    const auto& buttons = core::ToolButtons();
    const auto rects = core::LayoutToolbar(core::StripHeight(state->model.tabs.size()));
    for (size_t i = 0; i < buttons.size() && i < rects.size(); ++i) {
        if (rects[i].Contains(point.x, point.y) && ToolAvailable(buttons[i].command, state)) {
            hot.button = static_cast<int>(i);
        }
    }
    return hot;
}

- (void)setHot:(ChromeHot)hot
{
    if (hot == hot_) {
        return;
    }
    hot_ = hot;
    [self setNeedsDisplay:YES];
    // A pointing hand over buttons and close boxes, as over a link.
    if (hot.button >= 0 || hot.close) {
        [[NSCursor pointingHandCursor] set];
    } else {
        [[NSCursor arrowCursor] set];
    }
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    TrackMouse(self);
}

- (void)mouseMoved:(NSEvent*)event
{
    [self setHot:[self hotAt:[self convertPoint:event.locationInWindow fromView:nil]]];
}

- (void)mouseEntered:(NSEvent*)event
{
    [self mouseMoved:event];
}

- (void)mouseExited:(NSEvent*)event
{
    (void)event;
    [self setHot:ChromeHot{}];
}

/*****************************************************************************
 * refreshToolTips
 *
 * One tooltip area per tab, rebuilt whenever the tabs or the width change.
 * The text is fetched on demand, so a tab that moves never shows a stale
 * path - WinMDV's TTN_GETDISPINFO in AppKit form.
 *
 *****************************************************************************/
- (void)refreshToolTips
{
    [self removeAllToolTips];
    const auto tabs = core::LayoutTabs(self.state->model.tabs.size(), NSWidth(self.bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        [self addToolTipRect:NsRect(tabs[i].tab)
                       owner:self
                    userData:reinterpret_cast<void*>(static_cast<uintptr_t>(i))];
    }
}

- (NSString*)view:(NSView*)view
    stringForToolTip:(NSToolTipTag)tag
               point:(NSPoint)point
            userData:(void*)data
{
    (void)view;
    (void)tag;
    (void)point;
    const auto index = static_cast<size_t>(reinterpret_cast<uintptr_t>(data));
    const auto& tabs = self.state->model.tabs;
    return index < tabs.size() ? NsUtf8(tabs[index].path.string()) : @"";
}

- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    [self refreshToolTips];
}

- (void)mouseDown:(NSEvent*)event
{
    // Taken here so the button-up below arrives; WinMDV acts on button up.
    // A Control-click is the Mac's right click, so it opens the tab menu.
    if ((event.modifierFlags & NSEventModifierFlagControl) != 0) {
        NSMenu* menu = [self menuForEvent:event];
        if (menu != nil) {
            [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        }
    }
}

// Right-clicking a tab offers commands for that file, as in WinMDV.
- (NSMenu*)menuForEvent:(NSEvent*)event
{
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    const auto tabs = core::LayoutTabs(self.state->model.tabs.size(), NSWidth(self.bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        if (tabs[i].tab.Contains(point.x, point.y)) {
            return [self.controller menuForTab:static_cast<int>(i)];
        }
    }
    return nil;
}

/*****************************************************************************
 * mouseUp
 *
 * Close boxes are tested before their tabs, as WinMDV lists them first in
 * its hit table. The rectangles are recomputed, never cached, so a click
 * always matches what was last painted for this width.
 *
 *****************************************************************************/
- (void)mouseUp:(NSEvent*)event
{
    if ((event.modifierFlags & NSEventModifierFlagControl) != 0) {
        return;
    }
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    const State* state = self.state;
    const auto tabs = core::LayoutTabs(state->model.tabs.size(), NSWidth(self.bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        if (tabs[i].close.Contains(point.x, point.y)) {
            [self.controller closeTabAt:static_cast<int>(i)];
            return;
        }
        if (tabs[i].tab.Contains(point.x, point.y)) {
            [self.controller selectTab:static_cast<int>(i)];
            return;
        }
    }
    const auto& buttons = core::ToolButtons();
    const auto rects = core::LayoutToolbar(core::StripHeight(state->model.tabs.size()));
    for (size_t i = 0; i < buttons.size() && i < rects.size(); ++i) {
        if (rects[i].Contains(point.x, point.y)) {
            [self.controller runTool:buttons[i].command];
            return;
        }
    }
}

- (void)otherMouseDown:(NSEvent*)event
{
    (void)event;
}

// A middle click closes a tab, as in WinMDV and in browsers.
- (void)otherMouseUp:(NSEvent*)event
{
    if (event.buttonNumber != 2) {
        return;
    }
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    const auto tabs = core::LayoutTabs(self.state->model.tabs.size(), NSWidth(self.bounds));
    for (size_t i = 0; i < tabs.size(); ++i) {
        if (tabs[i].tab.Contains(point.x, point.y)) {
            [self.controller closeTabAt:static_cast<int>(i)];
            return;
        }
    }
}

@end

constexpr NSRect kSidebarContentsLabel = {{14, 0}, {70, core::kContentsHeaderHeight}};
constexpr NSRect kSidebarPagesLabel = {{94, 0}, {50, core::kContentsHeaderHeight}};

@implementation MmrSidebarView

- (BOOL)isFlipped
{
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    const core::Palette& palette = *self.state->palette;
    Fill(self.bounds, palette.sidebar);
    if (!self.state->pdf) {
        DrawLabel(@"CONTENTS", NSMakeRect(14, 0, NSWidth(self.bounds) - 28, core::kContentsHeaderHeight),
                  SmallFont(), Colour(palette.muted), NSTextAlignmentLeft);
        return;
    }
    const auto choice = [&](NSString* title, NSRect rect, bool chosen, bool available) {
        DrawLabel(title, rect, SmallFont(), Colour(chosen ? palette.foreground : palette.muted), NSTextAlignmentLeft);
        if (chosen) {
            const CGFloat width = std::ceil([title sizeWithAttributes:@{NSFontAttributeName: SmallFont()}].width);
            Fill(NSMakeRect(NSMinX(rect), NSMaxY(rect) - 7, width, 2), palette.accent);
        }
        (void)available;
    };
    if (self.pdfContents) {
        choice(@"CONTENTS", kSidebarContentsLabel, !self.pdfPages, true);
        choice(@"PAGES", kSidebarPagesLabel, self.pdfPages, true);
    } else {
        choice(@"PAGES", kSidebarContentsLabel, true, true);
    }
}

- (void)mouseDown:(NSEvent*)event
{
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!self.state->pdf || !self.pdfContents) {
        return;
    }
    if (NSPointInRect(point, kSidebarContentsLabel)) {
        [self.controller showPdfPages:NO];
    } else if (NSPointInRect(point, kSidebarPagesLabel)) {
        [self.controller showPdfPages:YES];
    }
}

@end

@implementation MmrOutlineRowView

- (void)drawSelectionInRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    if (self.state == nullptr) {
        [super drawSelectionInRect:dirtyRect];
        return;
    }
    const core::Palette& palette = *self.state->palette;
    const NSRect bounds = self.bounds;
    Fill(bounds, Mix(palette.sidebar, palette.accent, palette.dark ? 22 : 14));
    Fill(NSMakeRect(NSMinX(bounds), NSMinY(bounds), 3, NSHeight(bounds)), palette.accent);
}

// Normal, not emphasized: the cell's label keeps the palette's text colour
// instead of switching to white for a dark selection.
- (NSBackgroundStyle)interiorBackgroundStyle
{
    return NSBackgroundStyleNormal;
}

- (BOOL)isEmphasized
{
    return NO;
}

@end

@implementation MmrDividerView

- (BOOL)isFlipped
{
    return YES;
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (BOOL)mouseDownCanMoveWindow
{
    return NO;
}

- (BOOL)becomeFirstResponder
{
    const BOOL accepted = [super becomeFirstResponder];
    [self setNeedsDisplay:YES];
    return accepted;
}

- (BOOL)resignFirstResponder
{
    const BOOL accepted = [super resignFirstResponder];
    [self setNeedsDisplay:YES];
    return accepted;
}

- (void)resetCursorRects
{
    [self addCursorRect:self.bounds cursor:[NSCursor resizeLeftRightCursor]];
}

- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    const core::Palette& palette = *self.state->palette;
    const bool lit = self.dragging || self.window.firstResponder == self;
    Fill(self.bounds, lit ? palette.accent : palette.surface);
}

- (void)mouseDown:(NSEvent*)event
{
    (void)event;
    self.dragging = YES;
    [self setNeedsDisplay:YES];
}

// The divider follows the pointer; its x in the content view is the new
// sidebar width, as WinMDV maps the point to the main window.
- (void)mouseDragged:(NSEvent*)event
{
    const NSPoint point = [self.superview convertPoint:event.locationInWindow fromView:nil];
    [self.controller resizeSidebar:point.x];
}

- (void)mouseUp:(NSEvent*)event
{
    (void)event;
    self.dragging = NO;
    [self setNeedsDisplay:YES];
    [self.controller sidebarResizeEnded];
}

- (void)keyDown:(NSEvent*)event
{
    NSString* keys = event.charactersIgnoringModifiers;
    const unichar key = keys.length != 0 ? [keys characterAtIndex:0] : 0;
    const int width = self.state->view.sidebarWidth;
    switch (key) {
    case NSLeftArrowFunctionKey:
        [self.controller resizeSidebar:width - 10];
        break;
    case NSRightArrowFunctionKey:
        [self.controller resizeSidebar:width + 10];
        break;
    case NSHomeFunctionKey:
        [self.controller resizeSidebar:core::kSidebarMinimum];
        break;
    case NSEndFunctionKey:
        [self.controller resizeSidebar:core::kSidebarMaximum];
        break;
    default:
        [super keyDown:event];
        return;
    }
    [self.controller sidebarResizeEnded];
}

@end

@implementation MmrReaderView {
    NSTimer* caretTimer_;
    BOOL caretOn_;
}

// AppKit does not paint an insertion point for a non-editable text view,
// even when shouldDrawInsertionPoint is overridden. Keep the reader
// read-only and paint its caret independently.
- (BOOL)shouldDrawInsertionPoint
{
    return NO;
}

// WinMR's reader menu: Translate, Copy, Select All, Translate on Hover.
- (NSMenu*)menuForEvent:(NSEvent*)event
{
    MmrController* controller = self.controller;
    MmrTranslator* translator = controller != nil ? controller->translator_ : nil;
    return translator != nil ? [translator menuForEvent:event] : [super menuForEvent:event];
}

- (void)keyDown:(NSEvent*)event
{
    NSString* characters = event.charactersIgnoringModifiers;
    const unichar key = characters.length > 0 ? [characters characterAtIndex:0] : 0;
    if (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey ||
        key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey) {
        // A non-editable NSTextView scrolls on up/down by default. Use
        // text navigation bindings instead, including modified selection.
        const BOOL vertical = key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey;
        // The bindings scroll on their own, jumping; start from where the view was.
        const NSPoint origin = self.enclosingScrollView.contentView.bounds.origin;
        if (vertical && (event.modifierFlags & NSEventModifierFlagShift) == 0) {
            // Selection movement works in a read-only text view, whereas
            // ordinary vertical movement only scrolls. Collapse the native
            // selection afterward, preserving Option/Command bindings.
            NSEvent* selectionEvent = [NSEvent keyEventWithType:NSEventTypeKeyDown
                location:event.locationInWindow modifierFlags:event.modifierFlags | NSEventModifierFlagShift
                timestamp:event.timestamp windowNumber:event.windowNumber context:nil
                characters:event.characters charactersIgnoringModifiers:characters
                isARepeat:event.isARepeat keyCode:event.keyCode];
            [self interpretKeyEvents:@[selectionEvent]];
            const NSRange selection = self.selectedRange;
            const NSUInteger at = key == NSUpArrowFunctionKey ? selection.location : NSMaxRange(selection);
            [self setSelectedRange:NSMakeRange(at, 0)];
        } else {
            [self interpretKeyEvents:@[event]];
        }
        const NSRange selection = self.selectedRange;
        const BOOL backward = key == NSUpArrowFunctionKey || key == NSLeftArrowFunctionKey;
        [self scrollLineToVisible:backward ? selection.location : NSMaxRange(selection) from:origin];
        return;
    }
    [super keyDown:event];
}

// NSTextView's scrollRangeToVisible jumps the view well past the caret once
// it leaves the viewport. Scroll only as far as needed to show the caret's
// line, so the view follows it one line at a time as on Windows and Ubuntu.
- (void)scrollLineToVisible:(NSUInteger)index from:(NSPoint)origin
{
    NSScrollView* scroll = self.enclosingScrollView;
    NSClipView* clip = scroll.contentView;
    if (clip == nil || clip.documentView != self) {
        [self scrollRangeToVisible:NSMakeRange(index, 0)];
        return;
    }
    NSLayoutManager* layout = self.layoutManager;
    [layout ensureLayoutForTextContainer:self.textContainer];
    const NSUInteger length = self.textStorage.length;
    NSRect line;
    if (length == 0 || (index >= length && layout.extraLineFragmentTextContainer == self.textContainer)) {
        line = layout.extraLineFragmentRect;
    } else {
        const NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:std::min(index, length - 1)];
        line = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
    }
    line.origin.y += self.textContainerOrigin.y;
    const NSRect visible = {origin, clip.bounds.size};
    CGFloat y = NSMinY(visible);
    if (NSMinY(line) < y) {
        y = NSMinY(line);
    } else if (NSMaxY(line) > NSMaxY(visible)) {
        // A line taller than the view (a large picture) shows from its top.
        y = NSHeight(line) > NSHeight(visible) ? NSMinY(line) : NSMaxY(line) - NSHeight(visible);
    }
    y = std::max<CGFloat>(0, std::min<CGFloat>(y, NSHeight(self.frame) - NSHeight(visible)));
    if (y != NSMinY(clip.bounds) || NSMinX(visible) != NSMinX(clip.bounds)) {
        [clip scrollToPoint:NSMakePoint(NSMinX(visible), y)];
        [scroll reflectScrolledClipView:clip];
    }
}

- (BOOL)readerCaretVisible
{
    const NSRange selection = self.selectedRange;
    return selection.location != NSNotFound && selection.location <= self.textStorage.length &&
           selection.length == 0 && self.window.isKeyWindow && self.window.firstResponder == self;
}

- (NSRect)readerCaretRect
{
    if (![self readerCaretVisible]) {
        return NSZeroRect;
    }
    NSLayoutManager* layout = self.layoutManager;
    [layout ensureLayoutForTextContainer:self.textContainer];
    const NSUInteger at = self.selectedRange.location;
    NSRect rect;
    if (self.textStorage.length == 0 ||
        (at == self.textStorage.length && layout.extraLineFragmentTextContainer == self.textContainer)) {
        rect = layout.extraLineFragmentRect;
        if (rect.size.height <= 0) {
            rect.size.height = [layout defaultLineHeightForFont:self.font ?: [NSFont systemFontOfSize:13]];
        }
    } else {
        const NSUInteger character = std::min(at, self.textStorage.length - 1);
        const NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:character];
        rect = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
        const NSUInteger count = [layout getLineFragmentInsertionPointsForCharacterAtIndex:character
            alternatePositions:NO inDisplayOrder:NO positions:NULL characterIndexes:NULL];
        std::vector<CGFloat> positions(count);
        std::vector<NSUInteger> indexes(count);
        [layout getLineFragmentInsertionPointsForCharacterAtIndex:character alternatePositions:NO
            inDisplayOrder:NO positions:positions.data() characterIndexes:indexes.data()];
        for (NSUInteger i = 0; i < count; ++i) {
            if (indexes[i] == at) {
                rect.origin.x += positions[i];
                break;
            }
        }
    }
    rect.origin.x += self.textContainerOrigin.x;
    rect.origin.y += self.textContainerOrigin.y;
    rect = NSIntegralRect(rect);
    rect.size.width = 2;
    return rect;
}

- (void)drawRect:(NSRect)dirtyRect
{
    [super drawRect:dirtyRect];
    if (caretOn_ && [self readerCaretVisible]) {
        const NSRect rect = [self readerCaretRect];
        if (NSIntersectsRect(rect, dirtyRect)) {
            [self.insertionPointColor setFill];
            NSRectFill(rect);
        }
    }
}

- (void)restartReaderCaret
{
    [caretTimer_ invalidate];
    caretTimer_ = nil;
    caretOn_ = [self readerCaretVisible];
    [self setNeedsDisplayInRect:self.visibleRect];
    if (!caretOn_) {
        return;
    }
    __weak MmrReaderView* weakSelf = self;
    caretTimer_ = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer* timer) {
        MmrReaderView* view = weakSelf;
        if (view == nil) {
            [timer invalidate];
            return;
        }
        view->caretOn_ = !view->caretOn_;
        [view setNeedsDisplayInRect:[view readerCaretRect]];
    }];
    [NSRunLoop.mainRunLoop addTimer:caretTimer_ forMode:NSRunLoopCommonModes];
}

- (void)caretWindowChanged:(NSNotification*)notification
{
    (void)notification;
    [self restartReaderCaret];
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    if (self.window != nil) {
        [center addObserver:self selector:@selector(caretWindowChanged:)
                       name:NSWindowDidBecomeKeyNotification object:self.window];
        [center addObserver:self selector:@selector(caretWindowChanged:)
                       name:NSWindowDidResignKeyNotification object:self.window];
    }
    [self restartReaderCaret];
}

- (void)dealloc
{
    [caretTimer_ invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)becomeFirstResponder
{
    const BOOL became = [super becomeFirstResponder];
    [self restartReaderCaret];
    if (became) {
        // NSWindow installs the new first responder after this returns.
        __weak MmrReaderView* weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf restartReaderCaret];
        });
    }
    return became;
}

- (BOOL)resignFirstResponder
{
    const BOOL resigned = [super resignFirstResponder];
    if (resigned) {
        [caretTimer_ invalidate];
        caretTimer_ = nil;
        caretOn_ = NO;
        [self setNeedsDisplayInRect:self.visibleRect];
    }
    return resigned;
}

- (void)setSelectedRanges:(NSArray<NSValue*>*)ranges
                 affinity:(NSSelectionAffinity)affinity
           stillSelecting:(BOOL)stillSelecting
{
    [super setSelectedRanges:ranges affinity:affinity stillSelecting:stillSelecting];
    [self restartReaderCaret];
}

- (void)updateDragTypeRegistration
{
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender
{
    return [self.controller dragOperationFor:sender];
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender
{
    return [self.controller dragOperationFor:sender];
}

- (void)draggingExited:(id<NSDraggingInfo>)sender
{
    (void)sender;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender
{
    (void)sender;
    return YES;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender
{
    [self.controller openDragged:sender];
    return YES;
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)sender
{
    (void)sender;
}

@end

@implementation MmrStatusView {
    BOOL dragging_;
    NSTimer* scaleTimer_;
    int hot_;   // 1 small A, 2 large A, 3 percentage, 0 none
}

- (BOOL)isFlipped
{
    return YES;
}

- (core::ScaleControlRects)scaleRects
{
    return core::LayoutScaleControl(NSWidth(self.bounds), 0, NSHeight(self.bounds));
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self removeAllToolTips];
    [self addToolTipRect:NsRect([self scaleRects].area) owner:self userData:NULL];
    [self addToolTipRect:[self statusRect] owner:self userData:reinterpret_cast<void*>(1)];
}

- (NSRect)statusRect
{
    return NSMakeRect(12, 0, std::max<CGFloat>(0, [self scaleRects].area.x - 16 - 12), NSHeight(self.bounds));
}

- (NSString*)view:(NSView*)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void*)data
{
    (void)view;
    (void)tag;
    (void)point;
    if (data != NULL) {
        return self.state->pdf ? @"Click to go to a page (⌥⌘G)" : nil;
    }
    if (self.state->pdf) {
        return @"Zoom of the PDF\n"
               @"⌘+ / ⌘− or ⌘ + wheel; click the percentage to fit the width";
    }
    return @"Text size of the document and contents\n"
           @"⌘+ / ⌘− or ⌘ + wheel; click the percentage for 100%";
}

- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    const core::Palette& palette = *self.state->palette;
    Fill(self.bounds, palette.sidebar);
    const core::ScaleControlRects rects = [self scaleRects];
    DrawLabel(NsUtf8(self.state->status), [self statusRect], SmallFont(),
              Colour(hot_ == 4 ? palette.accent : palette.muted), NSTextAlignmentLeft);

    const int shown = self.state->Shown();
    const CGFloat middle = std::round(NSHeight(self.bounds) / 2);
    const core::Rect& track = rects.track;
    // A fitted PDF can be outside the slider's range; the thumb stops at the end.
    const CGFloat thumb = std::round(core::ScaleX(track, std::clamp(shown, core::kMinTextScale, core::kMaxTextScale)));
    const CGFloat normal = std::round(core::ScaleX(track, 100));
    Fill(NSMakeRect(track.x, middle - 1, track.width, 2), palette.surface);
    Fill(NSMakeRect(track.x, middle - 1, thumb - track.x, 2), palette.accent);
    Fill(NSMakeRect(normal, middle + 4, 1, 4), palette.muted);
    Fill(NSMakeRect(thumb - 3, middle - 7, 6, 14), dragging_ ? palette.accent : palette.foreground);

    DrawLabel(@"A", NsRect(rects.smaller), SmallFont(), Colour(hot_ == 1 ? palette.accent : palette.muted),
              NSTextAlignmentCenter);
    DrawLabel(@"A", NsRect(rects.larger), [NSFont systemFontOfSize:15],
              Colour(hot_ == 2 ? palette.accent : palette.muted), NSTextAlignmentCenter);
    DrawLabel([NSString stringWithFormat:@"%d%%", shown], NsRect(rects.percent), SmallFont(),
              Colour(hot_ == 3 ? palette.accent : shown == 100 ? palette.muted : palette.foreground),
              NSTextAlignmentRight);
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    TrackMouse(self);
}

// The small and large "A" and the percentage turn accent under the mouse.
- (void)setHotAt:(NSPoint)point
{
    const core::ScaleControlRects rects = [self scaleRects];
    const bool pdfStatus = self.state->pdf && NSPointInRect(point, [self statusRect]);
    const int hot = rects.smaller.Contains(point.x, point.y)  ? 1
                    : rects.larger.Contains(point.x, point.y) ? 2
                    : rects.percent.Contains(point.x, point.y) ? 3
                    : pdfStatus                                ? 4
                                                               : 0;
    if (hot == hot_) {
        return;
    }
    hot_ = hot;
    [self setNeedsDisplay:YES];
    [(hot ? [NSCursor pointingHandCursor] : [NSCursor arrowCursor]) set];
}

- (void)mouseMoved:(NSEvent*)event
{
    if (!dragging_) {
        [self setHotAt:[self convertPoint:event.locationInWindow fromView:nil]];
    }
}

- (void)mouseExited:(NSEvent*)event
{
    (void)event;
    [self setHotAt:NSMakePoint(-1, -1)];
}

// The slider moves at once; the documents follow when the mouse rests or
// is released.
- (void)dragScaleTo:(CGFloat)x
{
    const int percent = core::ScaleAtX([self scaleRects].track, x);
    if (percent == self.state->Shown()) {
        return;
    }
    self.state->Shown() = percent;
    [self setNeedsDisplay:YES];
    [scaleTimer_ invalidate];
    scaleTimer_ = [NSTimer scheduledTimerWithTimeInterval:0.15
                                                   target:self
                                                 selector:@selector(scaleTimerFired:)
                                                 userInfo:nil
                                                  repeats:NO];
}

- (void)scaleTimerFired:(NSTimer*)timer
{
    (void)timer;
    scaleTimer_ = nil;
    [self.controller setTextScale:self.state->Shown()];
}

- (void)mouseDown:(NSEvent*)event
{
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    const core::ScaleControlRects rects = [self scaleRects];
    const int shown = self.state->Shown();
    // The thumb is narrow; the track takes presses a little beyond its ends.
    const core::Rect press{rects.track.x - 6, rects.track.y, rects.track.width + 12, rects.track.height};
    if (rects.smaller.Contains(point.x, point.y)) {
        [self.controller setTextScale:self.state->pdf ? core::StepPdfZoom(shown, -1) : shown - core::kTextScaleStep];
    } else if (rects.larger.Contains(point.x, point.y)) {
        [self.controller setTextScale:self.state->pdf ? core::StepPdfZoom(shown, 1) : shown + core::kTextScaleStep];
    } else if (self.state->pdf && NSPointInRect(point, [self statusRect])) {
        [self.controller goToPage:self];
    } else if (rects.percent.Contains(point.x, point.y)) {
        [self.controller actualSize:self];
    } else if (press.Contains(point.x, point.y)) {
        dragging_ = YES;
        [self setNeedsDisplay:YES];
        [self dragScaleTo:point.x];
    }
}

- (void)mouseDragged:(NSEvent*)event
{
    if (dragging_) {
        [self dragScaleTo:[self convertPoint:event.locationInWindow fromView:nil].x];
    }
}

- (void)mouseUp:(NSEvent*)event
{
    (void)event;
    if (!dragging_) {
        return;
    }
    dragging_ = NO;
    [scaleTimer_ invalidate];
    scaleTimer_ = nil;
    [self.controller setTextScale:self.state->Shown()];
    [self setNeedsDisplay:YES];
}

- (void)scrollWheel:(NSEvent*)event
{
    const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if ([self scaleRects].area.Contains(point.x, point.y)) {
        [self.controller wheelScale:event];
    } else {
        [super scrollWheel:event];
    }
}

- (void)stopTimer
{
    [scaleTimer_ invalidate];
    scaleTimer_ = nil;
}

@end

@implementation MmrPdfFindBar {
    NSTextField* result_;
    NSSegmentedControl* arrows_;
    NSButton* done_;
    NSTimer* typing_;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self == nil) {
        return nil;
    }
    _field = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    _field.delegate = self;
    _field.placeholderString = @"Find in PDF";
    _field.accessibilityLabel = @"Find in PDF";
    _field.sendsSearchStringImmediately = YES;
    _field.target = self;
    _field.action = @selector(searched:);
    result_ = [NSTextField labelWithString:@""];
    result_.font = SmallFont();
    result_.alignment = NSTextAlignmentRight;
    result_.lineBreakMode = NSLineBreakByClipping;
    NSImage* previous = [NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"Previous match"];
    NSImage* next = [NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"Next match"];
    arrows_ = [NSSegmentedControl segmentedControlWithImages:@[previous, next]
                                                trackingMode:NSSegmentSwitchTrackingMomentary
                                                      target:self
                                                      action:@selector(arrow:)];
    [arrows_ setToolTip:@"Previous match (⇧⌘G)" forSegment:0];
    [arrows_ setToolTip:@"Next match (⌘G)" forSegment:1];
    done_ = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
    done_.bezelStyle = NSBezelStyleRounded;
    done_.controlSize = NSControlSizeSmall;
    done_.font = SmallFont();
    for (NSView* view in @[_field, result_, arrows_, done_]) {
        [self addSubview:view];
    }
    self.accessibilityLabel = @"PDF find bar";
    return self;
}

- (BOOL)isFlipped
{
    return YES;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize
{
    (void)oldSize;
    const CGFloat width = NSWidth(self.bounds);
    const CGFloat middle = NSHeight(self.bounds) / 2;
    const CGFloat doneWidth = std::max<CGFloat>(56, done_.fittingSize.width);
    done_.frame = NSMakeRect(width - 10 - doneWidth, middle - 11, doneWidth, 22);
    const NSSize arrows = arrows_.fittingSize;
    arrows_.frame = NSMakeRect(NSMinX(done_.frame) - 8 - arrows.width, middle - arrows.height / 2, arrows.width,
                               arrows.height);
    result_.frame = NSMakeRect(NSMinX(arrows_.frame) - 8 - 96, middle - 8, 96, 16);
    const CGFloat fieldWidth = std::max<CGFloat>(80, std::min<CGFloat>(360, NSMinX(result_.frame) - 18));
    _field.frame = NSMakeRect(10, middle - 11, fieldWidth, 22);
}

- (void)drawRect:(NSRect)dirtyRect
{
    (void)dirtyRect;
    const core::Palette& palette = *self.state->palette;
    Fill(self.bounds, palette.sidebar);
    Fill(NSMakeRect(0, NSHeight(self.bounds) - 1, NSWidth(self.bounds), 1), palette.surface);
    result_.textColor = Colour(palette.muted);
}

- (void)setResult:(NSString*)text
{
    result_.stringValue = text ?: @"";
}

- (void)search
{
    [typing_ invalidate];
    typing_ = nil;
    [self.controller pdfFind:_field.stringValue];
}

- (void)controlTextDidChange:(NSNotification*)notification
{
    (void)notification;
    [typing_ invalidate];
    typing_ = [NSTimer scheduledTimerWithTimeInterval:0.25
                                               target:self
                                             selector:@selector(typingPaused:)
                                             userInfo:nil
                                              repeats:NO];
}

- (void)typingPaused:(NSTimer*)timer
{
    (void)timer;
    [self search];
}

// The clear button, or Return: the search catches up with the text.
- (void)searched:(id)sender
{
    (void)sender;
    if (_field.stringValue.length == 0) {
        [self search];
    }
}

- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)command
{
    (void)control;
    (void)textView;
    if (command == @selector(insertNewline:) || command == @selector(insertLineBreak:) ||
        command == @selector(insertNewlineIgnoringFieldEditor:)) {
        const bool shifted = (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) != 0;
        [typing_ invalidate];
        typing_ = nil;
        [self.controller pdfFindNext:!shifted];
        return YES;
    }
    if (command == @selector(cancelOperation:)) {
        [self done:nil];
        return YES;
    }
    return NO;
}

- (void)arrow:(NSSegmentedControl*)sender
{
    [self.controller pdfFindNext:sender.selectedSegment == 1];
}

- (void)done:(id)sender
{
    [typing_ invalidate];
    typing_ = nil;
    [self.controller closePdfFind:sender];
}

@end

@implementation MmrPrintView

- (NSAttributedString*)pageHeader
{
    return [[NSAttributedString alloc] initWithString:@""];
}

- (NSAttributedString*)pageFooter
{
    NSPrintOperation* operation = [NSPrintOperation currentOperation];
    const NSInteger page = operation != nil ? operation.currentPage : 1;
    NSMutableParagraphStyle* paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = NSTextAlignmentCenter;
    NSString* text = [NSString stringWithFormat:@"%@ — page %ld", self.footerName ?: @"", static_cast<long>(page)];
    return [[NSAttributedString alloc] initWithString:text
                                           attributes:@{
                                               NSFontAttributeName: [NSFont systemFontOfSize:8],
                                               NSForegroundColorAttributeName:
                                                   Colour(core::PaletteFor(core::Theme::AyuLight).muted),
                                               NSParagraphStyleAttributeName: paragraph,
                                           }];
}

@end
