/************************************************************************
 *
 *  MacMR - PDF reader
 *
 *  FILE:      PdfReader.mm
 *
 *  PURPOSE:   MmrPdfReader (see PdfReader.h) on PDFKit's PDFView. PDFKit
 *             draws, selects, copies and follows links inside the
 *             document; this file adds the zoom rules, the contents list,
 *             find, rotation, dark pages and the rest the header lists.
 *
 *  Update:    2026.12 Created for PDF viewing
 *             2026.12 Contents, find, pages, layouts, rotation, print
 *
 ************************************************************************/

#import "PdfReader.h"

#import <PDFKit/PDFKit.h>

#include "core/PdfTitle.h"
#include "core/TabModel.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace core = macmr::core;

namespace {

constexpr CGFloat kMaxFitScale = 2.0;    // fitting the width never zooms past 200 %
constexpr CGFloat kPageMargin = 6;       // on every side, so pages are 12 points apart
constexpr NSInteger kMaxMatches = 5000;  // a search stops there; more is no help to read
constexpr CGFloat kDragThreshold = 4;    // points the mouse moves before a drag starts

// The outline items below `parent` as they are stored in the PDF.
std::vector<CGPDFDictionaryRef> OutlineItems(CGPDFDictionaryRef parent)
{
    std::vector<CGPDFDictionaryRef> items;
    CGPDFDictionaryRef item = nullptr;
    bool more = parent != nullptr && CGPDFDictionaryGetDictionary(parent, "First", &item);
    while (more && items.size() < core::kMaxContents && std::find(items.begin(), items.end(), item) == items.end()) {
        items.push_back(item);
        more = CGPDFDictionaryGetDictionary(item, "Next", &item);
    }
    return items;
}

// The title of an outline item that lost a byte, repaired; empty for others.
std::u16string RepairedTitle(CGPDFDictionaryRef item)
{
    CGPDFStringRef title = nullptr;
    if (!CGPDFDictionaryGetString(item, "Title", &title)) {
        return {};
    }
    return core::RestoredTitle({reinterpret_cast<const char*>(CGPDFStringGetBytePtr(title)), CGPDFStringGetLength(title)});
}

} // namespace

// ===== Contents entry =====

@interface MmrPdfOutlineEntry ()
@property(nonatomic, readwrite, copy) NSString* title;
@property(nonatomic, readwrite) NSInteger parent;
@property(nonatomic, readwrite) NSInteger page;
@property(nonatomic, readwrite) CGFloat top;
@property(nonatomic, readwrite) BOOL open;
@property(nonatomic, strong) PDFDestination* destination;
@end

@implementation MmrPdfOutlineEntry
@end

// ===== Document and pages =====

// The document's pages are MmrPdfPage, which can draw themselves dark. The
// flags are atomic: PDFKit draws pages on background threads.
@interface MmrPdfDocument : PDFDocument
@property(atomic) BOOL dark;
@property(atomic) BOOL plain;      // set while a page is copied: own colours
@property(atomic, copy) NSColor* darkBackground;
@end

@interface MmrPdfPage : PDFPage
@end

@implementation MmrPdfDocument

- (Class)pageClass
{
    return [MmrPdfPage class];
}

@end

@implementation MmrPdfPage

/*****************************************************************************
 * drawWithBox:toContext:
 *
 * Dark pages: the page is drawn on white, the result subtracted from white
 * (black text turns light, white paper black), then lightened to the
 * theme background so the paper matches the window rather than being pure
 * black. Pictures are inverted too, as in any reader's dark mode.
 *
 *****************************************************************************/
