/************************************************************************
 *
 *  MacMR - PDF tabs
 *
 *  FILE:      AppPdf.mm
 *
 *  PURPOSE:   The controller's PDF half: showing a PDF tab with
 *             MmrPdfReader, its contents and pages in the sidebar, the find
 *             bar, going to pages and back, zoom and layout commands,
 *             rotation, passwords, links, the page menu, document details
 *             and the PDF smoke test.
 *
 *  Update:    2026.12 Split from MacmrApp.mm
 *
 ************************************************************************/

#include "AppShared.h"

#import <PDFKit/PDFKit.h>

#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <sstream>
#include <stdexcept>

namespace macmr::app {

// A PDF contents entry's fold, kept with the tab as the headings' are: "3"
// folded by the user, "+3" unfolded, against what the PDF asks for.
std::u16string PdfFoldKey(NSInteger index, bool unfolded)
{
    const std::string text = (unfolded ? "+" : "") + std::to_string(index);
    return std::u16string(text.begin(), text.end());
}

} // namespace macmr::app

@implementation MmrController (Pdf)

/*****************************************************************************
 * showPdfFind / pdfFind / pdfFindNext / closePdfFind
 *
 * The PDF's find bar. A short one-line selection becomes the search text,
 * as ⌘E does in other apps; otherwise the last text is searched again.
 *
 *****************************************************************************/
- (void)showPdfFind
{
    if (!findBarShown_) {
        findBarShown_ = YES;
        [self layoutViews];
    }
    NSString* selected = [pdfReader_.selectedText
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (selected.length != 0 && selected.length <= 200 &&
        [selected rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound) {
        findBar_.field.stringValue = selected;
    }
    [self pdfFind:findBar_.field.stringValue];
    [window_ makeFirstResponder:findBar_.field];
    [findBar_.field selectText:nil];
}

- (void)pdfFind:(NSString*)text
{
    if (!state_->pdf) {
        return;
    }
    if (![text isEqualToString:pdfReader_.findText ?: @""]) {
        [pdfReader_ find:text];
    }
    [self pdfFindChanged];
}

- (void)pdfFindNext:(BOOL)forward
{
    if (!state_->pdf) {
        return;
    }
    NSString* text = findBar_.field.stringValue;
    if (!findBarShown_ || text.length == 0) {
        [self showPdfFind];
        return;
    }
    if (![text isEqualToString:pdfReader_.findText ?: @""]) {
        [pdfReader_ find:text];
    } else {
        [pdfReader_ findNext:forward];
    }
    [self pdfFindChanged];
}

- (void)closePdfFind:(id)sender
{
    (void)sender;
    if (!findBarShown_) {
        return;
    }
    findBarShown_ = NO;
    [pdfReader_ clearFind];
    [self layoutViews];
    if (state_->pdf) {
        [window_ makeFirstResponder:pdfReader_.view];
    }
    [self pdfChanged];
}

// "3 of 12" in the bar while a search runs and after; the status line too.
- (void)pdfFindChanged
{
    NSString* text = pdfReader_.findText;
    const NSInteger count = pdfReader_.matchCount;
    NSString* result = @"";
    if (text.length != 0) {
        if (count == 0) {
            result = pdfReader_.searching ? @"Searching…" : @"Not found";
        } else {
            result = [NSString stringWithFormat:@"%ld of %ld%@", static_cast<long>(pdfReader_.matchIndex + 1),
                                                static_cast<long>(count), pdfReader_.searching ? @"+" : @""];
        }
    }
    [findBar_ setResult:result];
    findBar_.accessibilityValue = result;
}

/*****************************************************************************
 * goToPage
 *
 * Asks for a page: its number, from 1, or the label printed on it.
 *
 *****************************************************************************/
- (IBAction)goToPage:(id)sender
{
    (void)sender;
    if (!state_->pdf || window_.attachedSheet != nil) {
        return;
    }
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"Go to Page";
    alert.informativeText = [NSString stringWithFormat:@"A page number from 1 to %ld, or a page label.",
                                                       static_cast<long>(pdfReader_.pageCount)];
    [alert addButtonWithTitle:@"Go"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 200, 24)];
    field.stringValue = [NSString stringWithFormat:@"%ld", static_cast<long>(pdfReader_.pageIndex + 1)];
    field.accessibilityLabel = @"Page";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    __weak MmrController* weakSelf = self;
    [alert beginSheetModalForWindow:window_
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSAlertFirstButtonReturn) {
                          [weakSelf goToPageText:field.stringValue];
                      }
                  }];
}

