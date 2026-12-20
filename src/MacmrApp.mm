/************************************************************************
 *
 *  MacMR - Main Application Implementation
 *
 *  FILE:      MacmrApp.mm
 *
 *  PURPOSE:   The Cocoa half of MacMR. Counterpart of the App struct in
 *             WinMDV src/main.cpp: it owns the window, the two-row tab
 *             strip, the toolbar, the contents sidebar, the reader and the
 *             status line, and turns menu, mouse and keyboard input into
 *             the same commands WinMDV has.
 *
 *             Every Objective-C symbol in the program lives in a .mm file.
 *             Rendering, the tab limit, the session and all layout
 *             arithmetic come from src/core, so this file only binds them
 *             to AppKit. The reader is a read-only NSTextView fed with the
 *             same RTF WinMDV streams into RichEdit; links are marked on
 *             the parsed text afterwards, never taken from the RTF, so a
 *             click always goes through openLink's checks. A PDF tab is
 *             shown by MmrPdfReader (PdfReader.mm, PDFKit) in the
 *             reader's place; the PDF commands are the category in
 *             AppPdf.mm, the views AppViews.mm, the shared state and
 *             helpers AppShared.h/.mm.
 *
 *  Update:    2026.11 Created for MacMDV, port of WinMDV
 *             2026.12 PDF viewing
 *
 ************************************************************************/

#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "MacmrApp.h"
#include "HelpWindow.h"
#include "Translator.h"

#include "core/MdDocument.h"
#include "core/Settings.h"
#include "core/TabModel.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "AppShared.h"

// ===== Controller =====

@implementation MmrController

- (instancetype)initWithState:(State*)state
{
    self = [super init];
    if (self != nil) {
        state_ = state;
        nodes_ = [NSMutableArray array];
        roots_ = [NSMutableArray array];
        shownHash_ = 0;
        pictures_ = [[NSCache alloc] init];
        pictures_.countLimit = 200;
        normalFrame_ = NSZeroRect;
        layoutRows_ = 0;
        lastTwips_ = 0;
    }
    return self;
}

// ===== Application =====

/*****************************************************************************
 * application:openURLs:
 *
 * The Finder, the Dock and "open -a MacMR" all arrive here; macOS keeps
 * one running copy, which is what WinMDV's mutex and WM_COPYDATA achieve
 * by hand. Files that come before the window exists wait for it, so a
 * launch with thirty files still reports the refused ones in one batch.
 *
 *****************************************************************************/
- (void)application:(NSApplication*)application openURLs:(NSArray<NSURL*>*)urls
{
    (void)application;
    std::vector<fs::path> paths;
    for (NSURL* url in urls) {
        if (url.isFileURL) {
            paths.emplace_back(url.fileSystemRepresentation);
        }
    }
    if (!launched_) {
        pending_.insert(pending_.end(), paths.begin(), paths.end());
        return;
    }
    [self revealWindow];
    [self openPaths:paths];
}

/*****************************************************************************
 * applicationDidFinishLaunching
 *
 * WinMDV's Initialize and the start of wWinMain. The saved tabs are only
 * listed here; the active one is read and rendered, the others when first
 * shown. A smoke test starts with only the files it was given.
 *
 *****************************************************************************/
- (void)applicationDidFinishLaunching:(NSNotification*)notification
{
    (void)notification;
    try {
        core::CreateDefaultSettings(state_->settingsFile);
    } catch (const std::exception& error) {
        state_->status = std::string("Cannot create settings: ") + error.what();
    }
    const core::Settings settings = core::Settings::Load(state_->settingsFile);
    state_->view = core::ReadViewState(settings);
    state_->palette = &core::PaletteFor(state_->view.theme);
    // A smoke test reads at the normal size, as it saves nothing.
    if (state_->options.smoke) {
        state_->view.textScale = 100;
    }
    state_->zoom = state_->shownScale = state_->view.textScale;
    if (!state_->options.smoke) {
        core::RestoreTabs(settings, state_->model);
    }

    NSWindow.allowsAutomaticWindowTabbing = NO;
    [self buildMenuBar];
    [self buildWindowWithSettings:settings];

    for (const auto& path : state_->options.paths) {
        [self addPath:path];
    }
    for (const auto& path : pending_) {
        [self addPath:path];
    }
    pending_.clear();
    launched_ = YES;

    [self applyTheme];
    [self layoutViews];
    if (state_->model.Current() != nullptr) {
        [self loadCurrent:NO];
    } else {
        [self welcome];
    }
    [window_ makeKeyAndOrderFront:nil];
    [window_ makeFirstResponder:reader_];
    const bool maximized = !state_->options.smoke && settings.GetInt("Maximized", 0) != 0;
    if (maximized) {
        [window_ zoom:nil];
    }
    [window_ displayIfNeeded];
    state_->startupMs =
        std::chrono::duration<double, std::milli>(Clock::now() - state_->started).count();

    checkTimer_ = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                   target:self
                                                 selector:@selector(checkFiles:)
                                                 userInfo:nil
                                                  repeats:YES];
    [self installKeyMonitor];
    // Saved tabs beyond the limit and a crowded first batch are reported
    // once the window is on screen, not over nothing.
    [self warnRefused];
    if (state_->options.smoke) {
        [self performSelector:@selector(smokeTest) withObject:nil afterDelay:0.45];
    }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender
{
    (void)sender;
    return YES;
}

- (BOOL)applicationShouldOpenUntitledFile:(NSApplication*)sender
{
    (void)sender;
    return NO;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication*)application
{
    (void)application;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification*)notification
{
    (void)notification;
    if (!closing_) {
        [self save];
    }
}

// ===== Window =====

/*****************************************************************************
 * initialFrameFrom
 *
 * WinMDV's saved rectangle, clamped as WinMDV clamps it. A rectangle on a
 * display that has since been unplugged is ignored and the window is
 * centred instead.
 *
 *****************************************************************************/
- (NSRect)initialFrameFrom:(const core::Settings&)settings
{
    NSScreen* screen = [NSScreen mainScreen] != nil ? [NSScreen mainScreen]
                                                    : [NSScreen screens].firstObject;
    const NSRect visible = screen != nil ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    const NSRect minimum = [window_ frameRectForContentRect:NSMakeRect(0, 0, window_.contentMinSize.width,
                                                                       window_.contentMinSize.height)];
    const CGFloat width = std::min<CGFloat>(1280, NSWidth(visible));
    const CGFloat height = std::min<CGFloat>(850, NSHeight(visible));
    NSRect frame = NSMakeRect(NSMidX(visible) - width / 2, NSMidY(visible) - height / 2,
                              std::max(width, NSWidth(minimum)), height);
    const auto saved = core::ReadWindowFrame(settings);
    if (saved) {
        const CGFloat savedWidth = std::clamp<CGFloat>(saved->width, 640, 5000);
        const CGFloat savedHeight = std::clamp<CGFloat>(saved->height, 420, 4000);
        const NSRect candidate = NSMakeRect(saved->left, MainScreenTop() - saved->top - savedHeight,
                                            std::max(savedWidth, NSWidth(minimum)), savedHeight);
        if (OnSomeScreen(candidate)) {
            frame = candidate;
        }
    }
    return frame;
}

/*****************************************************************************
 * buildWindowWithSettings
 *
 * The reader is assembled from an explicit TextKit 1 chain, so the layout
 * manager's glyph geometry is available for heading jumps and for mapping
 * the scroll position back to the contents entry, as WinMDV uses
 * EM_POSFROMCHAR and EM_CHARFROMPOS.
 *
 *****************************************************************************/
- (void)buildWindowWithSettings:(const core::Settings&)settings
{
    const NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                    NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    window_ = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 850)
                                          styleMask:style
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    window_.releasedWhenClosed = NO;
    window_.title = @"MacMR";
    window_.tabbingMode = NSWindowTabbingModeDisallowed;
    window_.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    const NSSize ellipsis = [@"abcde..." sizeWithAttributes:@{NSFontAttributeName: UiFont()}];
    state_->minimumTabWidth = core::MinimumTabWidth(std::ceil(ellipsis.width));
    [self updateMinimumSize];
    [window_ setFrame:[self initialFrameFrom:settings] display:NO];
    normalFrame_ = window_.frame;

    const NSRect content = [window_ contentRectForFrameRect:window_.frame];
    root_ = [[MmrRootView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(content), NSHeight(content))];
    root_.controller = self;

    chrome_ = [[MmrChromeView alloc] initWithFrame:NSZeroRect];
    chrome_.controller = self;
    chrome_.state = state_;

    sidebar_ = [[MmrSidebarView alloc] initWithFrame:NSZeroRect];
    sidebar_.state = state_;
    sidebar_.controller = self;
    sidebar_.autoresizesSubviews = NO;

    outlineScroll_ = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    outlineScroll_.hasVerticalScroller = YES;
    outlineScroll_.hasHorizontalScroller = NO;
    outlineScroll_.autohidesScrollers = YES;
    outlineScroll_.borderType = NSNoBorder;
    outline_ = [[NSOutlineView alloc] initWithFrame:NSZeroRect];
    NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Heading"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [outline_ addTableColumn:column];
    outline_.outlineTableColumn = column;
    outline_.headerView = nil;
    outline_.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    outline_.style = NSTableViewStyleFullWidth;
    outline_.rowHeight = std::round(29 * state_->zoom / 100.0);
    outline_.indentationPerLevel = std::round(14 * state_->zoom / 100.0);
    outline_.autoresizesOutlineColumn = NO;
    outline_.focusRingType = NSFocusRingTypeNone;
    outline_.allowsEmptySelection = YES;
    outline_.allowsMultipleSelection = NO;
    outline_.dataSource = self;
    outline_.delegate = self;
    outline_.menu = [self contentsMenu];
    outlineScroll_.documentView = outline_;
    [sidebar_ addSubview:outlineScroll_];

    divider_ = [[MmrDividerView alloc] initWithFrame:NSZeroRect];
    divider_.controller = self;
    divider_.state = state_;

    readerScroll_ = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    readerScroll_.hasVerticalScroller = YES;
    readerScroll_.hasHorizontalScroller = NO;
    readerScroll_.borderType = NSNoBorder;
    readerScroll_.findBarPosition = NSScrollViewFindBarPositionAboveContent;
    const NSSize area = readerScroll_.contentSize;
    storage_ = [[NSTextStorage alloc] init];
    NSLayoutManager* layout = [[NSLayoutManager alloc] init];
    [storage_ addLayoutManager:layout];
    NSTextContainer* container = [[NSTextContainer alloc] initWithSize:NSMakeSize(area.width, CGFLOAT_MAX)];
    container.widthTracksTextView = YES;
    [layout addTextContainer:container];
    reader_ = [[MmrReaderView alloc] initWithFrame:NSMakeRect(0, 0, area.width, area.height)
                                     textContainer:container];
    reader_.controller = self;
    reader_.minSize = NSMakeSize(0, 0);
    reader_.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    reader_.verticallyResizable = YES;
    reader_.horizontallyResizable = NO;
    reader_.autoresizingMask = NSViewWidthSizable;
    reader_.editable = NO;
    reader_.selectable = YES;
    reader_.richText = YES;
    reader_.importsGraphics = NO;
    reader_.allowsUndo = NO;
    reader_.usesFindBar = YES;
    reader_.incrementalSearchingEnabled = YES;
    reader_.displaysLinkToolTips = NO;
    reader_.textContainerInset = NSMakeSize(core::kReaderPaddingX, core::kReaderPaddingY);
    reader_.delegate = self;
    [reader_ updateDragTypeRegistration];
    readerScroll_.documentView = reader_;
    readerScroll_.contentView.postsBoundsChangedNotifications = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(readerScrolled:)
                                                 name:NSViewBoundsDidChangeNotification
                                               object:readerScroll_.contentView];
    translator_ = [[MmrTranslator alloc] initWithController:self reader:reader_];

    statusView_ = [[MmrStatusView alloc] initWithFrame:NSZeroRect];
    statusView_.state = state_;
    statusView_.controller = self;

    pdfReader_ = [[MmrPdfReader alloc] initWithFrame:readerScroll_.frame];
    __weak MmrController* weakSelf = self;
    pdfReader_.changed = ^{
        [weakSelf pdfChanged];
    };
    pdfReader_.scrolled = ^{
        [weakSelf followScroll];
    };
    pdfReader_.findChanged = ^{
        [weakSelf pdfFindChanged];
    };
    pdfReader_.linkClicked = ^(NSURL* url, NSInteger page) {
        [weakSelf openPdfLink:url page:page];
    };
    pdfReader_.contextMenu = ^NSMenu*(NSEvent* event) {
        return [weakSelf pdfMenuFor:event];
    };
    pdfReader_.layout = static_cast<MmrPdfLayout>(std::clamp(state_->view.pdfLayout, 0, 3));
    pdfReader_.book = state_->view.pdfBook;
    pdfReader_.showsAnnotations = state_->view.pdfAnnotations;
    passwords_ = [NSMutableDictionary dictionary];
    findBar_ = [[MmrPdfFindBar alloc] initWithFrame:NSZeroRect];
    findBar_.controller = self;
    findBar_.state = state_;
    findBar_.hidden = YES;

    [root_ addSubview:chrome_];
    [root_ addSubview:sidebar_];
    [root_ addSubview:readerScroll_];
    [root_ addSubview:pdfReader_.view];
    [root_ addSubview:findBar_];
    [root_ addSubview:statusView_];
    // Last, so the bar stays on top where it overlaps the sidebar's edge.
    [root_ addSubview:divider_];
    [root_ registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    window_.contentView = root_;
    window_.delegate = self;
}

/*****************************************************************************
 * layoutViews
 *
 * WinMDV's Layout: tab strip of one or two 38 point rows, toolbar 40, then
 * the sidebar and reader, then the status line 25. Whatever the saved
 * sidebar width, the reader keeps at least 320 points. A change of reader
 * width re-renders after a pause, since tables are laid out to it.
 *
 *****************************************************************************/