- (void)drawWithBox:(PDFDisplayBox)box toContext:(CGContextRef)context
{
    MmrPdfDocument* document = [self.document isKindOfClass:[MmrPdfDocument class]]
                                   ? static_cast<MmrPdfDocument*>(self.document)
                                   : nil;
    const BOOL dark = document != nil && document.dark && !document.plain;
    if (!dark) {
        [super drawWithBox:box toContext:context];
        return;
    }
    const CGRect area = CGContextGetClipBoundingBox(context);
    CGContextSaveGState(context);
    CGContextSetRGBFillColor(context, 1, 1, 1, 1);
    CGContextFillRect(context, area);
    CGContextRestoreGState(context);
    [super drawWithBox:box toContext:context];
    CGContextSaveGState(context);
    CGContextSetBlendMode(context, kCGBlendModeDifference);
    CGContextSetRGBFillColor(context, 1, 1, 1, 1);
    CGContextFillRect(context, area);
    NSColor* background = [document.darkBackground colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (background != nil) {
        CGContextSetBlendMode(context, kCGBlendModeLighten);
        CGContextSetRGBFillColor(context, background.redComponent, background.greenComponent,
                                 background.blueComponent, 1);
        CGContextFillRect(context, area);
    }
    CGContextRestoreGState(context);
}

@end

// ===== The view =====

@interface MmrPdfReader ()
- (void)handleMenu:(NSEvent*)event result:(NSMenu**)menu;
- (void)rememberPlace;
@end

// PDFView with the app's context menu, Home and End, the mouse's back and
// forward buttons, swipes, and dragging the selected text out.
@interface MmrPdfView : PDFView <NSDraggingSource>
@property(nonatomic, weak) MmrPdfReader* owner;
@end

@implementation MmrPdfView

- (NSMenu*)menuForEvent:(NSEvent*)event
{
    NSMenu* menu = nil;
    [self.owner handleMenu:event result:&menu];
    return menu != nil ? menu : [super menuForEvent:event];
}

- (void)keyDown:(NSEvent*)event
{
    const NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask &
                                       ~(NSEventModifierFlagFunction | NSEventModifierFlagNumericPad);
    NSString* keys = event.charactersIgnoringModifiers;
    const unichar key = keys.length != 0 ? [keys characterAtIndex:0] : 0;
    const bool plain = flags == 0;
    const bool command = flags == NSEventModifierFlagCommand;
    if ((plain && key == NSHomeFunctionKey) || (command && key == NSUpArrowFunctionKey)) {
        [self.owner firstPage];
        return;
    }
    if ((plain && key == NSEndFunctionKey) || (command && key == NSDownArrowFunctionKey)) {
        [self.owner lastPage];
        return;
    }
    [super keyDown:event];
}

// A link within the document is a jump that Back undoes.
- (void)performAction:(PDFAction*)action
{
    if ([action isKindOfClass:[PDFActionGoTo class]]) {
        [self.owner rememberPlace];
    }
    [super performAction:action];
}

- (void)otherMouseDown:(NSEvent*)event
{
    if (event.buttonNumber == 3) {
        [self.owner goBack];
    } else if (event.buttonNumber == 4) {
        [self.owner goForward];
    } else {
        [super otherMouseDown:event];
    }
}

- (void)swipeWithEvent:(NSEvent*)event
{
    if (event.deltaX > 0) {
        [self.owner goBack];
    } else if (event.deltaX < 0) {
        [self.owner goForward];
    } else {
        [super swipeWithEvent:event];
    }
}

// The point, in this view, lies on the selected text.
- (BOOL)selectionContains:(NSPoint)point
{
    PDFSelection* selection = self.currentSelection;
    if (selection.string.length == 0) {
        return NO;
    }
    PDFPage* page = [self pageForPoint:point nearest:NO];
    if (page == nil || ![selection.pages containsObject:page]) {
        return NO;
    }
    const NSPoint onPage = [self convertPoint:point toPage:page];
    for (PDFSelection* line in selection.selectionsByLine) {
        if ([line.pages containsObject:page] && NSPointInRect(onPage, [line boundsForPage:page])) {
            return YES;
        }
    }
    return NO;
}

/*****************************************************************************
 * mouseDown
 *
 * A press on the selection that moves becomes a drag of its text, as in a
 * text view. Any other press, and a press that is released without moving,
 * goes to PDFView: the release is put back on the queue for PDFView's own
 * mouse tracking to find.
 *
 *****************************************************************************/
- (void)mouseDown:(NSEvent*)event
{
    const NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    const NSPoint start = [self convertPoint:event.locationInWindow fromView:nil];
    if (event.clickCount != 1 || flags != 0 || ![self selectionContains:start]) {
        [super mouseDown:event];
        return;
    }
    while (true) {
        NSEvent* next = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if (next == nil) {
            return;
        }
        if (next.type == NSEventTypeLeftMouseUp) {
            [self.window postEvent:next atStart:YES];
            [super mouseDown:event];
            return;
        }
        const NSPoint at = [self convertPoint:next.locationInWindow fromView:nil];
        if (std::hypot(at.x - start.x, at.y - start.y) >= kDragThreshold) {
            [self dragSelection:event];
            return;
        }
    }
}

- (void)dragSelection:(NSEvent*)event
{
    NSString* text = self.currentSelection.string;
    NSPasteboardItem* item = [[NSPasteboardItem alloc] init];
    [item setString:text forType:NSPasteboardTypeString];
    NSDraggingItem* dragging = [[NSDraggingItem alloc] initWithPasteboardWriter:item];
    NSString* shown = text.length > 60 ? [[text substringToIndex:60] stringByAppendingString:@"…"] : text;
    shown = [shown stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSDictionary* attributes = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12],
        NSForegroundColorAttributeName: NSColor.labelColor,
    };
    const NSSize size = [shown sizeWithAttributes:attributes];
    NSImage* image = [NSImage imageWithSize:NSMakeSize(std::ceil(size.width) + 8, std::ceil(size.height) + 4)
                                    flipped:NO
                             drawingHandler:^BOOL(NSRect rect) {
                                 [[NSColor.textBackgroundColor colorWithAlphaComponent:0.8] setFill];
                                 NSRectFill(rect);
                                 [shown drawAtPoint:NSMakePoint(4, 2) withAttributes:attributes];
                                 return YES;
                             }];
    const NSPoint at = [self convertPoint:event.locationInWindow fromView:nil];
    [dragging setDraggingFrame:NSMakeRect(at.x, at.y - image.size.height, image.size.width, image.size.height)
                      contents:image];
    [self beginDraggingSessionWithItems:@[dragging] event:event source:self];
}

- (NSDragOperation)draggingSession:(NSDraggingSession*)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    (void)session;
    (void)context;
    return NSDragOperationCopy;
}

@end

// ===== Reader =====

@interface MmrPdfReader () <PDFViewDelegate, PDFDocumentDelegate>
@end