// The page `text` names; false, with the reason in the status line, when
// it names none.
- (bool)goToPageText:(NSString*)text
{
    if (!state_->pdf) {
        return false;
    }
    NSString* trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    // A label first ("iv", "A-3"); a page whose label is a number is the
    // same as the number in all but odd files, which a label then wins.
    NSInteger page = [pdfReader_ pageForLabel:trimmed];
    if (page < 0) {
        page = core::ParsePageNumber(trimmed.UTF8String ?: "", pdfReader_.pageCount);
    }
    if (page < 0) {
        state_->status = "No page " + std::string(trimmed.UTF8String ?: "") + " in this PDF";
        [self redrawChrome];
        return false;
    }
    [pdfReader_ goToPage:page];
    [self pdfChanged];
    return true;
}

- (IBAction)goBack:(id)sender
{
    (void)sender;
    [pdfReader_ goBack];
}

- (IBAction)goForward:(id)sender
{
    (void)sender;
    [pdfReader_ goForward];
}

- (IBAction)previousPage:(id)sender
{
    (void)sender;
    [pdfReader_ previousPage];
}

- (IBAction)nextPage:(id)sender
{
    (void)sender;
    [pdfReader_ nextPage];
}

- (IBAction)firstPage:(id)sender
{
    (void)sender;
    [pdfReader_ firstPage];
}

- (IBAction)lastPage:(id)sender
{
    (void)sender;
    [pdfReader_ lastPage];
}

- (IBAction)rotateLeft:(id)sender
{
    (void)sender;
    [pdfReader_ rotateBy:-90];
    [self pdfChanged];
    [self save];
}

- (IBAction)rotateRight:(id)sender
{
    (void)sender;
    [pdfReader_ rotateBy:90];
    [self pdfChanged];
    [self save];
}

- (IBAction)fitPage:(id)sender
{
    (void)sender;
    [statusView_ stopTimer];
    [pdfReader_ fitPage];
    [self pdfChanged];
}

- (IBAction)pdfActualSize:(id)sender
{
    (void)sender;
    [self setTextScale:100];
}

// The menu item's tag is the MmrPdfLayout.
- (IBAction)choosePdfLayout:(id)sender
{
    const int layout = static_cast<int>(std::clamp<NSInteger>([sender tag], 0, 3));
    state_->view.pdfLayout = layout;
    pdfReader_.layout = static_cast<MmrPdfLayout>(layout);
    [self pdfChanged];
    [self save];
}

- (IBAction)toggleBook:(id)sender
{
    (void)sender;
    state_->view.pdfBook = !state_->view.pdfBook;
    pdfReader_.book = state_->view.pdfBook;
    [self pdfChanged];
    [self save];
}

- (IBAction)toggleDarkPages:(id)sender
{
    (void)sender;
    state_->view.pdfDarkPages = !state_->view.pdfDarkPages;
    pdfReader_.darkPages = state_->palette->dark && state_->view.pdfDarkPages;
    [self save];
}

- (IBAction)toggleAnnotations:(id)sender
{
    (void)sender;
    state_->view.pdfAnnotations = !state_->view.pdfAnnotations;
    pdfReader_.showsAnnotations = state_->view.pdfAnnotations;
    [self save];
}

// The sidebar shows the PDF's contents or its pages; it opens if hidden.
- (void)showPdfPages:(BOOL)pages
{
    state_->view.pdfThumbnails = pages;
    if (!state_->view.tocVisible) {
        state_->view.tocVisible = true;
    }
    [self layoutViews];
    [self followScroll];
    [self save];
}