- (void)layoutViews
{
    if (root_ == nil) {
        return;
    }
    const NSRect bounds = root_.bounds;
    const CGFloat width = NSWidth(bounds);
    const CGFloat top = core::StripHeight(state_->model.tabs.size()) + core::kToolbarHeight;
    const CGFloat bottom = std::max(top, NSHeight(bounds) - core::kStatusHeight);
    // A PDF's sidebar shows its own contents or its pages.
    const bool toc = state_->view.tocVisible;
    const bool pages = state_->pdf && [self pdfShowsPages];
    const CGFloat sidebar =
        toc ? std::min<CGFloat>(state_->view.sidebarWidth, core::SidebarLimit(width)) : 0;
    const CGFloat left = sidebar + (toc ? kDividerWidth / 2 : 0);

    chrome_.frame = NSMakeRect(0, 0, width, top);
    statusView_.frame = NSMakeRect(0, bottom, width, NSHeight(bounds) - bottom);
    sidebar_.hidden = !toc;
    divider_.hidden = !toc;
    sidebar_.frame = NSMakeRect(0, top, sidebar, bottom - top);
    outlineScroll_.frame = NSMakeRect(0, core::kContentsHeaderHeight, sidebar,
                                      std::max<CGFloat>(0, bottom - top - core::kContentsHeaderHeight));
    [outline_ sizeLastColumnToFit];
    if (pages && toc && thumbnails_ == nil) {
        thumbnails_ = pdfReader_.thumbnailView;
        [sidebar_ addSubview:thumbnails_];
    }
    outlineScroll_.hidden = pages;
    thumbnails_.hidden = !pages;
    thumbnails_.frame = outlineScroll_.frame;
    sidebar_.pdfPages = pages;
    sidebar_.pdfContents = state_->pdf && pdfReader_.outline.count != 0;
    divider_.frame = NSMakeRect(sidebar - kDividerWidth / 2, top, kDividerWidth, bottom - top);
    readerScroll_.frame = NSMakeRect(left, top, std::max<CGFloat>(0, width - left), bottom - top);
    const CGFloat find = state_->pdf && findBarShown_ ? kFindBarHeight : 0;
    findBar_.hidden = find == 0;
    findBar_.frame = NSMakeRect(left, top, NSWidth(readerScroll_.frame), find);
    [pdfReader_ setFrame:NSMakeRect(left, top + find, NSWidth(readerScroll_.frame),
                                    std::max<CGFloat>(0, bottom - top - find))];
    [window_ invalidateCursorRectsForView:divider_];
    layoutRows_ = state_->model.Rows();

    const int twips = core::TextWidthTwips(readerScroll_.contentSize.width);
    const bool widthChanged = twips != lastTwips_;
    lastTwips_ = twips;
    if (widthChanged && launched_ && !state_->pdf && state_->model.Current() != nullptr) {
        [self scheduleReflow:0.25];
    }
    [self redrawChrome];
}

- (void)redrawChrome
{
    [findBar_ setNeedsDisplay:YES];
    [chrome_ setNeedsDisplay:YES];
    [sidebar_ setNeedsDisplay:YES];
    [divider_ setNeedsDisplay:YES];
    [statusView_ setNeedsDisplay:YES];
}

- (void)updateMinimumSize
{
    window_.contentMinSize = NSMakeSize(
        core::MinimumClientWidth(state_->model.tabs.size(), state_->minimumTabWidth),
        core::kMinimumHeight);
}

- (bool)isFullScreen
{
    return (window_.styleMask & NSWindowStyleMaskFullScreen) != 0;
}

/*****************************************************************************
 * ensureMinimumWidth
 *
 * Opening more tabs raises the minimum; a window that is now too narrow is
 * widened rather than the names squeezed. AppKit applies contentMinSize to
 * the user's resizing only, so this does it for the tab that was added. A
 * zoomed or full screen window keeps its size, and a display narrower than
 * the minimum still wins.
 *
 *****************************************************************************/
- (void)ensureMinimumWidth
{
    if (window_ == nil || window_.miniaturized || window_.zoomed || [self isFullScreen]) {
        return;
    }
    const NSRect frame = window_.frame;
    const NSRect content = [window_ contentRectForFrameRect:frame];
    const CGFloat needed = window_.contentMinSize.width;
    if (NSWidth(content) >= needed) {
        return;
    }
    NSScreen* screen = window_.screen != nil ? window_.screen : [NSScreen mainScreen];
    const NSRect visible = screen != nil ? screen.visibleFrame : frame;
    const CGFloat width = std::min(needed + NSWidth(frame) - NSWidth(content), NSWidth(visible));
    const CGFloat left = std::max(NSMinX(visible), std::min(NSMinX(frame), NSMaxX(visible) - width));
    [window_ setFrame:NSMakeRect(left, NSMinY(frame), width, NSHeight(frame)) display:YES];
    normalFrame_ = window_.frame;
}

/*****************************************************************************
 * syncTabRows
 *
 * A tab added or closed can change the number of rows and the minimum
 * width; both are settled before the document is shown.
 *
 *****************************************************************************/
- (void)syncTabRows
{
    [self updateMinimumSize];
    [self ensureMinimumWidth];
    if (state_->model.Rows() != layoutRows_) {
        [self layoutViews];
    }
    [chrome_ refreshToolTips];
    [self redrawChrome];
}

- (void)revealWindow
{
    if (window_.miniaturized) {
        [window_ deminiaturize:nil];
    }
    [window_ makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

/*****************************************************************************
 * applyTheme
 *
 * Window chrome colours for the palette. The RTF carries its own colour
 * table, so the documents are re-rendered by the caller. The appearance is
 * set too, so scrollers, the find bar and the outline's disclosure arrows
 * match the page.
 *
 *****************************************************************************/
- (void)applyTheme
{
    const core::Palette& palette = *state_->palette;
    NSAppearance* appearance =
        [NSAppearance appearanceNamed:palette.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    window_.appearance = appearance;
    window_.backgroundColor = Colour(palette.background);
    [pdfReader_ setBackgroundColour:Colour(palette.background)];
    [pdfReader_ setThumbnailBackgroundColour:Colour(palette.sidebar)];
    pdfReader_.darkBackground = Colour(palette.background);
    pdfReader_.darkPages = palette.dark && state_->view.pdfDarkPages;
    reader_.backgroundColor = Colour(palette.background);
    reader_.insertionPointColor = Colour(palette.foreground);
    reader_.drawsBackground = YES;
    readerScroll_.backgroundColor = Colour(palette.background);
    reader_.linkTextAttributes = @{
        NSForegroundColorAttributeName: Colour(palette.accent),
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
        NSCursorAttributeName: [NSCursor pointingHandCursor],
    };
    outline_.backgroundColor = Colour(palette.sidebar);
    outlineScroll_.backgroundColor = Colour(palette.sidebar);
    NSColor* foreground = Colour(palette.foreground);
    [outline_ enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* rowView, NSInteger row) {
        (void)row;
        NSTableCellView* cell = [rowView viewAtColumn:0];
        cell.textField.textColor = foreground;
        rowView.needsDisplay = YES;
    }];
    [self redrawChrome];
}

- (void)setTheme:(core::Theme)theme
{
    if (theme == state_->view.theme) {
        return;
    }
    [self captureScroll];
    state_->view.theme = theme;
    state_->palette = &core::PaletteFor(theme);
    [self applyTheme];
    if (state_->model.Current() != nullptr) {
        [self loadCurrent:NO];
    } else {
        [self welcome];
    }
    [self save];
}

// ===== Documents =====

- (core::RenderOptions)renderOptions
{
    core::RenderOptions options;
    options.widthTwips = core::TextWidthTwips(readerScroll_.contentSize.width);
    options.theme = state_->view.theme;
    options.zoomPercent = state_->zoom;
    return options;
}

- (void)showPlainText:(NSString*)text
{
    NSDictionary* attributes = @{
        NSFontAttributeName: [NSFont systemFontOfSize:kUiFontSize * state_->zoom / 100.0],
        NSForegroundColorAttributeName: Colour(state_->palette->foreground),
    };
    NSAttributedString* plain = [[NSAttributedString alloc] initWithString:text attributes:attributes];
    [storage_ setAttributedString:plain];
    showingDocument_ = NO;
    shownPath_.clear();
    shownHash_ = 0;
    [reader_ setSelectedRange:NSMakeRange(0, 0)];
    [self scrollReaderTo:0];
}

- (void)clearOutline
{
    pdfOutline_ = NO;
    rebuilding_ = YES;
    [nodes_ removeAllObjects];
    [roots_ removeAllObjects];
    [outline_ reloadData];
    rebuilding_ = NO;
}

/*****************************************************************************
 * welcome
 *
 * The page shown with no tabs open, WinMDV's Welcome.
 *
 *****************************************************************************/
- (void)welcome
{
    [self syncTabRows];
    window_.title = @"MacMR";
    window_.representedURL = nil;
    [self setPdfShown:false];
    [self showPlainText:WelcomeText()];
    [self clearOutline];
    state_->status = "Read-only  |  " + std::string(state_->palette->name) + "  |  ⌘O to open";
    [self redrawChrome];
}

/*****************************************************************************
 * loadCurrent
 *
 * WinMDV's LoadCurrent. `reload` re-reads the file even when its stamp is
 * unchanged. A file that cannot be read keeps showing its last good copy
 * with the error in the status line; one never read shows the error.
 *
 *****************************************************************************/
- (void)loadCurrent:(BOOL)reload
{
    [self syncTabRows];
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr) {
        [self welcome];
        return;
    }
    NSString* path = NsUtf8(tab->path.string());
    window_.title = NsUtf8(tab->path.filename().string());
    window_.representedURL = [NSURL fileURLWithPath:path];
    if (tab->pdf) {
        [self showPdf:*tab reload:reload];
        return;
    }
    [self setPdfShown:false];
    try {
        core::Refresh(*tab, reload, [self renderOptions], BookFontCheck());
        [self showDocument:*tab];
        [self rebuildOutline];
        state_->status = core::DocumentStatus(*tab);
    } catch (const std::exception& error) {
        state_->status = std::string(error.what()) + "  " + tab->path.string();
        [self showStale:*tab];
    }
    [self followScroll];
    [self redrawChrome];
}

// After a failed read: the last good copy if there is one, otherwise the
// error itself on the page.
- (void)showStale:(core::Tab&)tab
{
    if (tab.loaded) {
        try {
            [self showDocument:tab];
            [self rebuildOutline];
            return;
        } catch (const std::exception&) {
            // Fall through to the message below.
        }
    }
    [self showPlainText:NsUtf8(state_->status)];
    [self clearOutline];
}

/*****************************************************************************
 * showDocument
 *
 * WinMDV's StreamDocument. The RTF is parsed by AppKit, then the heading
 * and link positions are found in the text AppKit actually built, so a
 * difference in how it counts table cells or line breaks cannot misplace a
 * jump. Links are attached here from the document's list, never from RTF
 * fields, and each carries only its index: the click handler looks the
 * target up and checks it. Re-showing identical RTF keeps the view as is.
 *
 *****************************************************************************/
- (void)showDocument:(core::Tab&)tab
{
    const std::size_t hash = std::hash<std::string>{}(tab.document.rtf);
    const bool same = showingDocument_ && shownPath_ == tab.path && shownHash_ == hash;
    if (!same) {
        NSData* data = [NSData dataWithBytes:tab.document.rtf.data() length:tab.document.rtf.size()];
        NSAttributedString* parsed = [[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL];
        if (parsed == nil) {
            throw std::runtime_error("Native Markdown rendering failed.");
        }
        [storage_ beginEditing];
        [storage_ setAttributedString:parsed];
        [storage_ removeAttribute:NSLinkAttributeName range:NSMakeRange(0, storage_.length)];
        [storage_ endEditing];
    }

    core::LocatePositions(tab.document, U16(storage_.string));
    if (same) {
        // Nothing to parse again, but a new reader width can change the
        // size a picture is allowed.
        if ([self placePictures:tab]) {
            [reader_.layoutManager ensureLayoutForTextContainer:reader_.textContainer];
            [reader_ sizeToFit];
        }
        return;
    }

    const NSUInteger length = storage_.length;
    [storage_ beginEditing];
    for (size_t i = 0; i < tab.document.links.size(); ++i) {
        const core::Link& link = tab.document.links[i];
        // A picture's link is followed through textView:clickedOnCell:, so
        // it is not underlined or tinted like text.
        const bool picture = link.label == u"\ufffc";
        const bool placed = link.start >= 0 && link.end > link.start &&
                            static_cast<NSUInteger>(link.end) <= length;
        if (placed && !picture) {
            [storage_ addAttribute:NSLinkAttributeName
                             value:@(static_cast<NSInteger>(i))
                             range:NSMakeRange(static_cast<NSUInteger>(link.start),
                                               static_cast<NSUInteger>(link.end - link.start))];
        }
    }
    [storage_ endEditing];
    [self placePictures:tab];
    if (tab.document.hasTables) {
        FitTables(storage_, [self readerTextWidth]);
    }
    BoxCodeBlocks(storage_, tab.document, state_->zoom / 100.0);

    showingDocument_ = YES;
    shownPath_ = tab.path;
    shownHash_ = hash;
    [reader_ setSelectedRange:NSMakeRange(0, 0)];
    [reader_.layoutManager ensureLayoutForTextContainer:reader_.textContainer];
    [reader_ sizeToFit];
    const CGFloat reached = [self scrollReaderTo:tab.scroll];
    tab.clamped = reached + 0.5 < tab.scroll;
    tab.clampedAt = reached;
}

// ===== Pictures =====

/*****************************************************************************
 * pictureAt
 *
 * The decoded picture, from the cache when the file's size and time still
 * match. nil when it cannot be read or is not a picture after all.
 *
 *****************************************************************************/
- (NSImage*)pictureAt:(const fs::path&)path
{
    std::error_code error;
    const auto size = fs::file_size(path, error);
    if (error) {
        return nil;
    }
    const auto time = fs::last_write_time(path, error);
    if (error) {
        return nil;
    }
    NSString* file = NsUtf8(path.string());
    NSString* key = [NSString stringWithFormat:@"%@|%llu|%lld", file, static_cast<unsigned long long>(size),
                                               static_cast<long long>(time.time_since_epoch().count())];
    NSImage* image = [pictures_ objectForKey:key];
    if (image == nil) {
        image = [[NSImage alloc] initWithContentsOfFile:file];
        if (image == nil || !image.valid || PixelSize(image).width < 1) {
            return nil;
        }
        [pictures_ setObject:image forKey:key];
    }
    return image;
}

/*****************************************************************************
 * attachPictures:path:book:to:width:zoom:
 *
 * Gives each picture's U+FFFC an NSTextAttachment, sized as WinMDV sizes
 * it: its pixels times the zoom, shrunk (keeping its shape) to the text
 * width left after list and quote indents, or to its share of a table.
 * Returns YES when anything was added or resized.
 *
 *****************************************************************************/
- (BOOL)attachPictures:(const core::Document&)document
                  path:(const fs::path&)path
                  book:(const core::epub::Book*)book
                    to:(NSTextStorage*)storage
                 width:(CGFloat)width
                  zoom:(CGFloat)zoom
{
    BOOL changed = NO;
    NSString* text = storage.string;
    const NSUInteger length = text.length;
    [storage beginEditing];
    for (const core::Picture& picture : document.pictures) {
        if (picture.position < 0 || static_cast<NSUInteger>(picture.position) >= length) {
            continue;
        }
        const NSUInteger at = static_cast<NSUInteger>(picture.position);
        if ([text characterAtIndex:at] != 0xfffc) {
            continue;
        }
        NSImage* image = [self pictureFor:picture.target path:path book:book];
        if (image == nil) {
            continue;
        }
        // The renderer's indents are twips at 100 %.
        const CGFloat indent = (picture.listDepth * 320.0 + picture.quoteDepth * 280.0) * zoom / 20.0;
        CGFloat room = picture.columns ? width / picture.columns - 12 : width - indent;
        room = std::max<CGFloat>(16, room);
        const NSSize pixels = PixelSize(image);
        CGFloat w = pixels.width * zoom;
        CGFloat h = pixels.height * zoom;
        if (picture.emWidth > 0 || picture.emHeight > 0) {
            // A book's picture sized in ems: emPoints is the text size at
            // the zoom; a side of 0 keeps the picture's shape.
            const CGFloat ew = picture.emWidth * picture.emPoints;
            const CGFloat eh = picture.emHeight * picture.emPoints;
            w = ew > 0 ? ew : eh * pixels.width / std::max<CGFloat>(1, pixels.height);
            h = eh > 0 ? eh : ew * pixels.height / std::max<CGFloat>(1, pixels.width);
        }
        if (w > room) {
            h = h * room / w;
            w = room;
        }
        const NSRect bounds = NSMakeRect(0, 0, std::max<CGFloat>(1, std::round(w)), std::max<CGFloat>(1, std::round(h)));
        id current = [storage attribute:NSAttachmentAttributeName atIndex:at effectiveRange:NULL];
        if ([current isKindOfClass:[NSTextAttachment class]] &&
            static_cast<NSTextAttachment*>(current).image == image &&
            NSEqualRects(static_cast<NSTextAttachment*>(current).bounds, bounds)) {
            continue;
        }
        NSTextAttachment* attachment = [[NSTextAttachment alloc] init];
        attachment.image = image;
        attachment.bounds = bounds;
        [storage addAttribute:NSAttachmentAttributeName value:attachment range:NSMakeRange(at, 1)];
        changed = YES;
    }
    [storage endEditing];
    return changed;
}

- (BOOL)placePictures:(core::Tab&)tab
{
    if (tab.document.pictures.empty()) {
        return NO;
    }
    return [self attachPictures:tab.document path:tab.path book:tab.book.get() to:storage_ width:[self readerTextWidth]
                           zoom:state_->zoom / 100.0];
}

// The width the reader's text is laid out in.
- (CGFloat)readerTextWidth
{
    const CGFloat padding = reader_.textContainer.lineFragmentPadding;
    return readerScroll_.contentSize.width - 2 * core::kReaderPaddingX - 2 * padding;
}

/*****************************************************************************
 * scrollReaderTo
 *
 * Scrolls to `y` points from the top, as far as the document allows, and
 * returns where the view ended up.
 *
 *****************************************************************************/
- (CGFloat)scrollReaderTo:(CGFloat)y
{
    NSClipView* clip = readerScroll_.contentView;
    const CGFloat limit = std::max<CGFloat>(0, NSHeight(reader_.frame) - NSHeight(clip.bounds));
    const CGFloat target = std::clamp<CGFloat>(y, 0, limit);
    [clip scrollToPoint:NSMakePoint(0, target)];
    [readerScroll_ reflectScrolledClipView:clip];
    return target;
}

/*****************************************************************************
 * captureScroll
 *
 * Remembers the reading position and the folded entries of the shown tab
 * before anything replaces it. While a shortened file holds the view
 * parked, the wanted position is kept instead of the parked one.
 *
 *****************************************************************************/
- (void)captureScroll
{
    core::Tab* tab = state_->model.Current();
    if (tab != nullptr && tab->pdf) {
        // A PDF tab keeps its page.
        if (state_->pdf && shownPdf_ == tab->path) {
            tab->scroll = static_cast<double>(pdfReader_.pageIndex);
        }
        return;
    }
    if (tab == nullptr || !showingDocument_ || shownPath_ != tab->path) {
        return;
    }
    const CGFloat y = NSMinY(readerScroll_.contentView.bounds);
    const bool parked = tab->clamped && std::fabs(y - tab->clampedAt) < 0.5;
    if (!parked) {
        tab->scroll = y;
        tab->clamped = false;
    }
    std::set<std::u16string> collapsed;
    for (MmrHeadingNode* node in nodes_) {
        const bool folded = node.children.count != 0 && ![outline_ isItemExpanded:node];
        const auto index = static_cast<size_t>(node.index);
        if (folded && index < tab->document.headings.size()) {
            collapsed.insert(tab->document.headings[index].slug);
        }
    }
    tab->collapsed = std::move(collapsed);
}

// ===== Contents =====

/*****************************************************************************
 * rebuildOutline
 *
 * WinMDV's tree: the first 2000 headings nested by level, all expanded
 * except those the user folded, which are folded again by slug.
 *
 *****************************************************************************/
- (void)rebuildOutline
{
    core::Tab* tab = state_->model.Current();
    pdfOutline_ = NO;
    rebuilding_ = YES;
    [nodes_ removeAllObjects];
    [roots_ removeAllObjects];
    if (tab != nullptr) {
        const auto parents = core::OutlineParents(tab->document);
        for (size_t i = 0; i < parents.size(); ++i) {
            MmrHeadingNode* node = [[MmrHeadingNode alloc] init];
            node.index = static_cast<NSInteger>(i);
            const long parent = parents[i];
            if (parent >= 0 && static_cast<size_t>(parent) < i) {
                MmrHeadingNode* owner = nodes_[static_cast<NSUInteger>(parent)];
                node.parent = owner;
                [owner.children addObject:node];
            } else {
                [roots_ addObject:node];
            }
            [nodes_ addObject:node];
        }
    }
    [outline_ reloadData];
    [outline_ expandItem:nil expandChildren:YES];
    if (tab != nullptr) {
        // Innermost first, so folding a parent does not hide a child that
        // still has to be folded.
        for (NSInteger i = static_cast<NSInteger>(nodes_.count) - 1; i >= 0; --i) {
            MmrHeadingNode* node = nodes_[static_cast<NSUInteger>(i)];
            const auto& slug = tab->document.headings[static_cast<size_t>(node.index)].slug;
            if (node.children.count != 0 && tab->collapsed.count(slug) != 0) {
                [outline_ collapseItem:node];
            }
        }
    }
    [outline_ deselectAll:nil];
    rebuilding_ = NO;
}

/*****************************************************************************
 * followScroll
 *
 * Selects the contents entry of the section at the top of the page, or the
 * nearest visible ancestor when that entry is folded away, as WinMDV's
 * FollowScroll does on every scroll.
 *
 *****************************************************************************/
- (void)followScroll
{
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr || nodes_.count == 0) {
        return;
    }
    size_t heading = 0;
    if (pdfOutline_) {
        const NSInteger entry = state_->pdf ? [pdfReader_ currentOutlineEntry] : -1;
        if (entry < 0) {
            return;
        }
        heading = static_cast<size_t>(entry);
    } else {
        if (!showingDocument_) {
            return;
        }
        const NSRect visible = reader_.visibleRect;
        const NSPoint probe = NSMakePoint(NSMinX(visible) + 30, NSMinY(visible) + 25);
        const NSUInteger character = [reader_ characterIndexForInsertionAtPoint:probe];
        heading = core::HeadingAt(tab->document, static_cast<long>(character));
    }
    if (heading >= nodes_.count) {
        return;
    }
    MmrHeadingNode* node = nodes_[heading];
    MmrHeadingNode* shown = node;
    for (MmrHeadingNode* up = node.parent; up != nil; up = up.parent) {
        if (![outline_ isItemExpanded:up]) {
            shown = up;
        }
    }
    const NSInteger row = [outline_ rowForItem:shown];
    if (row < 0 || row == outline_.selectedRow) {
        return;
    }
    synchronizing_ = YES;
    [outline_ selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(row)]
          byExtendingSelection:NO];
    [outline_ scrollRowToVisible:row];
    synchronizing_ = NO;
}