@implementation MmrPdfReader {
    MmrPdfView* pdf_;
    PDFThumbnailView* thumbnails_;
    MmrPdfFit fit_;
    BOOL adjusting_;   // our own scale change, not the user's
    CGFloat scale_;    // the fixed zoom while fit_ is MmrPdfFitNone
    int rotation_;
    NSURL* url_;
    NSString* password_;
    NSArray<MmrPdfOutlineEntry*>* outline_;
    std::vector<core::PdfPlace> places_;
    NSClipView* observedClip_;
    // The search. A generation number drops results of an older search
    // that were already on their way when it was replaced.
    NSString* findText_;
    NSMutableArray<PDFSelection*>* matches_;
    NSInteger matchIndex_;
    NSInteger findStartPage_;
    NSUInteger findGeneration_;
    BOOL searching_;
    PDFDocument* printing_;
    // Back and forward: the places jumped from, newest last. PDFView's own
    // history records opening a file and outlives the document, so it is
    // not used.
    NSMutableArray<PDFDestination*>* back_;
    NSMutableArray<PDFDestination*>* forward_;
    NSColor* thumbnailColour_;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    fit_ = MmrPdfFitWidth;
    scale_ = 1;
    matchIndex_ = -1;
    matches_ = [NSMutableArray array];
    back_ = [NSMutableArray array];
    forward_ = [NSMutableArray array];
    outline_ = @[];
    _showsAnnotations = YES;
    pdf_ = [[MmrPdfView alloc] initWithFrame:frame];
    pdf_.owner = self;
    pdf_.displayMode = kPDFDisplaySinglePageContinuous;
    pdf_.displayDirection = kPDFDisplayDirectionVertical;
    pdf_.displaysPageBreaks = YES;
    pdf_.pageBreakMargins = NSEdgeInsetsMake(kPageMargin, kPageMargin, kPageMargin, kPageMargin);
    pdf_.pageShadowsEnabled = YES;
    pdf_.displayBox = kPDFDisplayBoxCropBox;
    pdf_.autoScales = NO;
    pdf_.minScaleFactor = core::kMinPdfZoom / 100.0;
    pdf_.maxScaleFactor = core::kMaxPdfZoom / 100.0;
    // Dropped files go to the window, which opens them in tabs.
    pdf_.acceptsDraggedFiles = NO;
    [pdf_ unregisterDraggedTypes];
    pdf_.delegate = self;
    pdf_.hidden = YES;
    pdf_.accessibilityLabel = @"PDF pages";
    NSNotificationCenter* centre = [NSNotificationCenter defaultCenter];
    [centre addObserver:self selector:@selector(pageChanged:) name:PDFViewPageChangedNotification object:pdf_];
    [centre addObserver:self selector:@selector(scaleChanged:) name:PDFViewScaleChangedNotification object:pdf_];
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [pdf_.document cancelFindString];
    pdf_.document.delegate = nil;
    pdf_.delegate = nil;
}

- (NSView*)view
{
    return pdf_;
}

- (NSView*)thumbnailView
{
    if (thumbnails_ == nil) {
        thumbnails_ = [[PDFThumbnailView alloc] initWithFrame:NSZeroRect];
        thumbnails_.PDFView = pdf_;
        thumbnails_.thumbnailSize = NSMakeSize(140, 180);
        thumbnails_.maximumNumberOfColumns = 1;
        thumbnails_.allowsMultipleSelection = NO;
        thumbnails_.allowsDragging = NO;
        thumbnails_.accessibilityLabel = @"Page thumbnails";
        if (thumbnailColour_ != nil) {
            thumbnails_.backgroundColor = thumbnailColour_;
        }
    }
    return thumbnails_;
}

- (MmrPdfDocument*)document
{
    return [pdf_.document isKindOfClass:[MmrPdfDocument class]] ? static_cast<MmrPdfDocument*>(pdf_.document)
                                                                : nil;
}

- (NSInteger)indexOf:(PDFPage*)page
{
    PDFDocument* document = pdf_.document;
    if (document == nil || page == nil) {
        return -1;
    }
    const NSUInteger index = [document indexForPage:page];
    return index == NSNotFound ? -1 : static_cast<NSInteger>(index);
}

- (NSInteger)pageIndex
{
    return std::max<NSInteger>(0, [self indexOf:pdf_.currentPage]);
}

- (NSInteger)pageCount
{
    return pdf_.document != nil ? static_cast<NSInteger>(pdf_.document.pageCount) : 0;
}

- (int)zoomPercent
{
    return static_cast<int>(std::lround(pdf_.scaleFactor * 100));
}

- (MmrPdfFit)fit
{
    return fit_;
}

- (BOOL)fitsWidth
{
    return fit_ == MmrPdfFitWidth;
}

- (int)rotation
{
    return rotation_;
}

- (NSArray<MmrPdfOutlineEntry*>*)outline
{
    return outline_;
}

- (NSString*)selectedText
{
    NSString* text = pdf_.currentSelection.string;
    return text.length != 0 ? text : nil;
}

- (BOOL)canGoBack
{
    return back_.count != 0;
}

- (BOOL)canGoForward
{
    return forward_.count != 0;
}

- (NSString*)findText
{
    return findText_;
}

- (NSInteger)matchCount
{
    return static_cast<NSInteger>(matches_.count);
}

- (NSInteger)matchIndex
{
    return matchIndex_;
}

- (BOOL)searching
{
    return searching_;
}

// ===== Opening =====

/*****************************************************************************
 * openURL
 *
 * A PDF with only an owner password opens unlocked; one that needs a
 * password to read opens with the right one, and is refused without it,
 * as is one PDFKit cannot parse or that has no pages. The layout and the
 * fit or zoom carry over; the rotation and the search do not.
 *
 *****************************************************************************/
