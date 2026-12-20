/************************************************************************
 *
 *  MacMR - Application internals
 *
 *  FILE:      AppShared.h
 *
 *  PURPOSE:   What the parts of the Cocoa front end share: the State the
 *             views read, the drawing and string helpers, the views and
 *             the controller's interface and instance variables. The
 *             controller is MacmrApp.mm, its PDF half AppPdf.mm (a
 *             category), the views AppViews.mm.
 *
 *  Update:    2026.12 Split from MacmrApp.mm
 *
 ************************************************************************/

#pragma once

#import <Cocoa/Cocoa.h>

#include "PdfReader.h"

#include "core/MdDocument.h"
#include "core/Settings.h"
#include "core/TabModel.h"

#include <chrono>
#include <cstdint>
#include <filesystem>
#include <set>
#include <string>
#include <vector>

namespace fs = std::filesystem;
namespace core = macmr::core;

namespace macmr::app {

using Clock = std::chrono::steady_clock;

struct Options {
    fs::path profile;               // folder holding settings.ini, for tests
    fs::path report;                // smoke test result file
    bool smoke = false;
    std::vector<fs::path> paths;
};

// Everything the views read. MacmrApp owns it and it outlives the window,
// so the views hold a plain pointer, as msap's views hold its Document.
struct State {
    Options options;
    fs::path settingsFile;
    core::TabModel model;
    core::ViewState view;
    const core::Palette* palette = &core::PaletteFor(core::Theme::AyuDark);
    int zoom = 100;                 // percent, the text size shown; saved as TextScale
    int shownScale = 100;           // the slider, ahead of zoom while it is dragged
    bool pdf = false;               // a PDF tab is shown; the slider is its zoom
    int pdfZoom = 100;              // that PDF's zoom, never saved
    double wheelRemainder = 0;      // part steps from a precise wheel
    std::string status;
    double minimumTabWidth = 90;
    Clock::time_point started;
    double startupMs = 0;
    int result = 0;

    // The percentage the status line shows: the text size or the PDF zoom.
    int& Shown() { return pdf ? pdfZoom : shownScale; }
};

// Keys the menus cannot express: Ctrl+Tab, Cmd+digit, Cmd+Plus and the
// function keys of WinMDV's Key().
enum class KeyCommand {
    None, NextTab, PreviousTab, SelectTab, ZoomIn,
    FindNext, FindPrevious, Help, Reload, FocusToggle, CloseAbout
};

struct KeyAction {
    KeyCommand command = KeyCommand::None;
    int tab = 0;
};

constexpr CGFloat kUiFontSize = 13;
constexpr CGFloat kSmallFontSize = 11;
constexpr CGFloat kDividerWidth = 8;
constexpr unsigned short kTabKeyCode = 48;
constexpr unsigned short kEscapeKeyCode = 53;

constexpr CGFloat kFindBarHeight = 34;

NSString* NsUtf8(const std::string& text);
NSString* NsUtf16(const std::u16string& text);
std::u16string U16(NSString* text);
NSColor* Colour(std::uint32_t rgb);
NSRect NsRect(const core::Rect& rect);
NSFont* UiFont();
NSFont* SmallFont();
void DrawLabel(NSString* text, NSRect rect, NSFont* font, NSColor* colour, NSTextAlignment alignment);
void Fill(NSRect rect, std::uint32_t rgb);
std::uint32_t Mix(std::uint32_t base, std::uint32_t over, int percent);
void TrackMouse(NSView* view);
NSSize PixelSize(NSImage* image);
CGFloat MainScreenTop();
bool OnSomeScreen(NSRect frame);
NSString* WelcomeText();
NSString* HelpMarkup();
NSMenuItem* AddItem(NSMenu* menu, NSString* title, SEL action, NSString* key,
                    NSEventModifierFlags modifiers, id target, NSInteger tag = 0);
NSMenu* AddMenu(NSMenu* bar, NSString* title);
// ReaderLayout.mm: what the RTF cannot say. FitTables sizes each table's
// columns to their content within `width`; BoxCodeBlocks draws each code
// block as one filled box (a one cell table, so FitTables runs first).
// Both run after the RTF is read and the document's positions are located.
void FitTables(NSTextStorage* storage, CGFloat width);
void BoxCodeBlocks(NSTextStorage* storage, const core::Document& document, CGFloat zoom);
// The key a PDF contents entry's fold is kept under in Tab::collapsed.
std::u16string PdfFoldKey(NSInteger index, bool unfolded);
// AppEpub.mm: the installed-font check books are read with.
core::epub::FontCheck BookFontCheck();

} // namespace macmr::app