- (void)readerScrolled:(NSNotification*)notification
{
    (void)notification;
    [self followScroll];
}

/*****************************************************************************
 * revealPosition / jumpToHeading
 *
 * Puts the character at `position` near the top of the page, 24 points of
 * the previous text still showing, as WinMDV's RevealPosition does.
 *
 *****************************************************************************/
- (void)revealPosition:(long)position
{
    const NSUInteger length = storage_.length;
    if (length == 0) {
        return;
    }
    const NSUInteger character = std::min<NSUInteger>(static_cast<NSUInteger>(std::max(0L, position)),
                                                      length - 1);
    NSLayoutManager* layout = reader_.layoutManager;
    const NSRange glyphs = [layout glyphRangeForCharacterRange:NSMakeRange(character, 1)
                                          actualCharacterRange:NULL];
    const NSRect box = [layout boundingRectForGlyphRange:glyphs inTextContainer:reader_.textContainer];
    [self scrollReaderTo:NSMinY(box) + reader_.textContainerOrigin.y - 24];
}

- (void)jumpToHeading:(size_t)index
{
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr || index >= tab->document.headings.size()) {
        return;
    }
    const long position = tab->document.headings[index].position;
    [window_ makeFirstResponder:reader_];
    [reader_ setSelectedRange:NSMakeRange(static_cast<NSUInteger>(std::max(0L, position)), 0)];
    [self revealPosition:position];
}

// ===== Outline data source and delegate =====

- (NSInteger)outlineView:(NSOutlineView*)outlineView numberOfChildrenOfItem:(id)item
{
    (void)outlineView;
    MmrHeadingNode* node = item;
    return static_cast<NSInteger>(node != nil ? node.children.count : roots_.count);
}

- (id)outlineView:(NSOutlineView*)outlineView child:(NSInteger)index ofItem:(id)item
{
    (void)outlineView;
    MmrHeadingNode* node = item;
    NSMutableArray<MmrHeadingNode*>* list = node != nil ? node.children : roots_;
    return list[static_cast<NSUInteger>(index)];
}

- (BOOL)outlineView:(NSOutlineView*)outlineView isItemExpandable:(id)item
{
    (void)outlineView;
    MmrHeadingNode* node = item;
    return node.children.count != 0;
}

/*****************************************************************************
 * viewForTableColumn
 *
 * One label per heading, cut with an ellipsis; the full title is the
 * tooltip, as in WinMDV's tree.
 *
 *****************************************************************************/
- (NSView*)outlineView:(NSOutlineView*)outlineView
    viewForTableColumn:(NSTableColumn*)tableColumn
                  item:(id)item
{
    (void)tableColumn;
    NSTableCellView* cell = [outlineView makeViewWithIdentifier:@"Heading" owner:self];
    if (cell == nil) {
        cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = @"Heading";
        NSTextField* label = [NSTextField labelWithString:@""];
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                        forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:label];
        cell.textField = label;
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-6],
            [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    MmrHeadingNode* node = item;
    const core::Tab* tab = state_->model.Current();
    NSString* title = @"";
    if (pdfOutline_) {
        NSArray<MmrPdfOutlineEntry*>* entries = pdfReader_.outline;
        if (static_cast<NSUInteger>(node.index) < entries.count) {
            title = entries[static_cast<NSUInteger>(node.index)].title;
        }
    } else if (tab != nullptr && static_cast<size_t>(node.index) < tab->document.headings.size()) {
        title = NsUtf16(tab->document.headings[static_cast<size_t>(node.index)].title);
    }
    cell.textField.stringValue = title;
    cell.textField.font = [NSFont systemFontOfSize:kUiFontSize * state_->zoom / 100.0];
    cell.textField.textColor = Colour(state_->palette->foreground);
    cell.toolTip = title;
    return cell;
}

- (NSTableRowView*)outlineView:(NSOutlineView*)outlineView rowViewForItem:(id)item
{
    (void)item;
    MmrOutlineRowView* row = [outlineView makeViewWithIdentifier:@"HeadingRow" owner:self];
    if (row == nil) {
        row = [[MmrOutlineRowView alloc] initWithFrame:NSZeroRect];
        row.identifier = @"HeadingRow";
    }
    row.state = state_;
    return row;
}

- (void)outlineViewSelectionDidChange:(NSNotification*)notification
{
    (void)notification;
    if (rebuilding_ || synchronizing_) {
        return;
    }
    const NSInteger row = outline_.selectedRow;
    MmrHeadingNode* node = row >= 0 ? [outline_ itemAtRow:row] : nil;
    if (node != nil && pdfOutline_) {
        [pdfReader_ goToOutlineEntry:node.index];
    } else if (node != nil) {
        [self jumpToHeading:static_cast<size_t>(node.index)];
    }
}

// Folds are remembered as the user makes them, so they survive a reload
// even when no scroll capture happens in between.
- (void)noteFold:(NSNotification*)notification folded:(bool)folded
{
    core::Tab* tab = state_->model.Current();
    MmrHeadingNode* node = notification.userInfo[@"NSObject"];
    if (rebuilding_ || tab == nullptr || node == nil) {
        return;
    }
    if (pdfOutline_) {
        // Folding drops the "+" entry and adds the plain one; unfolding the reverse.
        tab->collapsed.erase(PdfFoldKey(node.index, folded));
        tab->collapsed.insert(PdfFoldKey(node.index, !folded));
        return;
    }
    const auto index = static_cast<size_t>(node.index);
    if (index >= tab->document.headings.size()) {
        return;
    }
    const auto& slug = tab->document.headings[index].slug;
    if (folded) {
        tab->collapsed.insert(slug);
    } else {
        tab->collapsed.erase(slug);
    }
}