- (NSString*)openURL:(NSURL*)url page:(NSInteger)page password:(NSString*)password locked:(BOOL*)locked
{
    if (locked != NULL) {
        *locked = NO;
    }
    MmrPdfDocument* document = [[MmrPdfDocument alloc] initWithURL:url];
    if (document != nil && document.isLocked) {
        if (password.length == 0 || ![document unlockWithPassword:password]) {
            if (locked != NULL) {
                *locked = YES;
            }
            return password.length == 0 ? @"This PDF is password protected." : @"Wrong password for this PDF.";
        }
    }
    if (document == nil || document.pageCount == 0) {
        return @"Cannot open this PDF: the file is damaged or is not a PDF.";
    }
    [self clearFind];
    pdf_.document.delegate = nil;
    document.dark = _darkPages;
    document.darkBackground = _darkBackground;
    document.delegate = self;
    url_ = url;
    password_ = document.isEncrypted ? [password copy] : nil;
    rotation_ = 0;
    pdf_.document = document;
    [self applyAnnotations];
    [self buildOutline];
    [self applyZoom];
    [back_ removeAllObjects];
    [forward_ removeAllObjects];
    [self showPage:page];
    [self observeScrolling];
    [self lockForms];
    [self notify];
    return nil;
}

- (NSString*)openURL:(NSURL*)url page:(NSInteger)page
{
    return [self openURL:url page:page password:nil locked:NULL];
}

- (void)close
{
    [self clearFind];
    pdf_.document.delegate = nil;
    pdf_.document = nil;
    url_ = nil;
    password_ = nil;
    outline_ = @[];
    places_.clear();
    rotation_ = 0;
    [back_ removeAllObjects];
    [forward_ removeAllObjects];
}

// Scrolling within a page posts no page change; the clip view's bounds
// tell the contents when to follow.
- (void)observeScrolling
{
    NSClipView* clip = pdf_.documentView.enclosingScrollView.contentView;
    if (clip == observedClip_) {
        return;
    }
    NSNotificationCenter* centre = [NSNotificationCenter defaultCenter];
    if (observedClip_ != nil) {
        [centre removeObserver:self name:NSViewBoundsDidChangeNotification object:observedClip_];
    }
    observedClip_ = clip;
    if (clip != nil) {
        clip.postsBoundsChangedNotifications = YES;
        [centre addObserver:self selector:@selector(clipScrolled:) name:NSViewBoundsDidChangeNotification object:clip];
    }
}

- (void)clipScrolled:(NSNotification*)notification
{
    (void)notification;
    if (self.scrolled != nil) {
        self.scrolled();
    }
}

// ===== Contents =====

/*****************************************************************************
 * buildOutline
 *
 * The PDF's outline flattened parents first, as the sidebar wants it,
 * stopping at 2000 entries as the Markdown contents does. An entry's place
 * comes from its destination or, failing that, its go-to action. PDFKit
 * misreads titles that lost a byte, so those are read from the file itself.
 *
 *****************************************************************************/
- (void)buildOutline
{
    NSMutableArray<MmrPdfOutlineEntry*>* entries = [NSMutableArray array];
    places_.clear();
    PDFDocument* document = pdf_.document;
    PDFOutline* root = document.outlineRoot;
    if (root != nil) {
        CGPDFDictionaryRef catalog = CGPDFDocumentGetCatalog(document.documentRef);
        CGPDFDictionaryRef stored = nullptr;
        if (catalog != nullptr) {
            CGPDFDictionaryGetDictionary(catalog, "Outlines", &stored);
        }
        [self addChildrenOf:root stored:stored parent:-1 into:entries];
    }
    outline_ = entries;
}

// `stored` is the same node in the file, null when it is not known.
- (void)addChildrenOf:(PDFOutline*)node
               stored:(CGPDFDictionaryRef)stored
               parent:(NSInteger)parent
                 into:(NSMutableArray<MmrPdfOutlineEntry*>*)entries
{
    std::vector<CGPDFDictionaryRef> items = OutlineItems(stored);
    if (items.size() != node.numberOfChildren) {
        items.clear();
    }
    for (NSUInteger i = 0; i < node.numberOfChildren && entries.count < core::kMaxContents; ++i) {
        PDFOutline* child = [node childAtIndex:i];
        if (child == nil) {
            continue;
        }
        PDFDestination* destination = child.destination;
        if (destination == nil && [child.action isKindOfClass:[PDFActionGoTo class]]) {
            destination = static_cast<PDFActionGoTo*>(child.action).destination;
        }
        MmrPdfOutlineEntry* entry = [[MmrPdfOutlineEntry alloc] init];
        NSString* label = child.label;
        const std::u16string repaired = i < items.size() ? RepairedTitle(items[i]) : std::u16string();
        if (!repaired.empty()) {
            label = [NSString stringWithCharacters:reinterpret_cast<const unichar*>(repaired.data()) length:repaired.size()];
        }
        label = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        entry.title = label.length != 0 ? label : @"(untitled)";
        entry.parent = parent;
        entry.destination = destination;
        entry.page = [self indexOf:destination.page];
        entry.top = 0;
        if (destination.page != nil) {
            const NSRect bounds = [destination.page boundsForBox:pdf_.displayBox];
            const CGFloat y = destination.point.y;
            entry.top = y >= kPDFDestinationUnspecifiedValue || !std::isfinite(y) ? NSMaxY(bounds) : y;
        }
        entry.open = child.isOpen;
        const NSInteger index = static_cast<NSInteger>(entries.count);
        [entries addObject:entry];
        places_.push_back(core::PdfPlace{static_cast<long>(entry.page), entry.top});
        if (child.numberOfChildren != 0) {
            [self addChildrenOf:child stored:(i < items.size() ? items[i] : nullptr) parent:index into:entries];
        }
    }
}