using namespace macmr::app;

@class MmrRootView, MmrChromeView, MmrSidebarView, MmrDividerView, MmrReaderView, MmrStatusView, MmrPdfFindBar;
@class MmrTranslator;

// One contents entry. `index` is the heading's place in the document, so a
// node maps straight back to Document::headings.
@interface MmrHeadingNode : NSObject
@property(nonatomic, assign) NSInteger index;
@property(nonatomic, weak) MmrHeadingNode* parent;
@property(nonatomic, strong) NSMutableArray<MmrHeadingNode*>* children;
@end

@interface MmrController : NSObject <NSApplicationDelegate, NSWindowDelegate,
                                     NSTextViewDelegate, NSOutlineViewDataSource,
                                     NSOutlineViewDelegate, NSMenuItemValidation>
- (instancetype)initWithState:(State*)state;
- (void)layoutViews;
- (void)runTool:(core::ToolCommand)command;
- (void)selectTab:(int)index;
- (void)closeTabAt:(int)index;
- (NSMenu*)menuForTab:(int)index;
- (void)resizeSidebar:(CGFloat)width;
- (void)sidebarResizeEnded;
- (NSDragOperation)dragOperationFor:(id<NSDraggingInfo>)info;
- (void)openDragged:(id<NSDraggingInfo>)info;
@end

// The controller's state, and the methods its parts call across files.
@interface MmrController () {
@package
    State* state_;
    NSWindow* window_;
    MmrRootView* root_;
    MmrChromeView* chrome_;
    MmrSidebarView* sidebar_;
    NSScrollView* outlineScroll_;
    NSOutlineView* outline_;
    MmrDividerView* divider_;
    NSScrollView* readerScroll_;
    MmrReaderView* reader_;
    // A text view built by hand does not own its storage; this reference
    // keeps the TextKit chain alive.
    NSTextStorage* storage_;
    // Chinese ⇄ English lookups over the reader (Translator.mm).
    MmrTranslator* translator_;
    MmrStatusView* statusView_;
    NSPanel* aboutPanel_;
    NSMutableArray<MmrHeadingNode*>* nodes_;   // every listed heading, in order
    NSMutableArray<MmrHeadingNode*>* roots_;
    NSTimer* checkTimer_;
    NSTimer* reflowTimer_;
    id keyMonitor_;
    // Files from open-document events that arrive before the window exists.
    std::vector<fs::path> pending_;
    // What the reader shows: the file and a hash of its RTF. A re-render
    // that produced the same RTF need not be parsed and laid out again.
    fs::path shownPath_;
    std::size_t shownHash_;
    // The PDF tab's viewer, over the reader while a PDF tab is current, and
    // the file it holds.
    MmrPdfReader* pdfReader_;
    fs::path shownPdf_;
    MmrPdfFindBar* findBar_;
    BOOL findBarShown_;
    // The PDF's page thumbnails in the sidebar, made on first use.
    NSView* thumbnails_;
    // The contents list holds the PDF's outline rather than headings.
    BOOL pdfOutline_;
    // Passwords of protected PDFs by path, for this run only; never saved.
    NSMutableDictionary<NSString*, NSString*>* passwords_;
    BOOL askingPassword_;
    // Decoded inline pictures by path, size and time, so a re-render or a
    // reflow does not read them again.
    NSCache<NSString*, NSImage*>* pictures_;
    // The window frame when neither zoomed nor full screen, which is what
    // the session stores, as WinMDV stores rcNormalPosition.
    NSRect normalFrame_;
    int layoutRows_;
    int lastTwips_;
    BOOL launched_;
    BOOL closing_;
    BOOL showingDocument_;
    // Set while the outline is changed by code, so the change is not taken
    // as the user's click or fold.
    BOOL rebuilding_;
    BOOL synchronizing_;
}
- (void)buildMenuBar;
- (void)buildWindowWithSettings:(const core::Settings&)settings;
- (void)applyTheme;
- (void)welcome;
- (void)loadCurrent:(BOOL)reload;
- (void)showDocument:(core::Tab&)tab;
- (BOOL)placePictures:(core::Tab&)tab;
- (NSImage*)pictureAt:(const fs::path&)path;
- (BOOL)attachPictures:(const core::Document&)document
                  path:(const fs::path&)path
                  book:(const core::epub::Book*)book
                    to:(NSTextStorage*)storage
                 width:(CGFloat)width
                  zoom:(CGFloat)zoom;