- (void)outlineViewItemDidExpand:(NSNotification*)notification
{
    [self noteFold:notification folded:false];
}

- (void)outlineViewItemDidCollapse:(NSNotification*)notification
{
    [self noteFold:notification folded:true];
}

// ===== Links =====

/*****************************************************************************
 * textView:clickedOnLink:atIndex:
 *
 * The link value is the index set by showDocument. The link is followed
 * after the click has finished, because following it may replace the very
 * text the click is being delivered to.
 *
 *****************************************************************************/
- (BOOL)textView:(NSTextView*)textView clickedOnLink:(id)link atIndex:(NSUInteger)charIndex
{
    (void)textView;
    (void)charIndex;
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || ![link isKindOfClass:[NSNumber class]]) {
        return YES;
    }
    const NSInteger index = [static_cast<NSNumber*>(link) integerValue];
    if (index < 0 || static_cast<size_t>(index) >= tab->document.links.size()) {
        return YES;
    }
    const std::u16string target = tab->document.links[static_cast<size_t>(index)].target;
    __weak MmrController* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf openLink:target];
    });
    return YES;
}

// A click on an inline picture opens the picture, as its link would.
- (void)textView:(NSTextView*)textView
    clickedOnCell:(id<NSTextAttachmentCell>)cell
           inRect:(NSRect)cellFrame
          atIndex:(NSUInteger)charIndex
{
    (void)textView;
    (void)cell;
    (void)cellFrame;
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || !showingDocument_) {
        return;
    }
    for (const core::Picture& picture : tab->document.pictures) {
        if (picture.position >= 0 && static_cast<NSUInteger>(picture.position) == charIndex) {
            const std::u16string target = picture.target;
            __weak MmrController* weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf openLink:target];
            });
            return;
        }
    }
}

/*****************************************************************************
 * openLink
 *
 * WinMDV's OpenLink: "#slug" scrolls this document, web and mail links go
 * to the browser, a relative .md opens in a tab (then follows its own
 * #fragment), a picture opens in the default viewer, the rest is ignored.
 *
 *****************************************************************************/
- (void)openLink:(const std::u16string&)target
{
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr) {
        return;
    }
    const core::LinkAction action = core::ClassifyLink(target, tab->path);
    switch (action.kind) {
    case core::LinkKind::Anchor: {
        if ([self jumpToBookLink:target]) {
            break;
        }
        const long heading = core::FindHeading(tab->document, action.anchor);
        if (heading >= 0) {
            [self jumpToHeading:static_cast<size_t>(heading)];
        }
        break;
    }
    case core::LinkKind::Web: {
        NSString* text = NsUtf8(action.url);
        NSURL* url = [NSURL URLWithString:text];
        if (url == nil) {
            NSMutableCharacterSet* allowed = [[NSCharacterSet URLFragmentAllowedCharacterSet] mutableCopy];
            [allowed addCharactersInString:@"#%"];
            NSString* escaped = [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
            url = escaped != nil ? [NSURL URLWithString:escaped] : nil;
        }
        if (url != nil) {
            [[NSWorkspace sharedWorkspace] openURL:url];
        }
        break;
    }
    case core::LinkKind::Image:
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:NsUtf8(action.path.string())]];
        break;
    case core::LinkKind::Markdown:
        [self openMarkdownLink:action];
        break;
    case core::LinkKind::Ignore:
        break;
    }
}

- (void)openMarkdownLink:(const core::LinkAction&)action
{
    [self captureScroll];
    const core::AddOutcome outcome = [self addPath:action.path];
    const bool opened = outcome == core::AddOutcome::Added || outcome == core::AddOutcome::Selected;
    if (opened) {
        [self loadCurrent:NO];
    } else {
        [self redrawChrome];
    }
    [self save];
    [self warnRefused];
    if (opened && !action.fragment.empty()) {
        [self openLink:action.fragment];
    }
}

// ===== Opening files =====

- (core::AddOutcome)addPath:(const fs::path&)path
{
    const core::AddOutcome outcome = state_->model.Add(path);
    if (outcome == core::AddOutcome::NotFound) {
        state_->status = "File not found: " + path.string();
    }
    return outcome;
}

/*****************************************************************************
 * openPaths
 *
 * WinMDV's OpenIncoming: every file is offered to the model; those past
 * the limit are collected and reported together, never dropped silently.
 *
 *****************************************************************************/
- (void)openPaths:(const std::vector<fs::path>&)paths
{
    if (paths.empty()) {
        return;
    }
    [self captureScroll];
    for (const auto& path : paths) {
        [self addPath:path];
    }
    if (state_->model.Current() != nullptr) {
        [self loadCurrent:NO];
    } else {
        [self welcome];
    }
    [self save];
    [self warnRefused];
}

/*****************************************************************************
 * warnRefused
 *
 * WinMDV's WarnRefused. The alert is shown after the current event, so a
 * drop or an open-documents event completes first and the window is in
 * front when the message appears.
 *
 *****************************************************************************/
- (void)warnRefused
{
    const std::vector<fs::path> refused = state_->model.TakeRefused();
    if (refused.empty()) {
        return;
    }
    state_->status = core::RefusedStatus(refused.size());
    [self redrawChrome];
    if (state_->options.smoke) {
        return;
    }
    NSString* message = NsUtf8(core::RefusedMessage(refused));
    __weak MmrController* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf showRefusedAlert:message];
    });
}

- (void)showRefusedAlert:(NSString*)message
{
    [self revealWindow];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"MacMR";
    alert.informativeText = message;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (std::vector<fs::path>)draggedPaths:(id<NSDraggingInfo>)info
{
    std::vector<fs::path> paths;
    NSArray<NSURL*>* urls = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
                                                                   options:@{NSPasteboardURLReadingFileURLsOnlyKey: @(YES)}];
    for (NSURL* url in urls) {
        paths.emplace_back(url.fileSystemRepresentation);
    }
    return paths;
}

- (NSDragOperation)dragOperationFor:(id<NSDraggingInfo>)info
{
    const bool files = [info.draggingPasteboard canReadObjectForClasses:@[[NSURL class]]
                                                               options:@{NSPasteboardURLReadingFileURLsOnlyKey: @(YES)}];
    return files ? NSDragOperationCopy : NSDragOperationNone;
}

- (void)openDragged:(id<NSDraggingInfo>)info
{
    const std::vector<fs::path> paths = [self draggedPaths:info];
    [self openPaths:paths];
}

- (IBAction)openFile:(id)sender
{
    (void)sender;
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.title = @"Open Markdown, PDF or EPUB";
    panel.allowsMultipleSelection = YES;
    panel.canChooseDirectories = NO;
    panel.canChooseFiles = YES;
    const NSModalResponse response = [panel runModal];
    if (response != NSModalResponseOK) {
        return;
    }
    std::vector<fs::path> paths;
    for (NSURL* url in panel.URLs) {
        paths.emplace_back(url.fileSystemRepresentation);
    }
    [self openPaths:paths];
}

// ===== Tabs =====

- (void)selectTab:(int)index
{
    if (index < 0 || static_cast<size_t>(index) >= state_->model.tabs.size() ||
        index == state_->model.active) {
        return;
    }
    [self captureScroll];
    state_->model.Select(index);
    [self loadCurrent:NO];
    [self save];
}

- (void)closeTabAt:(int)index
{
    if (index < 0 || static_cast<size_t>(index) >= state_->model.tabs.size()) {
        return;
    }
    [self captureScroll];
    state_->model.Close(index);
    if (state_->model.Current() != nullptr) {
        [self loadCurrent:NO];
    } else {
        [self welcome];
    }
    [self save];
}

- (IBAction)closeTab:(id)sender
{
    (void)sender;
    // ⌘W closes the help window when it is in front.
    if (NSWindow* help = wavedsp::OpenHelpWindow(); help != nil && help.keyWindow) {
        [help performClose:nil];
        return;
    }
    [self closeTabAt:state_->model.active];
}

- (IBAction)nextTab:(id)sender
{
    (void)sender;
    [self selectTab:state_->model.Neighbour(1)];
}

- (IBAction)previousTab:(id)sender
{
    (void)sender;
    [self selectTab:state_->model.Neighbour(-1)];
}

/*****************************************************************************
 * menuForTab
 *
 * The tab's context menu, as WinMDV's TabMenu: copy the file name or full
 * path, show the file in Finder, reload or close it. Each item carries the
 * tab's index in its tag, so it acts on the tab clicked, not the active one.
 *
 *****************************************************************************/
- (NSMenu*)menuForTab:(int)index
{
    if (index < 0 || static_cast<size_t>(index) >= state_->model.tabs.size()) {
        return nil;
    }
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    menu.autoenablesItems = NO;
    const auto add = [&](NSString* title, SEL action) {
        if (title == nil) {
            [menu addItem:[NSMenuItem separatorItem]];
            return;
        }
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
        item.target = self;
        item.tag = index;
        [menu addItem:item];
    };
    add(@"Copy File Name", @selector(copyTabName:));
    add(@"Copy Full Path", @selector(copyTabPath:));
    add(@"Show in Finder", @selector(revealTab:));
    add(nil, nullptr);
    add(@"Reload", @selector(reloadTab:));
    add(@"Close", @selector(closeTabFromMenu:));
    return menu;
}

// The tab a context menu item was made for, or null if it has since gone.
- (core::Tab*)menuTab:(id)sender
{
    const NSInteger index = [sender isKindOfClass:[NSMenuItem class]] ? [(NSMenuItem*)sender tag] : -1;
    if (index < 0 || static_cast<size_t>(index) >= state_->model.tabs.size()) {
        return nullptr;
    }
    return &state_->model.tabs[static_cast<size_t>(index)];
}

- (void)copyText:(const std::string&)text
{
    NSPasteboard* board = [NSPasteboard generalPasteboard];
    [board clearContents];
    [board setString:NsUtf8(text) forType:NSPasteboardTypeString];
    state_->status = "Copied: " + text;
    [self redrawChrome];
}

- (IBAction)copyTabName:(id)sender
{
    if (const core::Tab* tab = [self menuTab:sender]) {
        [self copyText:tab->path.filename().string()];
    }
}

- (IBAction)copyTabPath:(id)sender
{
    if (const core::Tab* tab = [self menuTab:sender]) {
        [self copyText:tab->path.string()];
    }
}

- (IBAction)revealTab:(id)sender
{
    if (const core::Tab* tab = [self menuTab:sender]) {
        NSURL* url = [NSURL fileURLWithPath:NsUtf8(tab->path.string())];
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
    }
}

- (IBAction)reloadTab:(id)sender
{
    if ([self menuTab:sender] != nullptr) {
        const int index = static_cast<int>([(NSMenuItem*)sender tag]);
        if (index != state_->model.active) {
            [self selectTab:index];
        }
        [self reload:sender];
    }
}

- (IBAction)closeTabFromMenu:(id)sender
{
    if ([self menuTab:sender] != nullptr) {
        [self closeTabAt:static_cast<int>([(NSMenuItem*)sender tag])];
    }
}

// ===== Timers =====

/*****************************************************************************
 * checkFiles
 *
 * WinMDV's CheckFiles, once a second: the shown file is re-read when its
 * modification time or size changes, and a file that failed to load is
 * tried again. Other tabs are refreshed when next shown.
 *
 *****************************************************************************/
- (void)checkFiles:(NSTimer*)timer
{
    (void)timer;
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr) {
        return;
    }
    const bool changed = core::HasChanged(*tab);
    if (changed) {
        [self captureScroll];
        [self loadCurrent:tab->loaded];
    }
}

- (void)scheduleReflow:(NSTimeInterval)delay
{
    [reflowTimer_ invalidate];
    reflowTimer_ = [NSTimer scheduledTimerWithTimeInterval:delay
                                                    target:self
                                                  selector:@selector(reflow:)
                                                  userInfo:nil
                                                   repeats:NO];
}

// Tables are laid out to the reader width, so a new width re-renders,
// once the resizing has paused.
- (void)reflow:(NSTimer*)timer
{
    (void)timer;
    reflowTimer_ = nil;
    if (state_->model.Current() == nullptr) {
        return;
    }
    [self captureScroll];
    [self loadCurrent:NO];
}

// ===== Sidebar =====

- (void)resizeSidebar:(CGFloat)width
{
    state_->view.sidebarWidth = core::ClampSidebar(std::lround(width));
    [self layoutViews];
    [self scheduleReflow:0.2];
}

- (void)sidebarResizeEnded
{
    [self save];
}

- (IBAction)toggleContents:(id)sender
{
    (void)sender;
    NSResponder* focus = window_.firstResponder;
    const bool outlineFocused = focus == outline_ || focus == divider_ ||
                                (thumbnails_ != nil && [focus isKindOfClass:[NSView class]] &&
                                 [(NSView*)focus isDescendantOf:thumbnails_]);
    if (outlineFocused) {
        [window_ makeFirstResponder:state_->pdf ? pdfReader_.view : reader_];
    }
    state_->view.tocVisible = !state_->view.tocVisible;
    [self layoutViews];
    if (!state_->pdf) {
        [self scheduleReflow:0.2];
    }
    [self followScroll];
    [self save];
}

// F6: between the contents and the reader, as WinMDV's focus toggle.
- (void)toggleFocus
{
    if (state_->pdf) {
        NSView* side = [self pdfShowsPages] ? thumbnails_ : outline_;
        const bool toSide = state_->view.tocVisible && side != nil && window_.firstResponder == pdfReader_.view;
        [window_ makeFirstResponder:toSide ? side : pdfReader_.view];
        return;
    }
    const bool toOutline = state_->view.tocVisible && window_.firstResponder != outline_;
    [window_ makeFirstResponder:toOutline ? static_cast<NSResponder*>(outline_) : reader_];
}

// ===== Commands =====

- (IBAction)reload:(id)sender
{
    (void)sender;
    if (state_->model.Current() == nullptr) {
        return;
    }
    [self captureScroll];
    [self loadCurrent:YES];
}