- (void)goToOutlineEntry:(NSInteger)index
{
    if (index < 0 || static_cast<NSUInteger>(index) >= outline_.count) {
        return;
    }
    PDFDestination* destination = outline_[static_cast<NSUInteger>(index)].destination;
    if (destination.page != nil) {
        [self rememberPlace];
        [pdf_ goToDestination:destination];
    }
}

// The place at the top of the window: a little below the top edge, in the
// middle, on the page nearest there.
- (NSInteger)currentOutlineEntry
{
    if (places_.empty() || pdf_.document == nil) {
        return -1;
    }
    const NSRect bounds = pdf_.bounds;
    const NSPoint probe = NSMakePoint(NSMidX(bounds), pdf_.isFlipped ? NSMinY(bounds) + 12 : NSMaxY(bounds) - 12);
    PDFPage* page = [pdf_ pageForPoint:probe nearest:YES];
    const NSInteger index = [self indexOf:page];
    if (index < 0) {
        return -1;
    }
    const NSPoint onPage = [pdf_ convertPoint:probe toPage:page];
    return core::PdfEntryAt(places_, core::PdfPlace{static_cast<long>(index), onPage.y});
}

// ===== Pages =====

- (BOOL)goToPage:(NSInteger)index
{
    if (pdf_.document != nil) {
        [self rememberPlace];
    }
    return [self showPage:index];
}

// goToPage without a history entry, for opening a file.
- (BOOL)showPage:(NSInteger)index
{
    PDFDocument* document = pdf_.document;
    if (document == nil || document.pageCount == 0) {
        return NO;
    }
    const NSInteger last = static_cast<NSInteger>(document.pageCount) - 1;
    PDFPage* target = [document pageAtIndex:static_cast<NSUInteger>(std::clamp<NSInteger>(index, 0, last))];
    if (target == nil) {
        return NO;
    }
    [pdf_ goToPage:target];
    return index >= 0 && index <= last;
}

- (NSInteger)pageForLabel:(NSString*)label
{
    NSString* wanted = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    PDFDocument* document = pdf_.document;
    if (wanted.length == 0 || document == nil) {
        return -1;
    }
    for (NSUInteger i = 0; i < document.pageCount; ++i) {
        NSString* own = [document pageAtIndex:i].label;
        if (own != nil && [own caseInsensitiveCompare:wanted] == NSOrderedSame) {
            return static_cast<NSInteger>(i);
        }
    }
    return -1;
}

// The place being read joins the back list and the forward list is
// dropped, as a browser does on following a link. At most 100 are kept.
- (void)rememberPlace
{
    PDFDestination* here = pdf_.currentDestination;
    if (here.page == nil) {
        return;
    }
    [back_ addObject:here];
    if (back_.count > 100) {
        [back_ removeObjectAtIndex:0];
    }
    [forward_ removeAllObjects];
}

- (void)step:(NSMutableArray<PDFDestination*>*)from to:(NSMutableArray<PDFDestination*>*)to
{
    PDFDestination* target = from.lastObject;
    if (target == nil) {
        return;
    }
    [from removeLastObject];
    PDFDestination* here = pdf_.currentDestination;
    if (here.page != nil) {
        [to addObject:here];
    }
    [pdf_ goToDestination:target];
    [self notify];
}

- (void)goBack
{
    [self step:back_ to:forward_];
}

- (void)goForward
{
    [self step:forward_ to:back_];
}

- (void)previousPage
{
    if (pdf_.canGoToPreviousPage) {
        [pdf_ goToPreviousPage:nil];
    }
}

- (void)nextPage
{
    if (pdf_.canGoToNextPage) {
        [pdf_ goToNextPage:nil];
    }
}

- (void)firstPage
{
    if (pdf_.document != nil) {
        [self goToPage:0];
    }
}

- (void)lastPage
{
    if (pdf_.document != nil) {
        [self goToPage:self.pageCount - 1];
    }
}

/*****************************************************************************
 * rotateBy
 *
 * Turns the pages of the document in memory only; the file is never
 * written. The page being read stays in view and a fit is redone, since
 * a turned page has its width and height swapped.
 *
 *****************************************************************************/
- (void)rotateBy:(int)degrees
{
    PDFDocument* document = pdf_.document;
    const int turn = core::NormalRotation(degrees);
    if (document == nil || turn == 0) {
        return;
    }
    PDFPage* current = pdf_.currentPage;
    for (NSUInteger i = 0; i < document.pageCount; ++i) {
        PDFPage* page = [document pageAtIndex:i];
        page.rotation = core::NormalRotation(page.rotation + turn);
    }
    rotation_ = core::NormalRotation(rotation_ + turn);
    [pdf_ layoutDocumentView];
    [self applyZoom];
    if (current != nil) {
        [pdf_ goToPage:current];
    }
    [self notify];
}

// ===== Zoom and layout =====

- (void)setFrame:(NSRect)frame
{
    pdf_.frame = frame;
    if (fit_ != MmrPdfFitNone) {
        [self applyZoom];
    }
}

- (void)zoomTo:(int)percent
{
    fit_ = MmrPdfFitNone;
    scale_ = core::ClampPdfZoom(percent) / 100.0;
    [self applyZoom];
    [self notify];
}

- (void)fitWidth
{
    fit_ = MmrPdfFitWidth;
    [self applyZoom];
    [self notify];
}

- (void)fitPage
{
    fit_ = MmrPdfFitPage;
    [self applyZoom];
    [self notify];
}

- (void)setBackgroundColour:(NSColor*)colour
{
    pdf_.backgroundColor = colour;
}

