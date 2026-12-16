/************************************************************************
 *
 *  MacMR - PDF reader
 *
 *  FILE:      PdfReader.h
 *
 *  PURPOSE:   Shows a PDF tab with PDFKit in place of the Markdown reader:
 *             continuous pages fitted to the width by default (never
 *             wider than 200 %), or a whole page, a fixed zoom, one or two
 *             pages at a time; the PDF's own contents, page thumbnails,
 *             find with every match highlighted, back and forward through
 *             jumps, rotation, dark pages, printing, document details and
 *             copying a page as a picture. PDFKit stays behind this
 *             interface, so MacmrApp.mm needs no PDFKit header.
 *
 *  Update:    2026.12 Created for PDF viewing
 *             2026.12 Contents, find, pages, layouts, rotation, print
 *
 ************************************************************************/

#pragma once

#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, MmrPdfFit) {
    MmrPdfFitNone,    // a fixed zoom
    MmrPdfFitWidth,   // the page width follows the window, at most 200 %
    MmrPdfFitPage,    // a whole page (or two side by side) in the window
};

typedef NS_ENUM(NSInteger, MmrPdfLayout) {
    MmrPdfLayoutSingleContinuous = 0,
    MmrPdfLayoutSingle = 1,
    MmrPdfLayoutTwoContinuous = 2,
    MmrPdfLayoutTwo = 3,
};

// One entry of the PDF's own contents (its outline, or bookmarks).
@interface MmrPdfOutlineEntry : NSObject
@property(nonatomic, readonly, copy) NSString* title;
// Index of the enclosing entry in the flat list, -1 at the top level.
@property(nonatomic, readonly) NSInteger parent;
// The page it points to, from 0, or -1 when it points nowhere.
@property(nonatomic, readonly) NSInteger page;
// The height on that page in PDF units, larger being higher; the top of
// the page when the entry names none.
@property(nonatomic, readonly) CGFloat top;
// The PDF asks for the entry to be shown unfolded.
@property(nonatomic, readonly) BOOL open;
@end

@interface MmrPdfReader : NSObject

// The PDFView; the controller places it over the Markdown reader.
@property(nonatomic, readonly) NSView* view;
// Called when the page or the zoom changes, by command, scrolling or gesture.
@property(nonatomic, copy) void (^changed)(void);
// Called on every scroll, for the contents to follow the page.
@property(nonatomic, copy) void (^scrolled)(void);
// A link to anywhere outside this document: web, mail, another file. The
// page is the one a link to another PDF names, -1 for none. Without a
// handler, web and mail links open in the default app and the rest is
// ignored.
@property(nonatomic, copy) void (^linkClicked)(NSURL* url, NSInteger page);
// The menu for a right click on the pages.
@property(nonatomic, copy) NSMenu* (^contextMenu)(NSEvent* event);
// Called as a search finds matches and when it ends.
@property(nonatomic, copy) void (^findChanged)(void);

// The current page counted from 0, and the number of pages; 0 when closed.
@property(nonatomic, readonly) NSInteger pageIndex;
@property(nonatomic, readonly) NSInteger pageCount;
// The zoom in percent, where 100 is the page's own size.
@property(nonatomic, readonly) int zoomPercent;
@property(nonatomic, readonly) MmrPdfFit fit;
// True while the pages follow the window width.
@property(nonatomic, readonly) BOOL fitsWidth;
// One or two pages, continuous or not; kept across documents.
@property(nonatomic) MmrPdfLayout layout;
// Two pages: the first page alone on the right, as a book's cover.
@property(nonatomic) BOOL book;
// The rotation added to every page, 0, 90, 180 or 270; reset by a new file.
@property(nonatomic, readonly) int rotation;
// Pages drawn inverted onto `darkBackground`, for a dark theme.
@property(nonatomic) BOOL darkPages;
@property(nonatomic, copy) NSColor* darkBackground;
// Comments, highlights and form fields drawn on the pages; forms are
// read-only either way.
@property(nonatomic) BOOL showsAnnotations;
// The PDF's contents as a flat list, parents first, at most 2000 entries.
@property(nonatomic, readonly) NSArray<MmrPdfOutlineEntry*>* outline;
// The text selected on the pages, nil when none.
@property(nonatomic, readonly) NSString* selectedText;
// Back and forward through the places jumped from, as a browser does.
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
// The search: its text, the matches so far, the one shown (-1 for none)
// and whether it is still running.
@property(nonatomic, readonly, copy) NSString* findText;
@property(nonatomic, readonly) NSInteger matchCount;
@property(nonatomic, readonly) NSInteger matchIndex;
@property(nonatomic, readonly) BOOL searching;
// The thumbnails of the pages, made on first use, for the sidebar.
@property(nonatomic, readonly) NSView* thumbnailView;

- (instancetype)initWithFrame:(NSRect)frame;
// Opens the file at `page`, keeping the current fit and zoom. Returns nil,
// or the message to show when the file is locked or cannot be read; the
// shown document is then unchanged. `password` unlocks a protected file;
// `locked` is set when one is needed, or the one given was wrong.
- (NSString*)openURL:(NSURL*)url page:(NSInteger)page password:(NSString*)password locked:(BOOL*)locked;
- (NSString*)openURL:(NSURL*)url page:(NSInteger)page;
// Releases the document.
- (void)close;
- (void)setFrame:(NSRect)frame;
// A fixed zoom in percent; the pages no longer follow the window.
- (void)zoomTo:(int)percent;
// Back to fitting the width, capped at 200 %.
- (void)fitWidth;
// A whole page (two in a two page layout) in the window.
- (void)fitPage;
- (void)setBackgroundColour:(NSColor*)colour;
// Behind the thumbnails, the sidebar's colour.
- (void)setThumbnailBackgroundColour:(NSColor*)colour;

// Pages and places. Each jump can be undone with goBack.
- (BOOL)goToPage:(NSInteger)index;
// The page whose label (the number printed on it, "iv" or "A-3") is `label`.
- (NSInteger)pageForLabel:(NSString*)label;
- (void)goToOutlineEntry:(NSInteger)index;
// The contents entry being read, -1 when none applies.
- (NSInteger)currentOutlineEntry;
- (void)goBack;
- (void)goForward;
- (void)previousPage;
- (void)nextPage;
- (void)firstPage;
- (void)lastPage;
// Turns every page by `degrees`, a multiple of 90; negative is to the left.
- (void)rotateBy:(int)degrees;

// Searches the whole document, ignoring case, in the background; the
// first match from the current page on is shown. Empty text clears it.
- (void)find:(NSString*)text;
// The next or previous match, round from the end to the start.
- (void)findNext:(BOOL)forward;
- (void)clearFind;
- (void)selectAll;
// The dictionary panel for the selected text.
- (void)lookUpSelection;

// Puts the current page on the pasteboard as PDF and PNG, at twice its
// size, in its own colours. NO when no document is open.
- (BOOL)copyPageToPasteboard:(NSPasteboard*)pasteboard;
// The print job for the document as it is in the file, in its own colours
// and rotation, scaled down to the paper; nil with no document.
- (NSPrintOperation*)printOperationWithInfo:(NSPrintInfo*)info;
// Title, author, pages, page size, version, security and the like, as
// name and value pairs, for the Document Info panel.
- (NSArray<NSArray<NSString*>*>*)documentInfo;

@end