- (IBAction)switchTheme:(id)sender
{
    (void)sender;
    const bool dark = state_->view.theme == core::Theme::AyuDark;
    [self setTheme:dark ? core::Theme::AyuLight : core::Theme::AyuDark];
}

- (IBAction)chooseTheme:(id)sender
{
    const NSInteger tag = [sender tag];
    [self setTheme:tag == 1 ? core::Theme::AyuLight : core::Theme::AyuDark];
}

/*****************************************************************************
 * setTextScale
 *
 * WinMDV's SetTextScale: renders the documents and the contents at a new
 * text size. The line at the top of the reader stays at the top. Other
 * tabs keep their place approximately, by scaling their scroll offsets.
 *
 *****************************************************************************/
- (void)setTextScale:(int)percent
{
    [statusView_ stopTimer];
    if (state_->pdf) {
        // The PDF's zoom; Markdown text size and positions are untouched.
        [pdfReader_ zoomTo:core::ClampPdfZoom(percent)];
        [self pdfChanged];
        return;
    }
    const int value = core::SnapScale(percent);
    state_->shownScale = value;
    if (value == state_->zoom) {
        [statusView_ setNeedsDisplay:YES];
        return;
    }
    core::Tab* tab = state_->model.Current();
    const bool shown = tab != nullptr && showingDocument_ && shownPath_ == tab->path;
    NSUInteger anchor = NSNotFound;
    CGFloat into = 0;
    if (shown && storage_.length != 0) {
        const CGFloat y = NSMinY(readerScroll_.contentView.bounds);
        NSLayoutManager* layout = reader_.layoutManager;
        const NSPoint origin = reader_.textContainerOrigin;
        const NSUInteger glyph = [layout glyphIndexForPoint:NSMakePoint(0, y - origin.y)
                                            inTextContainer:reader_.textContainer];
        anchor = [layout characterIndexForGlyphAtIndex:glyph];
        const NSRect line = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
        into = y - (NSMinY(line) + origin.y);
    }
    [self captureScroll];
    for (auto& other : state_->model.tabs) {
        if (other.pdf) {
            continue;   // its scroll is a page number
        }
        other.scroll = other.scroll * value / state_->zoom;
        other.clamped = false;
    }
    const int previous = state_->zoom;
    state_->zoom = value;
    outline_.rowHeight = std::round(29 * value / 100.0);
    outline_.indentationPerLevel = std::round(14 * value / 100.0);
    if (tab != nullptr) {
        [self loadCurrent:NO];
        if (anchor != NSNotFound && showingDocument_ && anchor < storage_.length) {
            NSLayoutManager* layout = reader_.layoutManager;
            const NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:anchor];
            const NSRect line = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
            const CGFloat y = NSMinY(line) + reader_.textContainerOrigin.y + into * value / previous;
            [self scrollReaderTo:std::max<CGFloat>(0, y)];
            [self captureScroll];
        }
    } else {
        [self welcome];
    }
    [statusView_ setNeedsDisplay:YES];
    [self save];
}

// A wheel notch is one step; a trackpad's small deltas are added up.
- (void)wheelScale:(NSEvent*)event
{
    const CGFloat delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10.0 : event.scrollingDeltaY;
    state_->wheelRemainder += delta;
    const int notches = static_cast<int>(state_->wheelRemainder);
    if (notches == 0) {
        return;
    }
    state_->wheelRemainder -= notches;
    if (state_->pdf) {
        int zoom = state_->Shown();
        for (int i = 0; i < std::abs(notches); ++i) {
            zoom = core::StepPdfZoom(zoom, notches > 0 ? 1 : -1);
        }
        [self setTextScale:zoom];
        return;
    }
    [self setTextScale:state_->Shown() + notches * core::kTextScaleStep];
}

- (IBAction)zoomIn:(id)sender
{
    (void)sender;
    [self setTextScale:state_->pdf ? core::StepPdfZoom(state_->Shown(), 1)
                                   : state_->Shown() + core::kTextScaleStep];
}

- (IBAction)zoomOut:(id)sender
{
    (void)sender;
    [self setTextScale:state_->pdf ? core::StepPdfZoom(state_->Shown(), -1)
                                   : state_->Shown() - core::kTextScaleStep];
}

// 100 % text, or a PDF fitted to the width.
- (IBAction)actualSize:(id)sender
{
    (void)sender;
    if (state_->pdf) {
        [statusView_ stopTimer];
        [pdfReader_ fitWidth];
        [self pdfChanged];
        return;
    }
    [self setTextScale:100];
}

/*****************************************************************************
 * readingPlace
 *
 * Where the user is reading, as a place in the file: the caret (a click or
 * a find result) when it is on screen, otherwise the first character shown.
 * A blank line there is the gap before the next block, which is what the
 * user is about to read.
 *
 *****************************************************************************/
- (core::SourcePlace)readingPlace:(const core::Tab&)tab
{
    const NSRect visible = reader_.visibleRect;
    const NSUInteger top =
        [reader_ characterIndexForInsertionAtPoint:NSMakePoint(NSMinX(visible) + 1, NSMinY(visible) + 1)];
    const NSUInteger bottom =
        [reader_ characterIndexForInsertionAtPoint:NSMakePoint(NSMaxX(visible) - 1, NSMaxY(visible) - 1)];
    NSUInteger at = reader_.selectedRange.location;
    if (at == NSNotFound || at < top || at > bottom) {
        at = top;
    }
    NSString* text = storage_.string;
    NSCharacterSet* blank = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (int skipped = 0; at < text.length && skipped < 200 && [blank characterIsMember:[text characterAtIndex:at]];
         ++skipped) {
        ++at;
    }
    const long predicted = core::PredictedPosition(tab.document, static_cast<long>(at));
    // A .txt file's source has chapter lines made headings; the place is
    // given in the file as written.
    return core::FilePlace(core::LocateSource(tab.source, core::SourceOffset(tab.document, tab.source, predicted)),
                           tab.sourceEdits);
}

// A string as one query value, with the separators a query uses escaped.
static NSString* QueryValue(NSString* value)
{
    NSMutableCharacterSet* allowed = [NSCharacterSet.URLQueryAllowedCharacterSet mutableCopy];
    [allowed removeCharactersInString:@"&=+?#"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

// Reported, never swallowed, as in WinMDV. Safe from any thread.
- (void)postStatus:(NSString*)message
{
    __weak MmrController* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        MmrController* strongSelf = weakSelf;
        if (strongSelf != nil) {
            strongSelf->state_->status = message.UTF8String;
            [strongSelf redrawChrome];
        }
    });
}

/*****************************************************************************
 * openFile:inEditor:at:
 *
 * Opens the file at a line in editors that offer a way to say one: Xcode
 * through its xed tool, Sublime Text and CotEditor through theirs, VS Code,
 * BBEdit, TextMate and MacVim through their URL schemes. Returns NO for any
 * other editor, or when the tool cannot be started, and the file is then
 * opened the ordinary way.
 *
 *****************************************************************************/
- (BOOL)openFile:(NSURL*)file inEditor:(NSURL*)editor at:(const core::SourcePlace&)place
{
    NSString* identifier = [NSBundle bundleWithURL:editor].bundleIdentifier.lowercaseString;
    if (identifier == nil) {
        return NO;
    }
    NSString* path = file.path;
    NSString* line = [NSString stringWithFormat:@"%zu", place.line];
    NSString* column = [NSString stringWithFormat:@"%zu", place.column];
    NSURL* tool = nil;
    NSArray<NSString*>* arguments = nil;
    NSString* scheme = nil;
    if ([identifier isEqualToString:@"com.apple.dt.xcode"]) {
        tool = [editor URLByAppendingPathComponent:@"Contents/Developer/usr/bin/xed"];
        arguments = @[ @"--line", line, path ];
    } else if ([identifier hasPrefix:@"com.sublimetext."]) {
        tool = [editor URLByAppendingPathComponent:@"Contents/SharedSupport/bin/subl"];
        arguments = @[ [NSString stringWithFormat:@"%@:%@:%@", path, line, column] ];
    } else if ([identifier isEqualToString:@"com.coteditor.coteditor"]) {
        tool = [editor URLByAppendingPathComponent:@"Contents/SharedSupport/bin/cot"];
        arguments = @[ @"--line", line, path ];
    } else if ([identifier isEqualToString:@"com.microsoft.vscode"] ||
               [identifier isEqualToString:@"com.microsoft.vscodeinsiders"] ||
               [identifier isEqualToString:@"com.vscodium"]) {
        NSString* name = [identifier isEqualToString:@"com.microsoft.vscode"]           ? @"vscode"
                         : [identifier isEqualToString:@"com.microsoft.vscodeinsiders"] ? @"vscode-insiders"
                                                                                       : @"vscodium";
        NSString* encoded =
            [path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
        scheme = [NSString stringWithFormat:@"%@://file%@:%@:%@", name, encoded, line, column];
    } else if ([identifier isEqualToString:@"com.barebones.bbedit"]) {
        scheme = [NSString stringWithFormat:@"x-bbedit://open?url=%@&line=%@", QueryValue(file.absoluteString), line];
    } else if ([identifier hasPrefix:@"com.macromates.textmate"]) {
        scheme = [NSString stringWithFormat:@"txmt://open?url=%@&line=%@&column=%@",
                                            QueryValue(file.absoluteString), line, column];
    } else if ([identifier isEqualToString:@"org.vim.macvim"]) {
        scheme = [NSString stringWithFormat:@"mvim://open?url=%@&line=%@", QueryValue(file.absoluteString), line];
    } else {
        return NO;
    }
    if (tool != nil) {
        if (![NSFileManager.defaultManager isExecutableFileAtPath:tool.path]) {
            return NO;
        }
        NSError* error = nil;
        NSTask* task = [NSTask launchedTaskWithExecutableURL:tool
                                                   arguments:arguments
                                                       error:&error
                                          terminationHandler:nil];
        return task != nil;
    }
    NSURL* url = [NSURL URLWithString:scheme];
    // Only when the editor itself takes the URL; it is not followed blindly.
    NSURL* handler = url == nil ? nil : [[NSWorkspace sharedWorkspace] URLForApplicationToOpenURL:url];
    if (handler == nil || ![handler.URLByResolvingSymlinksInPath.path
                              isEqualToString:editor.URLByResolvingSymlinksInPath.path]) {
        return NO;
    }
    return [[NSWorkspace sharedWorkspace] openURL:url];
}

/*****************************************************************************
 * placeTextEdit
 *
 * TextEdit takes no line to open at, but its text can be reached through
 * the Accessibility API: the window showing the file gets the caret and is
 * scrolled to it. That needs MacMR to be allowed under Privacy & Security
 * > Accessibility; without it the file stays at the top and the status
 * line says what to allow. Retried for a while, since TextEdit may still
 * be opening the window.
 *
 *****************************************************************************/
static AXUIElementRef FindTextArea(AXUIElementRef element, int depth)
{
    CFTypeRef role = nullptr;
    if (AXUIElementCopyAttributeValue(element, kAXRoleAttribute, &role) == kAXErrorSuccess && role != nullptr) {
        const bool area = CFGetTypeID(role) == CFStringGetTypeID() &&
                          CFStringCompare(static_cast<CFStringRef>(role), kAXTextAreaRole, 0) == kCFCompareEqualTo;
        CFRelease(role);
        if (area) {
            return static_cast<AXUIElementRef>(CFRetain(element));
        }
    }
    if (depth == 0) {
        return nullptr;
    }
    CFTypeRef children = nullptr;
    if (AXUIElementCopyAttributeValue(element, kAXChildrenAttribute, &children) != kAXErrorSuccess ||
        children == nullptr) {
        return nullptr;
    }
    AXUIElementRef found = nullptr;
    if (CFGetTypeID(children) == CFArrayGetTypeID()) {
        const CFArrayRef list = static_cast<CFArrayRef>(children);
        for (CFIndex i = 0; found == nullptr && i < CFArrayGetCount(list); ++i) {
            found = FindTextArea(static_cast<AXUIElementRef>(CFArrayGetValueAtIndex(list, i)), depth - 1);
        }
    }
    CFRelease(children);
    return found;
}

static bool PlaceTextEditCaret(pid_t process, NSURL* file, long offset)
{
    const AXUIElementRef application = AXUIElementCreateApplication(process);
    CFTypeRef windows = nullptr;
    bool placed = false;
    if (AXUIElementCopyAttributeValue(application, kAXWindowsAttribute, &windows) == kAXErrorSuccess &&
        windows != nullptr && CFGetTypeID(windows) == CFArrayGetTypeID()) {
        NSString* wanted = file.URLByResolvingSymlinksInPath.path;
        const CFArrayRef list = static_cast<CFArrayRef>(windows);
        for (CFIndex i = 0; !placed && i < CFArrayGetCount(list); ++i) {
            const auto window = static_cast<AXUIElementRef>(CFArrayGetValueAtIndex(list, i));
            CFTypeRef document = nullptr;
            if (AXUIElementCopyAttributeValue(window, kAXDocumentAttribute, &document) != kAXErrorSuccess ||
                document == nullptr) {
                continue;
            }
            NSString* shown = CFGetTypeID(document) == CFStringGetTypeID()
                                  ? [NSURL URLWithString:(__bridge NSString*)document].URLByResolvingSymlinksInPath.path
                                  : nil;
            CFRelease(document);
            if (shown == nil || ![shown isEqualToString:wanted]) {
                continue;
            }
            const AXUIElementRef area = FindTextArea(window, 6);
            if (area == nullptr) {
                continue;
            }
            CFRange range = CFRangeMake(offset, 0);
            const AXValueRef value = AXValueCreate(kAXValueTypeCFRange, &range);
            placed = AXUIElementSetAttributeValue(area, kAXSelectedTextRangeAttribute, value) == kAXErrorSuccess;
            // Scrolls the caret into view.
            AXUIElementSetAttributeValue(area, kAXVisibleCharacterRangeAttribute, value);
            CFRelease(value);
            CFRelease(area);
        }
    }
    if (windows != nullptr) {
        CFRelease(windows);
    }
    CFRelease(application);
    return placed;
}

- (void)placeTextEdit:(NSRunningApplication*)app file:(NSURL*)file offset:(long)offset attempt:(int)attempt
{
    if (PlaceTextEditCaret(app.processIdentifier, file, offset) || attempt >= 20) {
        return;
    }
    __weak MmrController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [weakSelf placeTextEdit:app file:file offset:offset attempt:attempt + 1];
    });
}