- (void)setThumbnailBackgroundColour:(NSColor*)colour
{
    thumbnailColour_ = [colour copy];
    thumbnails_.backgroundColor = colour;
}

- (void)setLayout:(MmrPdfLayout)layout
{
    static const PDFDisplayMode kModes[] = {kPDFDisplaySinglePageContinuous, kPDFDisplaySinglePage,
                                            kPDFDisplayTwoUpContinuous, kPDFDisplayTwoUp};
    const MmrPdfLayout clamped = static_cast<MmrPdfLayout>(std::clamp<NSInteger>(layout, 0, 3));
    if (clamped == _layout && pdf_.displayMode == kModes[clamped]) {
        return;
    }
    _layout = clamped;
    PDFPage* current = pdf_.currentPage;
    pdf_.displayMode = kModes[clamped];
    [self applyZoom];
    if (current != nil) {
        [pdf_ goToPage:current];
    }
    [self notify];
}

- (void)setBook:(BOOL)book
{
    if (book == _book) {
        return;
    }
    _book = book;
    PDFPage* current = pdf_.currentPage;
    pdf_.displaysAsBook = book;
    [self applyZoom];
    if (current != nil) {
        [pdf_ goToPage:current];
    }
}

/*****************************************************************************
 * fitScale
 *
 * The scale that fits the width, or the whole page, of the current page
 * (two of them side by side in a two page layout) in the view, allowing
 * for the page margins and a scroller that takes room. A turned page
 * counts with its width and height swapped.
 *
 *****************************************************************************/
- (CGFloat)fitScale:(MmrPdfFit)fit
{
    PDFDocument* document = pdf_.document;
    PDFPage* page = pdf_.currentPage != nil ? pdf_.currentPage : [document pageAtIndex:0];
    if (page == nil) {
        return 1;
    }
    NSSize size = [page boundsForBox:pdf_.displayBox].size;
    if (page.rotation % 180 != 0) {
        std::swap(size.width, size.height);
    }
    const bool two = _layout == MmrPdfLayoutTwo || _layout == MmrPdfLayoutTwoContinuous;
    const bool continuous = _layout == MmrPdfLayoutSingleContinuous || _layout == MmrPdfLayoutTwoContinuous;
    const CGFloat across = two ? 2 : 1;
    CGFloat scroller = 0;
    if (continuous && NSScroller.preferredScrollerStyle == NSScrollerStyleLegacy) {
        scroller = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
    }
    const CGFloat width = std::max<CGFloat>(1, NSWidth(pdf_.bounds) - scroller - across * 2 * kPageMargin);
    const CGFloat height = std::max<CGFloat>(1, NSHeight(pdf_.bounds) - 2 * kPageMargin);
    const CGFloat byWidth = width / std::max<CGFloat>(1, across * size.width);
    if (fit == MmrPdfFitWidth) {
        return std::min(byWidth, kMaxFitScale);
    }
    return std::min(byWidth, height / std::max<CGFloat>(1, size.height));
}

- (void)applyZoom
{
    if (pdf_.document == nil) {
        return;
    }
    adjusting_ = YES;
    pdf_.autoScales = NO;
    const CGFloat scale = fit_ == MmrPdfFitNone ? scale_ : [self fitScale:fit_];
    pdf_.scaleFactor = std::clamp<CGFloat>(scale, pdf_.minScaleFactor, pdf_.maxScaleFactor);
    adjusting_ = NO;
}

- (void)notify
{
    if (self.changed != nil) {
        self.changed();
    }
}

- (void)pageChanged:(NSNotification*)notification
{
    (void)notification;
    [self lockForms];
    [self notify];
}

// A pinch or PDFView's own commands set a fixed zoom, which then sticks.
- (void)scaleChanged:(NSNotification*)notification
{
    (void)notification;
    if (!adjusting_ && pdf_.document != nil) {
        fit_ = MmrPdfFitNone;
        scale_ = pdf_.scaleFactor;
    }
    [self notify];
}

// ===== Look of the pages =====

- (void)setDarkPages:(BOOL)darkPages
{
    if (darkPages == _darkPages) {
        return;
    }
    _darkPages = darkPages;
    self.document.dark = darkPages;
    [self redrawPages];
}

- (void)setDarkBackground:(NSColor*)darkBackground
{
    _darkBackground = [darkBackground copy];
    self.document.darkBackground = _darkBackground;
    if (_darkPages) {
        [self redrawPages];
    }
}

- (void)setShowsAnnotations:(BOOL)showsAnnotations
{
    if (showsAnnotations == _showsAnnotations) {
        return;
    }
    _showsAnnotations = showsAnnotations;
    [self applyAnnotations];
    [self redrawPages];
}

- (void)applyAnnotations
{
    PDFDocument* document = pdf_.document;
    for (NSUInteger i = 0; i < document.pageCount; ++i) {
        [document pageAtIndex:i].displaysAnnotations = _showsAnnotations;
    }
}

// MacMR only reads: the form fields on the pages in view are made
// read-only before they can be typed into. Pages further on are done as
// they come into view.
- (void)lockForms
{
    for (PDFPage* page in pdf_.visiblePages) {
        for (PDFAnnotation* annotation in page.annotations) {
            if ([annotation.type isEqualToString:PDFAnnotationSubtypeWidget] && !annotation.readOnly) {
                annotation.readOnly = YES;
            }
        }
    }
}