- (IBAction)togglePdfPages:(id)sender
{
    (void)sender;
    [self showPdfPages:![self pdfShowsPages] || !state_->view.tocVisible];
}

- (IBAction)copyPageImage:(id)sender
{
    (void)sender;
    NSPasteboard* board = [NSPasteboard generalPasteboard];
    if ([pdfReader_ copyPageToPasteboard:board]) {
        state_->status = "Copied page " + std::to_string(pdfReader_.pageIndex + 1) + " as an image";
    }
    [self redrawChrome];
}

- (IBAction)lookUpSelection:(id)sender
{
    (void)sender;
    [pdfReader_ lookUpSelection];
}

// The selection in the default browser's search, as Search With Google.
- (IBAction)searchWeb:(id)sender
{
    (void)sender;
    NSString* text = [pdfReader_.selectedText
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) {
        return;
    }
    NSURLComponents* query = [NSURLComponents componentsWithString:@"https://www.google.com/search"];
    query.queryItems = @[[NSURLQueryItem queryItemWithName:@"q" value:text]];
    if (query.URL != nil) {
        [[NSWorkspace sharedWorkspace] openURL:query.URL];
    }
}

// Title, author, pages and the like, in a sheet.
- (IBAction)showDocumentInfo:(id)sender
{
    (void)sender;
    if (!state_->pdf || window_.attachedSheet != nil) {
        return;
    }
    NSMutableArray<NSArray<NSView*>*>* rows = [NSMutableArray array];
    for (NSArray<NSString*>* row in [pdfReader_ documentInfo]) {
        NSTextField* name = [NSTextField labelWithString:[row[0] stringByAppendingString:@":"]];
        name.font = SmallFont();
        name.textColor = NSColor.secondaryLabelColor;
        name.alignment = NSTextAlignmentRight;
        NSTextField* value = [NSTextField wrappingLabelWithString:row[1]];
        value.font = SmallFont();
        value.selectable = YES;
        value.preferredMaxLayoutWidth = 300;
        [rows addObject:@[name, value]];
    }
    NSGridView* grid = [NSGridView gridViewWithViews:rows];
    grid.rowSpacing = 4;
    grid.columnSpacing = 8;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    grid.frame = NSMakeRect(0, 0, 400, grid.fittingSize.height);
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = window_.title;
    alert.accessoryView = grid;
    [alert addButtonWithTitle:@"OK"];
    [alert beginSheetModalForWindow:window_ completionHandler:nil];
}

/*****************************************************************************
 * askPasswordFor
 *
 * The password sheet for a protected PDF, after its message is on the
 * page. The password is kept for this run only, never written anywhere.
 *
 *****************************************************************************/
- (void)askPasswordFor:(const fs::path&)path wrong:(bool)wrong
{
    if (state_->options.smoke || askingPassword_) {
        return;
    }
    askingPassword_ = YES;
    const fs::path file = path;
    __weak MmrController* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf showPasswordSheetFor:file wrong:wrong];
    });
}

- (void)showPasswordSheetFor:(const fs::path&)path wrong:(bool)wrong
{
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || tab->path != path || window_.attachedSheet != nil) {
        askingPassword_ = NO;
        return;
    }
    NSString* key = NsUtf8(path.string());
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = wrong ? @"Wrong password"
                              : [NSString stringWithFormat:@"“%@” is password protected",
                                                           NsUtf8(path.filename().string())];
    alert.informativeText = @"Enter the password to open this PDF. MacMR keeps it until it quits and never "
                            @"saves it.";
    [alert addButtonWithTitle:@"Open"];
    [alert addButtonWithTitle:@"Cancel"];
    NSSecureTextField* field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    field.accessibilityLabel = @"Password";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    const fs::path file = path;
    __weak MmrController* weakSelf = self;
    [alert beginSheetModalForWindow:window_
                  completionHandler:^(NSModalResponse response) {
                      [weakSelf passwordEntered:response == NSAlertFirstButtonReturn ? field.stringValue : nil
                                            key:key
                                           path:file];
                  }];
}