/*****************************************************************************
 * editExternally
 *
 * WinMDV opens the file with the "edit" verb. macOS has no such verb, so
 * the file goes to its default application, unless that is MacMR itself,
 * in which case the default plain text editor (or TextEdit) gets it. As
 * WinMDV puts Notepad on the line being read, editors that can be told a
 * line open there (see openFile:inEditor:at: and placeTextEdit).
 *
 *****************************************************************************/
- (IBAction)editExternally:(id)sender
{
    (void)sender;
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr) {
        return;
    }
    if (tab->pdf) {
        [self openPdfElsewhere:*tab];
        return;
    }
    if (tab->epub) {
        // A book is read, not edited: its Markdown is made on opening.
        return;
    }
    NSWorkspace* workspace = [NSWorkspace sharedWorkspace];
    NSURL* file = [NSURL fileURLWithPath:NsUtf8(tab->path.string())];
    NSURL* bundle = [NSBundle mainBundle].bundleURL.URLByResolvingSymlinksInPath;
    NSURL* editor = [workspace URLForApplicationToOpenURL:file];
    const bool isSelf = editor != nil && bundle != nil &&
                        [editor.URLByResolvingSymlinksInPath.path isEqualToString:bundle.path];
    if (editor == nil || isSelf) {
        editor = [workspace URLForApplicationToOpenContentType:UTTypePlainText];
    }
    if (editor == nil) {
        editor = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.TextEdit"];
    }
    if (editor == nil) {
        state_->status = "No editor found for " + tab->path.string();
        [self redrawChrome];
        return;
    }
    const bool placeable = showingDocument_ && tab->loaded;
    const core::SourcePlace place = placeable ? [self readingPlace:*tab] : core::SourcePlace{};
    if (placeable && [self openFile:file inEditor:editor at:place]) {
        return;
    }
    const bool textEdit = placeable && place.offset > 0 &&
                          [[NSBundle bundleWithURL:editor].bundleIdentifier isEqualToString:@"com.apple.TextEdit"];
    bool trusted = false;
    if (textEdit) {
        // Asks for the permission once a run, with the system's own prompt.
        static bool asked = false;
        NSDictionary* options = @{(__bridge NSString*)kAXTrustedCheckOptionPrompt : @(!asked)};
        asked = true;
        trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
        if (!trusted) {
            state_->status = "TextEdit opens at the top. To open it at the line being read, allow MacMR under "
                             "System Settings > Privacy & Security > Accessibility.";
            [self redrawChrome];
        }
    }
    NSString* name = [NSFileManager.defaultManager displayNameAtPath:editor.path];
    const long offset = place.offset;
    __weak MmrController* weakSelf = self;
    [workspace openURLs:@[file]
        withApplicationAtURL:editor
               configuration:[NSWorkspaceOpenConfiguration configuration]
           completionHandler:^(NSRunningApplication* app, NSError* error) {
               if (error == nil) {
                   if (textEdit && trusted && app != nil) {
                       dispatch_async(dispatch_get_main_queue(), ^{
                           [weakSelf placeTextEdit:app file:file offset:offset attempt:0];
                       });
                   }
                   return;
               }
               [weakSelf postStatus:[NSString stringWithFormat:@"Cannot start %@: %@", name,
                                                               error.localizedDescription]];
           }];
}

// ===== Printing =====

// Half-inch side margins, three-quarter top and bottom: the bottom margin
// holds the footer.
- (NSPrintInfo*)pageSetup
{
    NSPrintInfo* info = [[NSPrintInfo sharedPrintInfo] copy];
    info.leftMargin = 54;
    info.rightMargin = 54;
    info.topMargin = 54;
    info.bottomMargin = 54;
    info.horizontalPagination = NSPrintingPaginationModeFit;
    info.verticalPagination = NSPrintingPaginationModeAutomatic;
    info.horizontallyCentered = NO;
    info.verticallyCentered = NO;
    info.dictionary[NSPrintHeaderAndFooter] = @YES;
    return info;
}

/*****************************************************************************
 * printOperationFor:info:
 *
 * WinMDV's Print: the paper always gets Ayu Light at 100 %, whatever the
 * window shows, rendered again to the printable width so tables and
 * pictures fit the page. NSTextView paginates between lines. Throws when
 * the document cannot be rendered.
 *
 *****************************************************************************/