// PDFKit keeps drawn tiles; a change of how pages draw needs them redone.
// Showing the document again, at the same place and zoom, does that.
- (void)redrawPages
{
    PDFDocument* document = pdf_.document;
    if (document == nil) {
        return;
    }
    PDFDestination* place = pdf_.currentDestination;
    PDFSelection* selection = pdf_.currentSelection;
    NSArray<PDFSelection*>* highlights = pdf_.highlightedSelections;
    pdf_.document = nil;
    pdf_.document = document;
    [self applyZoom];
    if (place != nil) {
        [pdf_ goToDestination:place];
    }
    pdf_.highlightedSelections = highlights;
    if (selection != nil) {
        pdf_.currentSelection = selection;
    }
    [self observeScrolling];
}

// ===== Find =====

- (void)find:(NSString*)text
{
    PDFDocument* document = pdf_.document;
    [self clearFind];
    if (document == nil || text.length == 0) {
        [self findNotify];
        return;
    }
    findText_ = [text copy];
    findStartPage_ = self.pageIndex;
    searching_ = YES;
    [document beginFindString:text withOptions:NSCaseInsensitiveSearch];
    [self findNotify];
}

- (void)clearFind
{
    ++findGeneration_;
    PDFDocument* document = pdf_.document;
    if (searching_) {
        [document cancelFindString];
    }
    searching_ = NO;
    const BOOL showing = matchIndex_ >= 0;
    [matches_ removeAllObjects];
    matchIndex_ = -1;
    findText_ = nil;
    if (pdf_.highlightedSelections.count != 0) {
        pdf_.highlightedSelections = nil;
    }
    if (showing) {
        [pdf_ clearSelection];
    }
}

- (void)findNext:(BOOL)forward
{
    const NSInteger count = static_cast<NSInteger>(matches_.count);
    if (count == 0) {
        return;
    }
    const NSInteger from = matchIndex_ < 0 ? (forward ? -1 : 0) : matchIndex_;
    [self showMatch:((from + (forward ? 1 : -1)) % count + count) % count];
}

- (void)showMatch:(NSInteger)index
{
    if (index < 0 || static_cast<NSUInteger>(index) >= matches_.count) {
        return;
    }
    matchIndex_ = index;
    PDFSelection* match = matches_[static_cast<NSUInteger>(index)];
    pdf_.highlightedSelections = matches_;
    pdf_.currentSelection = match;
    [pdf_ goToSelection:match];
    [self findNotify];
}

- (void)findNotify
{
    if (self.findChanged != nil) {
        self.findChanged();
    }
}

// PDFDocumentDelegate. The search may report from another thread, so the
// results are taken on the main one, in the order they came.
- (void)didMatchString:(PDFSelection*)instance
{
    const NSUInteger generation = findGeneration_;
    PDFSelection* match = [instance copy];
    match.color = [NSColor.systemYellowColor colorWithAlphaComponent:0.6];
    __weak MmrPdfReader* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf addMatch:match generation:generation];
    });
}

- (void)documentDidEndDocumentFind:(NSNotification*)notification
{
    (void)notification;
    const NSUInteger generation = findGeneration_;
    __weak MmrPdfReader* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf endFind:generation];
    });
}

- (void)addMatch:(PDFSelection*)match generation:(NSUInteger)generation
{
    if (generation != findGeneration_ || !searching_) {
        return;
    }
    [matches_ addObject:match];
    // The first match from the page being read is shown as soon as found.
    if (matchIndex_ < 0 && [self indexOf:match.pages.firstObject] >= findStartPage_) {
        [self showMatch:static_cast<NSInteger>(matches_.count) - 1];
    } else if (matches_.count % 50 == 0) {
        [self findNotify];
    }
    if (static_cast<NSInteger>(matches_.count) >= kMaxMatches) {
        [pdf_.document cancelFindString];
        [self endFind:generation];
    }
}

- (void)endFind:(NSUInteger)generation
{
    if (generation != findGeneration_ || !searching_) {
        return;
    }
    searching_ = NO;
    if (matches_.count != 0) {
        pdf_.highlightedSelections = matches_;
        if (matchIndex_ < 0) {
            [self showMatch:0];
            return;
        }
    }
    [self findNotify];
}

// ===== Selection =====

- (void)selectAll
{
    [pdf_ selectAll:nil];
}

- (void)lookUpSelection
{
    PDFSelection* selection = pdf_.currentSelection;
    PDFPage* page = selection.pages.firstObject;
    if (selection.string.length == 0 || page == nil) {
        return;
    }
    const NSRect onPage = [selection boundsForPage:page];
    const NSRect inView = [pdf_ convertRect:onPage fromPage:page];
    NSAttributedString* text = selection.attributedString;
    if (text == nil) {
        text = [[NSAttributedString alloc] initWithString:selection.string];
    }
    [pdf_ showDefinitionForAttributedString:text atPoint:NSMakePoint(NSMinX(inView), NSMinY(inView))];
}

// ===== Links =====

- (void)PDFViewWillClickOnLink:(PDFView*)sender withURL:(NSURL*)url
{
    (void)sender;
    if (self.linkClicked != nil) {
        self.linkClicked(url, -1);
        return;
    }
    NSString* scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] ||
        [scheme isEqualToString:@"mailto"]) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)PDFViewOpenPDF:(PDFView*)sender forRemoteGoToAction:(PDFActionRemoteGoTo*)action
{
    (void)sender;
    if (self.linkClicked != nil && action.URL != nil) {
        self.linkClicked(action.URL, static_cast<NSInteger>(action.pageIndex));
    }
}

- (void)handleMenu:(NSEvent*)event result:(NSMenu**)menu
{
    if (self.contextMenu != nil) {
        *menu = self.contextMenu(event);
    }
}