- (void)passwordEntered:(NSString*)password key:(NSString*)key path:(const fs::path&)path
{
    askingPassword_ = NO;
    const core::Tab* tab = state_->model.Current();
    if (password.length == 0 || tab == nullptr || tab->path != path) {
        return;
    }
    passwords_[key] = [password copy];
    [self loadCurrent:YES];
}

/*****************************************************************************
 * openPdfLink
 *
 * A link from a PDF page goes through the same checks as a Markdown link:
 * web and mail to the browser, Markdown and PDF files into tabs (a PDF at
 * the page the link names), pictures to their viewer, nothing else.
 *
 *****************************************************************************/
- (void)openPdfLink:(NSURL*)url page:(NSInteger)page
{
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || url == nil) {
        return;
    }
    NSString* target = url.scheme == nil ? url.relativeString : url.absoluteString;
    if (url.isFileURL) {
        // The path still percent-encoded, as a relative link is.
        NSString* full = url.absoluteURL.absoluteString;
        target = [full hasPrefix:@"file://"] ? [full substringFromIndex:7] : url.path;
        NSString* fragment = url.fragment;
        if (page < 0 && [fragment.lowercaseString hasPrefix:@"page="]) {
            page = [fragment substringFromIndex:5].integerValue - 1;
        }
        const NSRange hash = [target rangeOfString:@"#"];
        if (hash.location != NSNotFound) {
            target = [target substringToIndex:hash.location];
        }
    }
    const core::LinkAction action = core::ClassifyLink(U16(target), tab->path);
    if (action.kind == core::LinkKind::Anchor) {
        return;   // a PDF has no headings; its own links are followed by PDFKit
    }
    if (action.kind != core::LinkKind::Markdown) {
        [self openLink:U16(target)];
        return;
    }
    [self openMarkdownLink:action];
    const core::Tab* opened = state_->model.Current();
    if (page >= 0 && state_->pdf && opened != nullptr && opened->path == action.path) {
        [pdfReader_ goToPage:page];
        [self pdfChanged];
    }
}

/*****************************************************************************
 * pdfMenuFor
 *
 * The right-click menu on the pages: the selection's commands when text
 * is selected, then moving, zoom, rotation and the page's own commands.
 *
 *****************************************************************************/