- (NSPrintOperation*)printOperationFor:(const core::Tab&)tab info:(NSPrintInfo*)info
{
    const CGFloat width = std::max<CGFloat>(144, info.paperSize.width - info.leftMargin - info.rightMargin);
    core::RenderOptions options = [self renderOptions];
    options.theme = core::Theme::AyuLight;
    options.zoomPercent = 100;
    options.widthTwips = static_cast<int>(width * 20);
    options.plainText = core::IsPlainText(tab.path);
    const fs::path path = tab.path;
    if (tab.book) {
        core::UseBook(tab.book, options);
    } else {
        options.pictures = [path](const std::u16string& target) { return core::PictureFile(target, path).has_value(); };
    }
    core::Document document = core::RenderMarkdown(tab.source, options);
    NSData* data = [NSData dataWithBytes:document.rtf.data() length:document.rtf.size()];
    NSAttributedString* parsed = [[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL];
    if (parsed == nil) {
        throw std::runtime_error("Native Markdown rendering failed.");
    }

    MmrPrintView* view = [[MmrPrintView alloc] initWithFrame:NSMakeRect(0, 0, width, 100)];
    view.footerName = NsUtf8(path.filename().string());
    view.editable = NO;
    view.drawsBackground = NO;
    view.verticallyResizable = YES;
    view.horizontallyResizable = NO;
    view.minSize = NSMakeSize(width, 0);
    view.maxSize = NSMakeSize(width, CGFLOAT_MAX);
    view.textContainerInset = NSZeroSize;
    view.textContainer.lineFragmentPadding = 0;
    [view.textStorage setAttributedString:parsed];
    core::LocatePositions(document, U16(view.textStorage.string));
    [self attachPictures:document path:path book:tab.book.get() to:view.textStorage width:width zoom:1.0];
    if (document.hasTables) {
        FitTables(view.textStorage, width);
    }
    BoxCodeBlocks(view.textStorage, document, 1.0);
    [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
    [view sizeToFit];

    NSPrintOperation* operation = [NSPrintOperation printOperationWithView:view printInfo:info];
    operation.jobTitle = view.footerName;
    return operation;
}

// The system print panel, whose PDF menu saves the document as a PDF.
- (IBAction)printDocument:(id)sender
{
    (void)sender;
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || !tab->loaded) {
        return;
    }
    try {
        NSPrintOperation* operation = state_->pdf ? [pdfReader_ printOperationWithInfo:[self pageSetup]]
                                                  : [self printOperationFor:*tab info:[self pageSetup]];
        if (operation == nil) {
            throw std::runtime_error("the PDF cannot be read");
        }
        operation.showsPrintPanel = YES;
        operation.showsProgressPanel = YES;
        operation.printPanel.options |= NSPrintPanelShowsPaperSize | NSPrintPanelShowsOrientation;
        [operation runOperationModalForWindow:window_ delegate:nil didRunSelector:NULL contextInfo:NULL];
    } catch (const std::exception& error) {
        state_->status = std::string("Cannot print: ") + error.what();
        [self redrawChrome];
    }
}

// ===== Find =====

/*****************************************************************************
 * findAction
 *
 * WinMDV's find box is the system find bar here, which also gives
 * highlighting of every match. The menu item's tag is the find bar action.
 *
 *****************************************************************************/
- (IBAction)findAction:(id)sender
{
    // Find searches the help page when it is in front.
    if (NSWindow* help = wavedsp::OpenHelpWindow(); help != nil && help.keyWindow) {
        [(NSTextView*)help.firstResponder performTextFinderAction:sender];
        return;
    }
    if (state_->pdf) {
        switch (static_cast<NSTextFinderAction>([sender tag])) {
        case NSTextFinderActionNextMatch:
            [self pdfFindNext:YES];
            break;
        case NSTextFinderActionPreviousMatch:
            [self pdfFindNext:NO];
            break;
        case NSTextFinderActionHideFindInterface:
            [self closePdfFind:sender];
            break;
        default:
            [self showPdfFind];
            break;
        }
        return;
    }
    [window_ makeFirstResponder:reader_];
    [reader_ performTextFinderAction:sender];
}

- (void)performFinderAction:(NSTextFinderAction)action
{
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
    item.tag = action;
    [self findAction:item];
}

// Used by the smoke test: the first case-insensitive match, selected and
// brought into view, as WinMDV's Find does from the top.
- (bool)findFromTop:(NSString*)text
{
    const NSRange found = [storage_.string rangeOfString:text options:NSCaseInsensitiveSearch];
    if (found.location == NSNotFound) {
        state_->status = "No match: " + std::string(text.UTF8String);
        return false;
    }
    [reader_ setSelectedRange:found];
    [self revealPosition:static_cast<long>(found.location)];
    state_->status = "Found: " + std::string(text.UTF8String);
    return true;
}

- (void)runTool:(core::ToolCommand)command
{
    switch (command) {
    case core::ToolCommand::Open:
        [self openFile:nil];
        break;
    case core::ToolCommand::Find:
        [self performFinderAction:NSTextFinderActionShowFindInterface];
        break;
    case core::ToolCommand::Edit:
        [self editExternally:nil];
        break;
    case core::ToolCommand::Reload:
        [self reload:nil];
        break;
    case core::ToolCommand::Print:
        [self printDocument:nil];
        break;
    case core::ToolCommand::Contents:
        [self toggleContents:nil];
        break;
    case core::ToolCommand::Theme:
        [self switchTheme:nil];
        break;
    case core::ToolCommand::Help:
        [self showHelp:nil];
        break;
    case core::ToolCommand::About:
        [self showAbout:nil];
        break;
    }
}

// ===== About and help =====

/*****************************************************************************
 * showAbout
 *
 * WinMDV's About box: icon, name, subtitle, version, copyright and author,
 * in the current theme, modal over the main window.
 *
 *****************************************************************************/
- (IBAction)showAbout:(id)sender
{
    (void)sender;
    if (aboutPanel_ != nil && aboutPanel_.visible) {
        return;
    }
    const core::Palette& palette = *state_->palette;
    aboutPanel_ = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 345, 210)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    aboutPanel_.title = @"About MacMR";
    aboutPanel_.releasedWhenClosed = NO;
    aboutPanel_.delegate = self;
    aboutPanel_.appearance =
        [NSAppearance appearanceNamed:palette.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    aboutPanel_.backgroundColor = Colour(palette.background);
    NSView* content = aboutPanel_.contentView;

    NSImageView* icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    icon.frame = NSMakeRect(24, 138, 48, 48);
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [content addSubview:icon];

    struct Line {
        NSString* text;
        NSFont* font;
        std::uint32_t colour;
        CGFloat y;
    };
    const Line lines[] = {
        {@"MacMR", [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold], palette.title, 160},
        {@"Multi-Reader for macOS", UiFont(), palette.foreground, 136},
        {[NSString stringWithFormat:@"Version %s", MACMR_VERSION], UiFont(), palette.foreground, 112},
        {@"Copyright 2026 Tian Wang", UiFont(), palette.foreground, 88},
        {@"Tian Wang @ Bellevue WA, USA", UiFont(), palette.foreground, 64},
    };
    for (const Line& line : lines) {
        NSTextField* label = [NSTextField labelWithString:line.text];
        label.font = line.font;
        label.textColor = Colour(line.colour);
        label.frame = NSMakeRect(88, line.y, 240, 22);
        [content addSubview:label];
    }

    NSButton* ok = [NSButton buttonWithTitle:@"OK" target:self action:@selector(closeAbout:)];
    ok.keyEquivalent = @"\r";
    ok.frame = NSMakeRect(345 - 20 - 88, 16, 88, 32);
    [content addSubview:ok];

    const NSRect owner = window_.frame;
    [aboutPanel_ setFrameOrigin:NSMakePoint(NSMidX(owner) - NSWidth(aboutPanel_.frame) / 2,
                                            NSMidY(owner) - NSHeight(aboutPanel_.frame) / 2)];
    [NSApp runModalForWindow:aboutPanel_];
    [aboutPanel_ orderOut:nil];
    aboutPanel_ = nil;
}

- (IBAction)closeAbout:(id)sender
{
    (void)sender;
    if (NSApp.modalWindow == aboutPanel_ && aboutPanel_ != nil) {
        [NSApp stopModal];
    }
}

- (IBAction)showHelp:(id)sender
{
    (void)sender;
    const core::Palette& palette = *state_->palette;
    wavedsp::HelpTheme theme;
    theme.background = Colour(palette.background);
    theme.text = Colour(palette.foreground);
    theme.title = Colour(palette.title);
    theme.heading = Colour(palette.accent);
    theme.muted = Colour(palette.muted);
    theme.rule = Colour(palette.surface);
    theme.appearance = [NSAppearance appearanceNamed:palette.dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    wavedsp::ShowHelp(window_, @"MacMR Help", HelpMarkup(), theme);
}

// ===== Menus =====

/*****************************************************************************
 * buildMenuBar
 *
 * The standard Mac menus carrying WinMDV's commands, with Command in place
 * of Control. Items with a nil target travel the responder chain, so Copy
 * and the window commands reach whatever has the focus.
 *
 *****************************************************************************/
- (void)buildMenuBar
{
    const NSEventModifierFlags command = NSEventModifierFlagCommand;
    const NSEventModifierFlags shift = NSEventModifierFlagShift;
    const NSEventModifierFlags option = NSEventModifierFlagOption;
    const NSEventModifierFlags control = NSEventModifierFlagControl;
    NSMenu* bar = [[NSMenu alloc] initWithTitle:@""];

    NSMenu* app = AddMenu(bar, @"MacMR");
    AddItem(app, @"About MacMR", @selector(showAbout:), @"", 0, self);
    [app addItem:[NSMenuItem separatorItem]];
    NSMenu* services = [[NSMenu alloc] initWithTitle:@"Services"];
    AddItem(app, @"Services", NULL, @"", 0, nil).submenu = services;
    NSApp.servicesMenu = services;
    [app addItem:[NSMenuItem separatorItem]];
    AddItem(app, @"Hide MacMR", @selector(hide:), @"h", command, nil);
    AddItem(app, @"Hide Others", @selector(hideOtherApplications:), @"h", command | option, nil);
    AddItem(app, @"Show All", @selector(unhideAllApplications:), @"", 0, nil);
    [app addItem:[NSMenuItem separatorItem]];
    AddItem(app, @"Quit MacMR", @selector(terminate:), @"q", command, nil);

    NSMenu* file = AddMenu(bar, @"File");
    AddItem(file, @"Open…", @selector(openFile:), @"o", command, self);
    [file addItem:[NSMenuItem separatorItem]];
    AddItem(file, @"Close Tab", @selector(closeTab:), @"w", command, self);
    AddItem(file, @"Close Window", @selector(performClose:), @"w", command | shift, nil);
    [file addItem:[NSMenuItem separatorItem]];
    AddItem(file, @"Reload", @selector(reload:), @"r", command, self);
    AddItem(file, @"Edit Externally", @selector(editExternally:), @"e", command, self);
    AddItem(file, @"Document Info", @selector(showDocumentInfo:), @"i", command, self);
    [file addItem:[NSMenuItem separatorItem]];
    AddItem(file, @"Print…", @selector(printDocument:), @"p", command, self);

    NSMenu* edit = AddMenu(bar, @"Edit");
    AddItem(edit, @"Copy", @selector(copy:), @"c", command, nil);
    AddItem(edit, @"Select All", @selector(selectAll:), @"a", command, nil);
    AddItem(edit, @"Copy Page as Image", @selector(copyPageImage:), @"c", command | option, self);
    [edit addItem:[NSMenuItem separatorItem]];
    AddItem(edit, @"Find…", @selector(findAction:), @"f", command, self,
            NSTextFinderActionShowFindInterface);
    AddItem(edit, @"Find Next", @selector(findAction:), @"g", command, self, NSTextFinderActionNextMatch);
    AddItem(edit, @"Find Previous", @selector(findAction:), @"g", command | shift, self,
            NSTextFinderActionPreviousMatch);

    NSMenu* view = AddMenu(bar, @"View");
    AddItem(view, @"Ayu Dark", @selector(chooseTheme:), @"", 0, self, 0);
    AddItem(view, @"Ayu Light", @selector(chooseTheme:), @"", 0, self, 1);
    AddItem(view, @"Switch Theme", @selector(switchTheme:), @"t", command, self);
    [view addItem:[NSMenuItem separatorItem]];
    AddItem(view, @"Hide Contents", @selector(toggleContents:), @"b", command, self);
    AddItem(view, @"Show Page Thumbnails", @selector(togglePdfPages:), @"", 0, self);
    [view addItem:[NSMenuItem separatorItem]];
    AddItem(view, @"Make Text Bigger", @selector(zoomIn:), @"=", command, self);
    AddItem(view, @"Make Text Smaller", @selector(zoomOut:), @"-", command, self);
    AddItem(view, @"Make Text Normal Size", @selector(actualSize:), @"0", command, self);
    AddItem(view, @"Fit Page", @selector(fitPage:), @"9", command | option, self);
    AddItem(view, @"Actual Size", @selector(pdfActualSize:), @"0", command | option, self);
    [view addItem:[NSMenuItem separatorItem]];
    NSMenu* layout = [[NSMenu alloc] initWithTitle:@"Page Layout"];
    AddItem(view, @"Page Layout", NULL, @"", 0, nil).submenu = layout;
    AddItem(layout, @"Single Page Continuous", @selector(choosePdfLayout:), @"", 0, self, MmrPdfLayoutSingleContinuous);
    AddItem(layout, @"Single Page", @selector(choosePdfLayout:), @"", 0, self, MmrPdfLayoutSingle);
    AddItem(layout, @"Two Pages Continuous", @selector(choosePdfLayout:), @"", 0, self, MmrPdfLayoutTwoContinuous);
    AddItem(layout, @"Two Pages", @selector(choosePdfLayout:), @"", 0, self, MmrPdfLayoutTwo);
    [layout addItem:[NSMenuItem separatorItem]];
    AddItem(layout, @"Book (Cover Page Alone)", @selector(toggleBook:), @"", 0, self);
    AddItem(view, @"Rotate Left", @selector(rotateLeft:), @"l", command | option, self);
    AddItem(view, @"Rotate Right", @selector(rotateRight:), @"r", command | option, self);
    AddItem(view, @"Dark PDF Pages", @selector(toggleDarkPages:), @"", 0, self);
    AddItem(view, @"Show PDF Annotations", @selector(toggleAnnotations:), @"", 0, self);
    [view addItem:[NSMenuItem separatorItem]];
    AddItem(view, @"Enter Full Screen", @selector(toggleFullScreen:), @"f", command | control, nil);

    NSMenu* go = AddMenu(bar, @"Go");
    AddItem(go, @"Back", @selector(goBack:), @"[", command, self);
    AddItem(go, @"Forward", @selector(goForward:), @"]", command, self);
    [go addItem:[NSMenuItem separatorItem]];
    AddItem(go, @"Previous Page", @selector(previousPage:), @"", 0, self);
    AddItem(go, @"Next Page", @selector(nextPage:), @"", 0, self);
    AddItem(go, @"First Page", @selector(firstPage:), @"", 0, self);
    AddItem(go, @"Last Page", @selector(lastPage:), @"", 0, self);
    [go addItem:[NSMenuItem separatorItem]];
    AddItem(go, @"Go to Page…", @selector(goToPage:), @"g", command | option, self);

    NSMenu* window = AddMenu(bar, @"Window");
    AddItem(window, @"Minimize", @selector(performMiniaturize:), @"m", command, nil);
    AddItem(window, @"Zoom", @selector(performZoom:), @"", 0, nil);
    [window addItem:[NSMenuItem separatorItem]];
    AddItem(window, @"Show Next Tab", @selector(nextTab:), @"}", command, self);
    AddItem(window, @"Show Previous Tab", @selector(previousTab:), @"{", command, self);
    [window addItem:[NSMenuItem separatorItem]];
    AddItem(window, @"Bring All to Front", @selector(arrangeInFront:), @"", 0, nil);
    NSApp.windowsMenu = window;

    NSMenu* help = AddMenu(bar, @"Help");
    AddItem(help, @"MacMR Help", @selector(showHelp:), @"?", command, self);
    AddItem(help, @"About MacMR", @selector(showAbout:), @"", 0, self);
    NSApp.helpMenu = help;

    NSApp.mainMenu = bar;
}

- (BOOL)validateMenuItem:(NSMenuItem*)item
{
    const SEL action = item.action;
    const bool hasTab = state_->model.Current() != nullptr;
    if (action == @selector(chooseTheme:)) {
        const core::Theme theme = item.tag == 1 ? core::Theme::AyuLight : core::Theme::AyuDark;
        item.state = theme == state_->view.theme ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (action == @selector(toggleContents:)) {
        item.title = state_->view.tocVisible ? @"Hide Contents" : @"Show Contents";
        return YES;
    }
    const bool pdf = state_->pdf;
    if (action == @selector(zoomIn:) || action == @selector(zoomOut:) || action == @selector(actualSize:)) {
        const bool in = action == @selector(zoomIn:);
        const bool out = action == @selector(zoomOut:);
        item.title = pdf ? (in ? @"Zoom In" : out ? @"Zoom Out" : @"Fit Width")
                         : (in ? @"Make Text Bigger" : out ? @"Make Text Smaller" : @"Make Text Normal Size");
        if (in) {
            return state_->Shown() < (pdf ? core::kMaxPdfZoom : core::kMaxTextScale);
        }
        if (out) {
            return state_->Shown() > (pdf ? core::kMinPdfZoom : core::kMinTextScale);
        }
        return YES;
    }
    if (action == @selector(choosePdfLayout:)) {
        item.state = item.tag == state_->view.pdfLayout ? NSControlStateValueOn : NSControlStateValueOff;
        return pdf;
    }
    if (action == @selector(toggleBook:)) {
        item.state = state_->view.pdfBook ? NSControlStateValueOn : NSControlStateValueOff;
        return pdf && state_->view.pdfLayout >= MmrPdfLayoutTwoContinuous;
    }
    if (action == @selector(toggleDarkPages:)) {
        item.state = state_->view.pdfDarkPages ? NSControlStateValueOn : NSControlStateValueOff;
        return pdf && state_->palette->dark;
    }
    if (action == @selector(toggleAnnotations:)) {
        item.state = state_->view.pdfAnnotations ? NSControlStateValueOn : NSControlStateValueOff;
        return pdf;
    }
    if (action == @selector(togglePdfPages:)) {
        item.title = pdf && state_->view.tocVisible && [self pdfShowsPages] ? @"Hide Page Thumbnails"
                                                                            : @"Show Page Thumbnails";
        return pdf;
    }
    if (action == @selector(goBack:)) {
        return pdf && pdfReader_.canGoBack;
    }
    if (action == @selector(goForward:)) {
        return pdf && pdfReader_.canGoForward;
    }
    if (action == @selector(previousPage:) || action == @selector(firstPage:)) {
        return pdf && pdfReader_.pageIndex > 0;
    }
    if (action == @selector(nextPage:) || action == @selector(lastPage:)) {
        return pdf && pdfReader_.pageIndex + 1 < pdfReader_.pageCount;
    }
    if (action == @selector(lookUpSelection:) || action == @selector(searchWeb:)) {
        return pdf && pdfReader_.selectedText.length != 0;
    }
    if (action == @selector(goToPage:) || action == @selector(fitPage:) || action == @selector(pdfActualSize:) ||
        action == @selector(rotateLeft:) || action == @selector(rotateRight:) ||
        action == @selector(copyPageImage:) || action == @selector(showDocumentInfo:)) {
        return pdf;
    }
    if (action == @selector(editExternally:)) {
        return hasTab && !state_->model.Current()->epub;
    }
    if (action == @selector(expandAllContents:) || action == @selector(collapseAllContents:)) {
        return [self contentsCanFold];
    }
    if (action == @selector(closeTab:) || action == @selector(reload:) || action == @selector(findAction:)) {
        return hasTab;
    }
    if (action == @selector(printDocument:)) {
        return hasTab && state_->model.Current()->loaded;
    }
    if (action == @selector(nextTab:) || action == @selector(previousTab:)) {
        return state_->model.tabs.size() > 1;
    }
    if (action == @selector(zoomIn:)) {
        return state_->Shown() < core::kMaxTextScale;
    }
    if (action == @selector(zoomOut:)) {
        return state_->Shown() > core::kMinTextScale;
    }
    return YES;
}

// ===== Keyboard =====

/*****************************************************************************
 * keyActionFor
 *
 * The keys of WinMDV's Key() that no menu item carries. Pure: it only says
 * what the key means, performKeyAction does it.
 *
 *****************************************************************************/
- (KeyAction)keyActionFor:(NSEvent*)event
{
    KeyAction action;
    const NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask &
                                       ~(NSEventModifierFlagFunction | NSEventModifierFlagNumericPad |
                                         NSEventModifierFlagCapsLock);
    NSString* keys = event.charactersIgnoringModifiers;
    const unichar key = keys.length != 0 ? [keys characterAtIndex:0] : 0;

    if (aboutPanel_ != nil && event.window == aboutPanel_) {
        if (event.keyCode == kEscapeKeyCode) {
            action.command = KeyCommand::CloseAbout;
        }
        return action;
    }
    if (event.window != window_) {
        return action;
    }
    if (event.keyCode == kTabKeyCode && (flags & NSEventModifierFlagControl) != 0) {
        const bool back = (flags & NSEventModifierFlagShift) != 0;
        action.command = back ? KeyCommand::PreviousTab : KeyCommand::NextTab;
        return action;
    }
    if (flags == NSEventModifierFlagCommand && key >= '1' && key <= '9') {
        action.command = KeyCommand::SelectTab;
        action.tab = key - '1';
        return action;
    }
    if ((flags & NSEventModifierFlagCommand) != 0 && key == '+') {
        action.command = KeyCommand::ZoomIn;
        return action;
    }
    if (flags == 0 || flags == NSEventModifierFlagShift) {
        const bool shifted = flags == NSEventModifierFlagShift;
        switch (key) {
        case NSF1FunctionKey:
            action.command = shifted ? KeyCommand::None : KeyCommand::Help;
            break;
        case NSF3FunctionKey:
            action.command = shifted ? KeyCommand::FindPrevious : KeyCommand::FindNext;
            break;
        case NSF5FunctionKey:
            action.command = shifted ? KeyCommand::None : KeyCommand::Reload;
            break;
        case NSF6FunctionKey:
            action.command = shifted ? KeyCommand::None : KeyCommand::FocusToggle;
            break;
        default:
            break;
        }
    }
    return action;
}

- (void)performKeyAction:(KeyAction)action
{
    switch (action.command) {
    case KeyCommand::None:
        break;
    case KeyCommand::NextTab:
        [self nextTab:nil];
        break;
    case KeyCommand::PreviousTab:
        [self previousTab:nil];
        break;
    case KeyCommand::SelectTab:
        [self selectTab:action.tab];
        break;
    case KeyCommand::ZoomIn:
        [self zoomIn:nil];
        break;
    case KeyCommand::FindNext:
        [self performFinderAction:NSTextFinderActionNextMatch];
        break;
    case KeyCommand::FindPrevious:
        [self performFinderAction:NSTextFinderActionPreviousMatch];
        break;
    case KeyCommand::Help:
        [self showHelp:nil];
        break;
    case KeyCommand::Reload:
        [self reload:nil];
        break;
    case KeyCommand::FocusToggle:
        [self toggleFocus];
        break;
    case KeyCommand::CloseAbout:
        [self closeAbout:nil];
        break;
    }
}

- (void)installKeyMonitor
{
    __weak MmrController* weakSelf = self;
    keyMonitor_ = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskScrollWheel
                                                        handler:^NSEvent*(NSEvent* event) {
        MmrController* strongSelf = weakSelf;
        // The help window keeps its own keys, as IsHelpMessage does in WinMDV.
        if (strongSelf == nil || (event.window != nil && event.window == wavedsp::OpenHelpWindow())) {
            return event;
        }
        if (event.type == NSEventTypeScrollWheel) {
            return [strongSelf commandWheel:event] ? nil : event;
        }
        // Esc closes the translation popup before anything else.
        if (event.keyCode == kEscapeKeyCode && [strongSelf->translator_ dismiss]) {
            return nil;
        }
        const KeyAction action = [strongSelf keyActionFor:event];
        if (action.command == KeyCommand::None) {
            return event;
        }
        [strongSelf performKeyAction:action];
        return nil;
    }];
}

// ⌘ + wheel anywhere in the window changes the text size, as Ctrl + wheel
// does in WinMDV.
- (BOOL)commandWheel:(NSEvent*)event
{
    const NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (event.window != window_ || (flags & NSEventModifierFlagCommand) == 0) {
        return NO;
    }
    [self wheelScale:event];
    return YES;
}

// ===== Window delegate =====

- (void)noteNormalFrame
{
    const bool normal = !window_.zoomed && !window_.miniaturized && ![self isFullScreen];
    if (normal) {
        normalFrame_ = window_.frame;
    }
}

- (void)windowDidMove:(NSNotification*)notification
{
    if (notification.object == window_) {
        [self noteNormalFrame];
    }
}

- (void)windowDidResize:(NSNotification*)notification
{
    if (notification.object == window_) {
        [self noteNormalFrame];
    }
}

- (void)windowDidEndLiveResize:(NSNotification*)notification
{
    if (notification.object == window_) {
        [self noteNormalFrame];
        [self save];
    }
}

// Zooming in replaces the frame; the one to restore later is kept first.
- (BOOL)windowShouldZoom:(NSWindow*)window toFrame:(NSRect)newFrame
{
    (void)newFrame;
    if (window == window_ && !window_.zoomed) {
        normalFrame_ = window_.frame;
    }
    return YES;
}

- (void)windowWillEnterFullScreen:(NSNotification*)notification
{
    (void)notification;
    if (!window_.zoomed) {
        normalFrame_ = window_.frame;
    }
}

- (void)windowWillClose:(NSNotification*)notification
{
    if (notification.object == aboutPanel_ && aboutPanel_ != nil) {
        [self closeAbout:nil];
        return;
    }
    if (notification.object != window_) {
        return;
    }
    [self save];
    closing_ = YES;
    [checkTimer_ invalidate];
    checkTimer_ = nil;
    [reflowTimer_ invalidate];
    reflowTimer_ = nil;
    [statusView_ stopTimer];
    [pdfReader_ close];
    if (keyMonitor_ != nil) {
        [NSEvent removeMonitor:keyMonitor_];
        keyMonitor_ = nil;
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// ===== Session =====

/*****************************************************************************
 * save
 *
 * WinMDV's Save: tabs, reading positions, folds, the view and the window,
 * merged into the settings file so keys this version does not know are
 * kept. A smoke test changes things on purpose and saves nothing.
 *
 *****************************************************************************/
- (void)save
{
    if (state_->options.smoke || window_ == nil) {
        return;
    }
    [self captureScroll];
    try {
        core::CreateDefaultSettings(state_->settingsFile);
        core::Settings settings = core::Settings::Load(state_->settingsFile);
        state_->view.textScale = state_->zoom;
        core::WriteSession(settings, state_->model, state_->view);
        core::WindowFrame frame;
        frame.left = std::lround(NSMinX(normalFrame_));
        frame.top = std::lround(MainScreenTop() - NSMaxY(normalFrame_));
        frame.width = std::lround(NSWidth(normalFrame_));
        frame.height = std::lround(NSHeight(normalFrame_));
        core::WriteWindowFrame(settings, frame);
        settings.SetInt("Maximized", window_.zoomed || [self isFullScreen] ? 1 : 0);
        settings.Save(state_->settingsFile);
    } catch (const std::exception& error) {
        state_->status = std::string("Cannot save settings: ") + error.what();
        [self redrawChrome];
    }
}

// ===== Smoke test =====

/*****************************************************************************
 * smokeTest
 *
 * MacMR --smoke-test --report result.txt file.md
 * WinMDV's Smoke: heading positions in the text AppKit built, tab
 * de-duplication, sidebar resizing, contents navigation, search, text
 * size, the tab menu and printing, then
 * PASS or FAIL with the start-up time. With a report file it also quits,
 * so a script can run it. Given a PDF, smokeTestPdf runs instead.
 *
 *****************************************************************************/
- (void)smokeTest
{
    std::ostringstream report;
    try {
        core::Tab* tab = state_->model.Current();
        if (tab == nullptr) {
            throw std::runtime_error("No document loaded.");
        }
        if (!tab->loaded) {
            // The reason, such as a damaged or protected book.
            throw std::runtime_error(state_->status);
        }
        if (tab->pdf) {
            report << [self smokeTestPdf];
        } else {
            const std::u16string text = U16(storage_.string);
            // A book's contents entries need not repeat the text they lead
            // to ("Part Two" over a "Chapter Two" heading); they are counted.
            size_t matched = 0;
            size_t first = 0;
            for (size_t i = 0; i < tab->document.headings.size(); ++i) {
                const auto& heading = tab->document.headings[i];
                const auto at = static_cast<size_t>(heading.position);
                const bool matches = at <= text.size() && text.compare(at, heading.title.size(), heading.title) == 0;
                if (matches && matched++ == 0) {
                    first = i;
                } else if (!matches && !tab->book) {
                    throw std::runtime_error("Incorrect heading navigation position.");
                }
            }
            const size_t initialCount = state_->model.tabs.size();
            const fs::path path = tab->path;
            [self openPaths:std::vector<fs::path>{path}];
            tab = state_->model.Current();
            if (state_->model.tabs.size() != initialCount || tab == nullptr) {
                throw std::runtime_error("Duplicate file tab.");
            }
            const int oldWidth = state_->view.sidebarWidth;
            [self resizeSidebar:380];
            if (state_->view.sidebarWidth != 380) {
                throw std::runtime_error("Sidebar resizing failed.");
            }
            [self resizeSidebar:oldWidth];
            [reflowTimer_ invalidate];
            reflowTimer_ = nil;
            if (!tab->document.headings.empty()) {
                [self jumpToHeading:tab->document.headings.size() - 1];
                if (static_cast<long>(reader_.selectedRange.location) != tab->document.headings.back().position) {
                    throw std::runtime_error("TOC jump failed.");
                }
                const auto& heading = tab->document.headings[first];
                // A book's title may come earlier too, on its own contents
                // page; the search from the top stops at the first.
                const long expected = tab->book ? static_cast<long>(text.find(heading.title)) : heading.position;
                const bool found = matched == 0 || [self findFromTop:NsUtf16(heading.title)];
                if (!found || (matched != 0 && static_cast<long>(reader_.selectedRange.location) != expected)) {
                    throw std::runtime_error("Search failed.");
                }
            }
            // Text size: snapped to a step, the document re-rendered, the
            // contents and the slider following, then back to normal.
            [self setTextScale:146];
            tab = state_->model.Current();
            if (state_->zoom != 150 || state_->shownScale != 150 || tab == nullptr || tab->renderZoom != 150 ||
                outline_.rowHeight != 44) {
                throw std::runtime_error("Text size change failed.");
            }
            [self setTextScale:100];
            if (state_->zoom != 100 || tab->renderZoom != 100 || outline_.rowHeight != 29) {
                throw std::runtime_error("Text size reset failed.");
            }
            // The tab menu: its items, and Copy Full Path filling the clipboard.
            NSMenu* tabMenu = [self menuForTab:state_->model.active];
            NSArray<NSString*>* expected =
                @[@"Copy File Name", @"Copy Full Path", @"Show in Finder", @"", @"Reload", @"Close"];
            if (tabMenu == nil || tabMenu.numberOfItems != static_cast<NSInteger>(expected.count)) {
                throw std::runtime_error("Tab menu missing.");
            }
            for (NSInteger i = 0; i < tabMenu.numberOfItems; ++i) {
                if (![[tabMenu itemAtIndex:i].title isEqualToString:expected[static_cast<NSUInteger>(i)]]) {
                    throw std::runtime_error("Tab menu items differ.");
                }
            }
            [self copyTabPath:[tabMenu itemAtIndex:1]];
            NSString* copied = [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
            if (copied == nil || std::string(copied.UTF8String) != tab->path.string()) {
                throw std::runtime_error("Tab menu copy failed.");
            }
            // Print to a PDF file, as the print panel's Save as PDF does.
            const fs::path pdf = fs::temp_directory_path() / "macmr-smoke.pdf";
            std::error_code ignored;
            fs::remove(pdf, ignored);
            NSPrintInfo* info = [self pageSetup];
            info.jobDisposition = NSPrintSaveJob;
            info.dictionary[NSPrintJobSavingURL] = [NSURL fileURLWithPath:NsUtf8(pdf.string())];
            NSPrintOperation* operation = [self printOperationFor:*tab info:info];
            operation.showsPrintPanel = NO;
            operation.showsProgressPanel = NO;
            if (![operation runOperation] || fs::file_size(pdf, ignored) == 0 || ignored) {
                throw std::runtime_error("Print to PDF failed.");
            }
            fs::remove(pdf, ignored);
            const std::string contents = [self smokeTestContents];
            const std::string book = [self smokeTestBook:text matched:matched];
            NSString* translation = [translator_ smokeTest];
            if ([translation isEqualToString:@"fail"]) {
                throw std::runtime_error("Translation failed.");
            }
            report << "PASS\nheadings=" << tab->document.headings.size() << "\ncharacters=" << text.size()
                   << "\nplain_text=" << (core::IsPlainText(tab->path) ? 1 : 0) << "\nfirst_heading="
                   << (tab->document.headings.empty() ? std::string() : core::ToUtf8(tab->document.headings.front().title))
                   << "\nstartup_ms=" << state_->startupMs
                   << "\nsidebar_resize=pass\ntoc_navigation=pass\nsearch=pass\nduplicate_tabs=pass\ntext_size=pass\ntab_menu=pass\nprint=pass\n"
                   << "translation=" << translation.UTF8String << "\n" << contents << book;
            [self scrollReaderTo:0];
        }
    } catch (const std::exception& error) {
        report << "FAIL\n" << error.what() << "\n";
        state_->result = 1;
    }
    if (state_->options.report.empty()) {
        std::cout << report.str();
        return;
    }
    {
        std::ofstream output(state_->options.report, std::ios::binary);
        output << report.str();
    }
    // stop: rather than terminate:, so run() returns the result as the exit
    // code; it takes effect after the next event, so one is posted.
    [NSApp stop:nil];
    NSEvent* wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                       location:NSZeroPoint
                                  modifierFlags:0
                                      timestamp:0
                                   windowNumber:0
                                        context:nil
                                        subtype:0
                                          data1:0
                                          data2:0];
    [NSApp postEvent:wake atStart:NO];
}

@end

// ===== Application object =====

namespace macmr {

struct MacmrApp::Impl {
    State state;
    MmrController* controller = nil;
};

MacmrApp::MacmrApp() : impl_(std::make_unique<Impl>())
{
}

MacmrApp::~MacmrApp() = default;

namespace {

void PrintUsage()
{
    std::cout << "Usage: MacMR [--profile <folder>] [--smoke-test] [--report <file>] [file.md | file.pdf | file.epub ...]\n";
}

// AppKit passes its own arguments: "-psn_..." from older Finders and
// "-NSSomeDefault value" pairs from Xcode and the command line.
bool IsAppKitKey(const std::string& value)
{
    return value.size() > 1 && value[0] == '-' && value[1] != '-' &&
           std::isupper(static_cast<unsigned char>(value[1])) != 0;
}

fs::path DefaultSettingsFile()
{
    NSArray<NSURL*>* folders = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                      inDomains:NSUserDomainMask];
    NSURL* folder = folders.firstObject;
    if (folder == nil) {
        const char* home = std::getenv("HOME");
        return fs::path(home != nullptr ? home : ".") / "Library" / "Application Support" / "MacMR" /
               "settings.ini";
    }
    return fs::path(folder.fileSystemRepresentation) / "MacMR" / "settings.ini";
}

} // namespace

/*****************************************************************************
 * run
 *
 * Parses the command line as WinMDV's ParseOptions does, then runs AppKit.
 * Files given on the command line open like files from the Finder.
 *
 *****************************************************************************/
int MacmrApp::run(int argc, char** argv)
{
    State& state = impl_->state;
    state.started = Clock::now();
    for (int i = 1; i < argc; ++i) {
        const std::string value(argv[i]);
        if (value == "--help" || value == "-h") {
            PrintUsage();
            return 0;
        }
        if (value == "--version") {
            std::cout << "MacMR " << MACMR_VERSION << "\n";
            return 0;
        }
        if (value == "--profile" || value == "--report") {
            if (i + 1 >= argc) {
                std::cerr << "MacMR: " << value << " needs a value\n";
                return 1;
            }
            const fs::path argument(argv[++i]);
            (value == "--profile" ? state.options.profile : state.options.report) = argument;
            continue;
        }
        if (value == "--smoke-test") {
            state.options.smoke = true;
            continue;
        }
        if (value.rfind("-psn_", 0) == 0) {
            continue;
        }
        if (IsAppKitKey(value)) {
            ++i;
            continue;
        }
        if (value.size() > 1 && value[0] == '-') {
            std::cerr << "MacMR: unknown option " << value << "\n";
            PrintUsage();
            return 1;
        }
        std::error_code error;
        const fs::path absolute = fs::absolute(value, error);
        state.options.paths.push_back(error ? fs::path(value) : absolute);
    }

    @autoreleasepool {
        state.settingsFile = state.options.profile.empty()
                                 ? DefaultSettingsFile()
                                 : fs::absolute(state.options.profile) / "settings.ini";
        // The files are already in options.paths; without this AppKit would
        // also send them to application:openURLs: and open them twice.
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{@"NSTreatUnknownArgumentsAsOpen": @"NO"}];
        NSApplication* application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        impl_->controller = [[MmrController alloc] initWithState:&state];
        application.delegate = impl_->controller;
        [application activateIgnoringOtherApps:YES];
        [application run];
    }
    return state.result;
}

} // namespace macmr