- (void)revealPosition:(long)position;
- (void)jumpToHeading:(size_t)index;
- (CGFloat)readerTextWidth;
- (void)showStale:(core::Tab&)tab;
- (CGFloat)scrollReaderTo:(CGFloat)y;
- (void)captureScroll;
- (void)rebuildOutline;
- (void)clearOutline;
- (void)showPlainText:(NSString*)text;
- (void)followScroll;
- (void)redrawChrome;
- (void)updateMinimumSize;
- (bool)isFullScreen;
- (void)revealWindow;
- (void)scheduleReflow:(NSTimeInterval)delay;
- (core::AddOutcome)addPath:(const fs::path&)path;
- (void)openPaths:(const std::vector<fs::path>&)paths;
- (void)openLink:(const std::u16string&)target;
- (void)openMarkdownLink:(const core::LinkAction&)action;
- (void)warnRefused;
- (void)showRefusedAlert:(NSString*)message;
- (void)installKeyMonitor;
- (void)save;
- (void)smokeTest;
- (IBAction)openFile:(id)sender;
- (IBAction)editExternally:(id)sender;
- (IBAction)reload:(id)sender;
- (IBAction)printDocument:(id)sender;
- (IBAction)toggleContents:(id)sender;
- (IBAction)switchTheme:(id)sender;
- (IBAction)showAbout:(id)sender;
- (IBAction)closeAbout:(id)sender;
- (IBAction)nextTab:(id)sender;
- (IBAction)previousTab:(id)sender;
- (IBAction)zoomIn:(id)sender;
- (IBAction)actualSize:(id)sender;
- (void)setTextScale:(int)percent;
- (void)wheelScale:(NSEvent*)event;
- (BOOL)commandWheel:(NSEvent*)event;
- (void)toggleFocus;
- (void)performFinderAction:(NSTextFinderAction)action;
- (void)checkFiles:(NSTimer*)timer;
- (void)reflow:(NSTimer*)timer;
@end

// The PDF half of the controller, in AppPdf.mm.
@interface MmrController (Pdf)
- (void)showPdfFind;
- (void)pdfFind:(NSString*)text;
- (void)pdfFindNext:(BOOL)forward;
- (void)closePdfFind:(id)sender;
- (void)pdfFindChanged;
- (IBAction)goToPage:(id)sender;
- (bool)goToPageText:(NSString*)text;
- (IBAction)goBack:(id)sender;
- (IBAction)goForward:(id)sender;
- (IBAction)previousPage:(id)sender;
- (IBAction)nextPage:(id)sender;
- (IBAction)firstPage:(id)sender;
- (IBAction)lastPage:(id)sender;
- (IBAction)rotateLeft:(id)sender;
- (IBAction)rotateRight:(id)sender;
- (IBAction)fitPage:(id)sender;
- (IBAction)pdfActualSize:(id)sender;
- (IBAction)choosePdfLayout:(id)sender;
- (IBAction)toggleBook:(id)sender;
- (IBAction)toggleDarkPages:(id)sender;
- (IBAction)toggleAnnotations:(id)sender;
- (void)showPdfPages:(BOOL)pages;
- (IBAction)togglePdfPages:(id)sender;
- (IBAction)copyPageImage:(id)sender;
- (IBAction)lookUpSelection:(id)sender;
- (IBAction)searchWeb:(id)sender;
- (IBAction)showDocumentInfo:(id)sender;
- (void)askPasswordFor:(const fs::path&)path wrong:(bool)wrong;
- (void)showPasswordSheetFor:(const fs::path&)path wrong:(bool)wrong;
- (void)passwordEntered:(NSString*)password key:(NSString*)key path:(const fs::path&)path;
- (void)openPdfLink:(NSURL*)url page:(NSInteger)page;
- (NSMenu*)pdfMenuFor:(NSEvent*)event;
- (void)showPdf:(core::Tab&)tab reload:(BOOL)reload;
- (void)setPdfShown:(bool)shown;
- (void)pdfChanged;
- (void)rebuildPdfOutline;
- (void)openPdfElsewhere:(const core::Tab&)tab;
- (bool)pdfShowsPages;
- (std::string)smokeTestPdf;
@end