- (NSMenu*)pdfMenuFor:(NSEvent*)event
{
    (void)event;
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    const auto add = [&](NSString* title, SEL action, id target) {
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
        item.target = target;
        [menu addItem:item];
        return item;
    };
    NSString* selected = [pdfReader_.selectedText
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (selected.length != 0) {
        NSString* shown = selected.length > 24 ? [[selected substringToIndex:24] stringByAppendingString:@"…"]
                                               : selected;
        shown = [shown stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        add(@"Copy", @selector(copy:), pdfReader_.view);
        add([NSString stringWithFormat:@"Look Up “%@”", shown], @selector(lookUpSelection:), self);
        add(@"Search with Google", @selector(searchWeb:), self);
        [menu addItem:[NSMenuItem separatorItem]];
    }
    add(@"Back", @selector(goBack:), self);
    add(@"Forward", @selector(goForward:), self);
    add(@"Go to Page…", @selector(goToPage:), self);
    [menu addItem:[NSMenuItem separatorItem]];
    add(@"Zoom In", @selector(zoomIn:), self);
    add(@"Zoom Out", @selector(zoomOut:), self);
    add(@"Fit Width", @selector(actualSize:), self);
    add(@"Fit Page", @selector(fitPage:), self);
    add(@"Actual Size", @selector(pdfActualSize:), self);
    [menu addItem:[NSMenuItem separatorItem]];
    add(@"Rotate Left", @selector(rotateLeft:), self);
    add(@"Rotate Right", @selector(rotateRight:), self);
    [menu addItem:[NSMenuItem separatorItem]];
    add(@"Find…", @selector(findAction:), self).tag = NSTextFinderActionShowFindInterface;
    add(@"Select All", @selector(selectAll:), pdfReader_.view);
    add(@"Copy Page as Image", @selector(copyPageImage:), self);
    add(@"Document Info", @selector(showDocumentInfo:), self);
    return menu;
}

/*****************************************************************************
 * showPdf
 *
 * A PDF tab's loadCurrent. The file is opened again only when it is not the
 * one shown, it changed on disk or `reload` asks; the stamp is taken first,
 * as Refresh does, so a file that fails is retried only once it changes.
 * Failures take the Markdown error path: message in the status line and on
 * the page.
 *
 *****************************************************************************/
- (void)showPdf:(core::Tab&)tab reload:(BOOL)reload
{
    try {
        const bool shown = state_->pdf && shownPdf_ == tab.path;
        if (!shown || reload || core::HasChanged(tab)) {
            const auto before = core::StampOf(tab.path);
            if (!before) {
                throw std::runtime_error("Cannot open this file.");
            }
            if (!tab.loaded) {
                tab.stamp = *before;
            }
            // A reload keeps the page being read, not the one last stored.
            const double page = shown ? pdfReader_.pageIndex : tab.scroll;
            if (!shown) {
                // The tab's own zoom; the reader carries it into the file.
                if (tab.pdfZoom == core::kPdfFitPage) {
                    [pdfReader_ fitPage];
                } else if (tab.pdfZoom > 0) {
                    [pdfReader_ zoomTo:tab.pdfZoom];
                } else {
                    [pdfReader_ fitWidth];
                }
            }
            NSString* key = NsUtf8(tab.path.string());
            NSString* password = passwords_[key];
            NSURL* url = [NSURL fileURLWithPath:key];
            BOOL locked = NO;
            // Opening resets the rotation and reports it through pdfChanged,
            // which would store 0 in the tab on a reload.
            const int rotation = tab.pdfRotation;
            NSString* failure = [pdfReader_ openURL:url page:std::lround(page) password:password locked:&locked];
            if (failure != nil) {
                if (locked) {
                    [passwords_ removeObjectForKey:key];
                    [self askPasswordFor:tab.path wrong:password.length != 0];
                }
                throw std::runtime_error(failure.UTF8String);
            }
            [pdfReader_ rotateBy:rotation];
            tab.pdfRotation = rotation;
            tab.stamp = *before;
            tab.loaded = true;
            shownPdf_ = tab.path;
            [self setPdfShown:true];
            [self rebuildPdfOutline];
            if (findBarShown_ && findBar_.field.stringValue.length != 0) {
                [pdfReader_ find:findBar_.field.stringValue];
            }
            [self layoutViews];
        }
        [self setPdfShown:true];
        [self pdfChanged];
        [self followScroll];
    } catch (const std::exception& error) {
        [self setPdfShown:false];
        state_->status = std::string(error.what()) + "  " + tab.path.string();
        [self showPlainText:NsUtf8(state_->status)];
        [self clearOutline];
    }
    [self redrawChrome];
}

/*****************************************************************************
 * setPdfShown
 *
 * Puts the PDF view in the reader's place or takes it away again. The
 * sidebar and the Markdown-only commands follow state_->pdf; hiding also
 * releases the document, so only the current tab's PDF is held.
 *
 *****************************************************************************/
- (void)setPdfShown:(bool)shown
{
    const bool changed = state_->pdf != shown;
    state_->pdf = shown;
    pdfReader_.view.hidden = !shown;
    readerScroll_.hidden = shown;
    if (!shown) {
        [pdfReader_ close];
        shownPdf_.clear();
        findBarShown_ = NO;
        if (pdfOutline_) {
            [self clearOutline];
        }
    }
    if (!changed) {
        return;
    }
    [statusView_ stopTimer];
    [self layoutViews];
    [chrome_ refreshToolTips];
    [window_ makeFirstResponder:shown ? pdfReader_.view : reader_];
}

// The status line for the PDF shown: page, page count and zoom. The tab
// keeps its zoom, a fit or a percentage, for the next time it is shown.
- (void)pdfChanged
{
    core::Tab* tab = state_->model.Current();
    if (!state_->pdf || tab == nullptr || !tab->pdf || shownPdf_ != tab->path) {
        return;
    }
    state_->pdfZoom = pdfReader_.zoomPercent;
    switch (pdfReader_.fit) {
    case MmrPdfFitWidth:
        tab->pdfZoom = core::kPdfFitWidth;
        break;
    case MmrPdfFitPage:
        tab->pdfZoom = core::kPdfFitPage;
        break;
    case MmrPdfFitNone:
        tab->pdfZoom = core::ClampPdfZoom(state_->pdfZoom);
        break;
    }
    tab->pdfRotation = pdfReader_.rotation;
    state_->status = core::PdfStatus(*tab, pdfReader_.pageIndex, pdfReader_.pageCount, state_->pdfZoom);
    [statusView_ setNeedsDisplay:YES];
}


/*****************************************************************************
 * rebuildPdfOutline
 *
 * The PDF's own contents in the same tree as the headings. Entries are
 * unfolded as the PDF asks, or as the user last left them.
 *
 *****************************************************************************/
- (void)rebuildPdfOutline
{
    core::Tab* tab = state_->model.Current();
    NSArray<MmrPdfOutlineEntry*>* entries = pdfReader_.outline;
    rebuilding_ = YES;
    pdfOutline_ = YES;
    [nodes_ removeAllObjects];
    [roots_ removeAllObjects];
    for (NSUInteger i = 0; i < entries.count; ++i) {
        MmrHeadingNode* node = [[MmrHeadingNode alloc] init];
        node.index = static_cast<NSInteger>(i);
        const NSInteger parent = entries[i].parent;
        if (parent >= 0 && static_cast<NSUInteger>(parent) < i) {
            MmrHeadingNode* owner = nodes_[static_cast<NSUInteger>(parent)];
            node.parent = owner;
            [owner.children addObject:node];
        } else {
            [roots_ addObject:node];
        }
        [nodes_ addObject:node];
    }
    [outline_ reloadData];
    for (MmrHeadingNode* node in nodes_) {
        if (node.children.count == 0 || tab == nullptr) {
            continue;
        }
        const bool folded = tab->collapsed.count(PdfFoldKey(node.index, false)) != 0;
        const bool unfolded = tab->collapsed.count(PdfFoldKey(node.index, true)) != 0;
        if (!folded && (unfolded || entries[static_cast<NSUInteger>(node.index)].open)) {
            [outline_ expandItem:node];
        }
    }
    [outline_ deselectAll:nil];
    rebuilding_ = NO;
}

// A PDF goes to its default app, or Preview when that is MacMR, for
// annotating, signing or filling in.
- (void)openPdfElsewhere:(const core::Tab&)tab
{
    NSWorkspace* workspace = [NSWorkspace sharedWorkspace];
    NSURL* file = [NSURL fileURLWithPath:NsUtf8(tab.path.string())];
    NSURL* bundle = [NSBundle mainBundle].bundleURL.URLByResolvingSymlinksInPath;
    NSURL* app = [workspace URLForApplicationToOpenURL:file];
    if (app == nil || (bundle != nil && [app.URLByResolvingSymlinksInPath.path isEqualToString:bundle.path])) {
        app = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.Preview"];
    }
    if (app == nil) {
        state_->status = "No app found for " + tab.path.string();
        [self redrawChrome];
        return;
    }
    NSWorkspaceOpenConfiguration* configuration = [NSWorkspaceOpenConfiguration configuration];
    [workspace openURLs:@[file] withApplicationAtURL:app configuration:configuration completionHandler:nil];
}

// The pages are shown when chosen, and always for a PDF without contents.
- (bool)pdfShowsPages
{
    return state_->view.pdfThumbnails || pdfReader_.outline.count == 0;
}

// The smoke test of a PDF tab: shown by PDFKit with its page in the
// status line and its sidebar, one tab per file, zoom by the text size
// commands with the Markdown size untouched, fit width and fit page,
// the PDF commands enabled, pages and back, rotation kept with the tab,
// layouts, find, printing, copying a page, document details and the
// thumbnails. Settings it changes are put back.
- (std::string)smokeTestPdf
{
    core::Tab* tab = state_->model.Current();
    if (!state_->pdf || shownPdf_ != tab->path || pdfReader_.view.hidden || pdfReader_.pageCount < 1) {
        throw std::runtime_error("PDF not shown.");
    }
    if (state_->status.find("  |  Page ") == std::string::npos ||
        sidebar_.hidden != !state_->view.tocVisible) {
        throw std::runtime_error("PDF status or layout wrong.");
    }
    const size_t initialCount = state_->model.tabs.size();
    const fs::path path = tab->path;
    [self openPaths:std::vector<fs::path>{path}];
    if (state_->model.tabs.size() != initialCount || !state_->pdf) {
        throw std::runtime_error("Duplicate file tab.");
    }
    const int markdownZoom = state_->zoom;
    [self setTextScale:146];
    if (pdfReader_.zoomPercent != 146 || state_->pdfZoom != 146 || pdfReader_.fitsWidth ||
        state_->zoom != markdownZoom || state_->status.find("146%") == std::string::npos ||
        tab->pdfZoom != 146) {
        throw std::runtime_error("PDF zoom failed.");
    }
    [self zoomIn:nil];
    if (pdfReader_.zoomPercent != 150) {
        throw std::runtime_error("PDF zoom step failed.");
    }
    [self fitPage:nil];
    if (pdfReader_.fit != MmrPdfFitPage || tab->pdfZoom != core::kPdfFitPage) {
        throw std::runtime_error("PDF fit page failed.");
    }
    [self actualSize:nil];
    if (!pdfReader_.fitsWidth || pdfReader_.zoomPercent > 200 || tab->pdfZoom != core::kPdfFitWidth) {
        throw std::runtime_error("PDF fit width failed.");
    }

    const struct {
        SEL action;
        NSInteger tag;
    } commands[] = {{@selector(findAction:), NSTextFinderActionShowFindInterface},
                    {@selector(printDocument:), 0},
                    {@selector(editExternally:), 0},
                    {@selector(toggleContents:), 0},
                    {@selector(goToPage:), 0},
                    {@selector(rotateRight:), 0},
                    {@selector(fitPage:), 0},
                    {@selector(choosePdfLayout:), MmrPdfLayoutTwoContinuous},
                    {@selector(copyPageImage:), 0},
                    {@selector(showDocumentInfo:), 0},
                    {@selector(togglePdfPages:), 0}};
    for (const auto& command : commands) {
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"" action:command.action keyEquivalent:@""];
        item.tag = command.tag;
        if (![self validateMenuItem:item]) {
            throw std::runtime_error(std::string("PDF command disabled: ") + sel_getName(command.action));
        }
    }

    const NSInteger pages = pdfReader_.pageCount;
    if (pages > 1) {
        [self firstPage:nil];
        [self goToPageText:[NSString stringWithFormat:@"%ld", static_cast<long>(pages)]];
        if (pdfReader_.pageIndex != pages - 1 || !pdfReader_.canGoBack) {
            throw std::runtime_error("Go to page failed.");
        }
        [self goBack:nil];
        if (pdfReader_.pageIndex != 0 || !pdfReader_.canGoForward) {
            throw std::runtime_error("PDF back failed.");
        }
        [self goForward:nil];
        [self previousPage:nil];
        if (pdfReader_.pageIndex != pages - 2) {
            throw std::runtime_error("PDF previous page failed.");
        }
        [self firstPage:nil];
    }
    if ([self goToPageText:@"no such page"] || state_->status.find("No page") == std::string::npos) {
        throw std::runtime_error("A bad page number was accepted.");
    }

    [self rotateRight:nil];
    if (pdfReader_.rotation != 90 || tab->pdfRotation != 90) {
        throw std::runtime_error("PDF rotation failed.");
    }
    [self reload:nil];
    if (pdfReader_.rotation != 90 || tab->pdfRotation != 90) {
        throw std::runtime_error("PDF rotation lost on reload.");
    }
    [self rotateLeft:nil];
    if (pdfReader_.rotation != 0 || tab->pdfRotation != 0) {
        throw std::runtime_error("PDF rotation back failed.");
    }

    const int layout = state_->view.pdfLayout;
    NSMenuItem* choice = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(choosePdfLayout:) keyEquivalent:@""];
    choice.tag = MmrPdfLayoutTwoContinuous;
    [self choosePdfLayout:choice];
    if (pdfReader_.layout != MmrPdfLayoutTwoContinuous || state_->view.pdfLayout != MmrPdfLayoutTwoContinuous) {
        throw std::runtime_error("PDF layout failed.");
    }
    choice.tag = layout;
    [self choosePdfLayout:choice];

    NSString* text = static_cast<PDFView*>(pdfReader_.view).document.string;
    NSString* word = nil;
    for (NSString* part in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (part.length >= 3) {
            word = part;
            break;
        }
    }
    std::string find = "no_text";
    if (word != nil) {
        [self showPdfFind];
        if (!findBarShown_ || findBar_.hidden) {
            throw std::runtime_error("PDF find bar not shown.");
        }
        [self pdfFind:word];
        for (int i = 0; i < 500 && pdfReader_.searching; ++i) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        if (pdfReader_.matchCount < 1 || pdfReader_.matchIndex < 0) {
            throw std::runtime_error("PDF find failed.");
        }
        [self closePdfFind:nil];
        if (findBarShown_ || pdfReader_.matchCount != 0) {
            throw std::runtime_error("PDF find bar not closed.");
        }
        find = "pass";
    }

    NSString* printed = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                                    [NSString stringWithFormat:@"macmr-smoke-%d.pdf", getpid()]];
    NSPrintInfo* info = [[NSPrintInfo alloc] initWithDictionary:@{
        NSPrintJobDisposition: NSPrintSaveJob, NSPrintJobSavingURL: [NSURL fileURLWithPath:printed]}];
    NSPrintOperation* operation = [pdfReader_ printOperationWithInfo:info];
    operation.showsPrintPanel = NO;
    operation.showsProgressPanel = NO;
    const BOOL printOk = operation != nil && [operation runOperation];
    PDFDocument* paper = printOk ? [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:printed]] : nil;
    const NSInteger printedPages = paper != nil ? static_cast<NSInteger>(paper.pageCount) : 0;
    [[NSFileManager defaultManager] removeItemAtPath:printed error:nil];
    if (printedPages != pages) {
        throw std::runtime_error("PDF printing failed.");
    }

    NSPasteboard* pasteboard = [NSPasteboard pasteboardWithUniqueName];
    const BOOL copied = [pdfReader_ copyPageToPasteboard:pasteboard] &&
                        [pasteboard dataForType:NSPasteboardTypePNG].length != 0;
    [pasteboard releaseGlobally];
    if (!copied) {
        throw std::runtime_error("Copy page failed.");
    }
    if ([pdfReader_ documentInfo].count < 3) {
        throw std::runtime_error("Document info failed.");
    }

    const bool thumbnails = state_->view.pdfThumbnails;
    const bool toc = state_->view.tocVisible;
    [self showPdfPages:YES];
    if (thumbnails_ == nil || thumbnails_.hidden || !outlineScroll_.hidden || sidebar_.hidden) {
        throw std::runtime_error("PDF thumbnails not shown.");
    }
    [self showPdfPages:NO];
    if ([self pdfShowsPages] != (pdfReader_.outline.count == 0) ||
        outlineScroll_.hidden != (pdfReader_.outline.count == 0)) {
        throw std::runtime_error("PDF contents not shown.");
    }
    state_->view.pdfThumbnails = thumbnails;
    state_->view.tocVisible = toc;
    [self layoutViews];
    [self save];

    std::ostringstream report;
    report << "PASS\npdf_pages=" << pages << "\npdf_contents=" << pdfReader_.outline.count
           << "\nstartup_ms=" << state_->startupMs
           << "\nduplicate_tabs=pass\npdf_zoom=pass\npdf_fit_width=pass\npdf_fit_page=pass"
           << "\npdf_commands_on=pass\npdf_pages_and_back=" << (pages > 1 ? "pass" : "one_page")
           << "\npdf_rotation=pass\npdf_layout=pass\npdf_find=" << find
           << "\npdf_print=pass\npdf_copy_page=pass\npdf_info=pass\npdf_thumbnails=pass\n";
    return report.str();
}

@end