// ===== Copy, print and details =====

- (BOOL)copyPageToPasteboard:(NSPasteboard*)pasteboard
{
    PDFPage* page = pdf_.currentPage;
    MmrPdfDocument* document = self.document;
    if (page == nil || document == nil) {
        return NO;
    }
    NSSize size = [page boundsForBox:pdf_.displayBox].size;
    if (page.rotation % 180 != 0) {
        std::swap(size.width, size.height);
    }
    document.plain = YES;
    NSImage* image = [page thumbnailOfSize:NSMakeSize(size.width * 2, size.height * 2) forBox:pdf_.displayBox];
    document.plain = NO;
    CGImageRef picture = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (picture == NULL) {
        return NO;
    }
    NSBitmapImageRep* bitmap = [[NSBitmapImageRep alloc] initWithCGImage:picture];
    NSData* png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSData* pdf = page.dataRepresentation;
    [pasteboard clearContents];
    BOOL written = NO;
    if (pdf != nil) {
        written = [pasteboard setData:pdf forType:NSPasteboardTypePDF] || written;
    }
    if (png != nil) {
        written = [pasteboard setData:png forType:NSPasteboardTypePNG] || written;
    }
    NSData* tiff = bitmap.TIFFRepresentation;
    if (tiff != nil) {
        written = [pasteboard setData:tiff forType:NSPasteboardTypeTIFF] || written;
    }
    return written;
}

// A fresh copy of the file is printed, so neither dark pages nor the
// on-screen rotation reach the paper.
- (NSPrintOperation*)printOperationWithInfo:(NSPrintInfo*)info
{
    if (url_ == nil || pdf_.document == nil) {
        return nil;
    }
    PDFDocument* document = [[PDFDocument alloc] initWithURL:url_];
    if (document == nil) {
        return nil;
    }
    if (document.isLocked && (password_.length == 0 || ![document unlockWithPassword:password_])) {
        return nil;
    }
    printing_ = document;
    NSPrintOperation* operation = [document printOperationForPrintInfo:info
                                                            scalingMode:kPDFPrintPageScaleDownToFit
                                                             autoRotate:YES];
    operation.jobTitle = url_.lastPathComponent;
    return operation;
}

static NSString* PageSizeText(NSSize size)
{
    const double inchesWide = size.width / 72.0;
    const double inchesHigh = size.height / 72.0;
    return [NSString stringWithFormat:@"%.2f × %.2f in (%.0f × %.0f mm)", inchesWide, inchesHigh,
                                      inchesWide * 25.4, inchesHigh * 25.4];
}

- (NSArray<NSArray<NSString*>*>*)documentInfo
{
    PDFDocument* document = pdf_.document;
    if (document == nil) {
        return @[];
    }
    NSMutableArray<NSArray<NSString*>*>* rows = [NSMutableArray array];
    NSDictionary* attributes = document.documentAttributes;
    const auto add = [&](NSString* name, id value) {
        NSString* text = nil;
        if ([value isKindOfClass:[NSString class]]) {
            text = value;
        } else if ([value isKindOfClass:[NSDate class]]) {
            text = [NSDateFormatter localizedStringFromDate:value
                                                  dateStyle:NSDateFormatterMediumStyle
                                                  timeStyle:NSDateFormatterShortStyle];
        } else if ([value isKindOfClass:[NSArray class]]) {
            text = [static_cast<NSArray*>(value) componentsJoinedByString:@", "];
        }
        text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length != 0) {
            [rows addObject:@[name, text]];
        }
    };
    add(@"File", url_.path);
    add(@"Title", attributes[PDFDocumentTitleAttribute]);
    add(@"Author", attributes[PDFDocumentAuthorAttribute]);
    add(@"Subject", attributes[PDFDocumentSubjectAttribute]);
    add(@"Keywords", attributes[PDFDocumentKeywordsAttribute]);
    add(@"Created by", attributes[PDFDocumentCreatorAttribute]);
    add(@"Produced by", attributes[PDFDocumentProducerAttribute]);
    add(@"Created", attributes[PDFDocumentCreationDateAttribute]);
    add(@"Modified", attributes[PDFDocumentModificationDateAttribute]);
    add(@"Pages", [NSString stringWithFormat:@"%lu", static_cast<unsigned long>(document.pageCount)]);
    PDFPage* first = [document pageAtIndex:0];
    if (first != nil) {
        add(@"Page size", PageSizeText([first boundsForBox:kPDFDisplayBoxMediaBox].size));
    }
    add(@"PDF version", [NSString stringWithFormat:@"%ld.%ld", static_cast<long>(document.majorVersion),
                                                   static_cast<long>(document.minorVersion)]);
    add(@"Contents", outline_.count != 0 ? [NSString stringWithFormat:@"%lu entries",
                                                                      static_cast<unsigned long>(outline_.count)]
                                         : @"None");
    add(@"Encrypted", document.isEncrypted ? @"Yes" : @"No");
    add(@"Copying text", document.allowsCopying ? @"Allowed" : @"Not allowed");
    add(@"Printing", document.allowsPrinting ? @"Allowed" : @"Not allowed");
    NSNumber* bytes = [[NSFileManager.defaultManager attributesOfItemAtPath:url_.path error:nil]
        objectForKey:NSFileSize];
    if (bytes != nil) {
        add(@"File size", [NSByteCountFormatter stringFromByteCount:bytes.longLongValue
                                                         countStyle:NSByteCountFormatterCountStyleFile]);
    }
    return rows;
}

@end