// Books and the contents menu, in AppEpub.mm.
@interface MmrController (Epub)
- (NSImage*)pictureFor:(const std::u16string&)target path:(const fs::path&)path book:(const core::epub::Book*)book;
- (bool)jumpToBookLink:(const std::u16string&)target;
- (std::string)smokeTestBook:(const std::u16string&)text matched:(size_t)matched;
- (NSMenu*)contentsMenu;
- (bool)contentsCanFold;
- (IBAction)expandAllContents:(id)sender;
- (IBAction)collapseAllContents:(id)sender;
- (std::string)smokeTestContents;
@end

// ===== Views (AppViews.mm) =====

// The window's content view. Lays the panes out top-down, as WinMDV's
// Layout does in client coordinates, and accepts dropped files anywhere.
@interface MmrRootView : NSView
@property(nonatomic, weak) MmrController* controller;
@end

// Tab strip and toolbar, painted like WinMDV's Paint() from the rectangles
// core::LayoutTabs and core::LayoutToolbar compute.
@interface MmrChromeView : NSView <NSViewToolTipOwner>
@property(nonatomic, weak) MmrController* controller;
@property(nonatomic, assign) State* state;
- (void)refreshToolTips;
@end

// The contents pane: WinMDV's painted "CONTENTS" heading above the tree.
// For a PDF the heading is two choices, its contents or its pages.
@interface MmrSidebarView : NSView
@property(nonatomic, assign) State* state;
@property(nonatomic, weak) MmrController* controller;
@property(nonatomic, assign) BOOL pdfPages;      // the PDF's pages are shown
@property(nonatomic, assign) BOOL pdfContents;   // the PDF has contents
@end

// A contents row whose selection is a soft tint of the palette with an
// accent bar, not the system's blue, so the title keeps its own colour and
// stays readable in both themes.
@interface MmrOutlineRowView : NSTableRowView
@property(nonatomic, assign) State* state;
@end

// WinMDV's splitter: an 8 point bar that lights up while dragged or
// focused, and moves with the arrow keys, Home and End.
@interface MmrDividerView : NSView
@property(nonatomic, weak) MmrController* controller;
@property(nonatomic, assign) State* state;
@property(nonatomic, assign) BOOL dragging;
@end

// The reader. An NSTextView only so that dropped files reach the
// controller: a text view registers for drags itself, which would hide
// the root view's drop handling over most of the window.
@interface MmrReaderView : NSTextView
@property(nonatomic, weak) MmrController* controller;
- (BOOL)readerCaretVisible;
- (NSRect)readerCaretRect;
- (void)restartReaderCaret;
@end

// The status line along the bottom of the window: the status text at the
// left, WinMDV's text size control at the right.
@interface MmrStatusView : NSView <NSViewToolTipOwner>
@property(nonatomic, assign) State* state;
@property(nonatomic, weak) MmrController* controller;
- (void)stopTimer;
@end

// The find bar over a PDF, as the system one is over the Markdown reader:
// the search field, "3 of 12", previous and next, and Done. Typing searches
// after a pause; Return is the next match, Shift-Return the previous one
// and Esc closes the bar.
@interface MmrPdfFindBar : NSView <NSSearchFieldDelegate>
@property(nonatomic, weak) MmrController* controller;
@property(nonatomic, assign) State* state;
@property(nonatomic, readonly) NSSearchField* field;
- (void)setResult:(NSString*)text;
@end

// The page view for printing: the document in Ayu Light at 100 % on a
// white page, with the file name and page number at the foot of each page
// in place of AppKit's default title, date and page header and footer.
@interface MmrPrintView : NSTextView
@property(nonatomic, copy) NSString* footerName;
@end
