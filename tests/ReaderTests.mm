#include "../src/AppShared.h"
#include "../src/HelpWindow.h"
#include "../src/TranslatePopup.h"
#include "../src/Translator.h"

#include <cstdlib>
#include <iostream>
#include <string>

#import <PDFKit/PDFKit.h>

#include "TestSupport.h"

@interface ReaderTestWindow : NSWindow
@property(nonatomic) BOOL testKey;
@end

@implementation ReaderTestWindow
- (BOOL)isKeyWindow { return self.testKey; }
@end

static void CheckReader(BOOL condition, const char* message)
{
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

static NSData* ReaderPixels(MmrReaderView* reader)
{
    NSBitmapImageRep* bitmap = [reader bitmapImageRepForCachingDisplayInRect:reader.bounds];
    [reader cacheDisplayInRect:reader.bounds toBitmapImageRep:bitmap];
    return [NSData dataWithBytes:bitmap.bitmapData length:bitmap.bytesPerRow * bitmap.pixelsHigh];
}

static void Arrow(MmrReaderView* reader, unichar key, NSEventModifierFlags modifiers = 0)
{
    NSString* characters = [NSString stringWithCharacters:&key length:1];
    NSEvent* event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:modifiers | NSEventModifierFlagFunction | NSEventModifierFlagNumericPad
        timestamp:0 windowNumber:reader.window.windowNumber context:nil
        characters:characters charactersIgnoringModifiers:characters isARepeat:NO keyCode:0];
    [reader keyDown:event];
}

static void CheckNavigation(MmrReaderView* reader, NSWindow* window)
{
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
    scroll.hasVerticalScroller = YES;
    window.contentView = scroll;
    reader.verticallyResizable = YES;
    reader.horizontallyResizable = NO;
    reader.textContainer.widthTracksTextView = YES;
    reader.textContainer.containerSize = NSMakeSize(scroll.contentSize.width, CGFLOAT_MAX);
    scroll.documentView = reader;
    NSMutableString* text = [NSMutableString string];
    for (int line = 0; line < 100; ++line) [text appendString:@"A line of reader text.\n"];
    reader.string = text;
    [reader sizeToFit];
    [window makeFirstResponder:reader];
    [reader setSelectedRange:NSMakeRange(2, 0)];
    [scroll.contentView scrollToPoint:NSZeroPoint];
    Arrow(reader, NSRightArrowFunctionKey);
    CheckReader(reader.selectedRange.location == 3, "right arrow moves the caret");
    Arrow(reader, NSLeftArrowFunctionKey);
    CheckReader(reader.selectedRange.location == 2, "left arrow moves the caret");
    Arrow(reader, NSDownArrowFunctionKey);
    CheckReader(reader.selectedRange.location > 2, "down arrow moves the caret to the next line");
    CheckReader(NSMinY(scroll.contentView.bounds) == 0, "visible caret movement does not scroll the reader");
    Arrow(reader, NSUpArrowFunctionKey);
    CheckReader(reader.selectedRange.location == 2, "up arrow returns to the previous line");
    Arrow(reader, NSRightArrowFunctionKey, NSEventModifierFlagShift);
    CheckReader(reader.selectedRange.location == 2 && reader.selectedRange.length == 1,
                "shift-arrow selects text");
    [reader setSelectedRange:NSMakeRange(2, 0)];
    Arrow(reader, NSDownArrowFunctionKey, NSEventModifierFlagShift);
    CheckReader(reader.selectedRange.location == 2 && reader.selectedRange.length > 1,
                "shift-down extends selection to the next line");
    [reader setSelectedRange:NSMakeRange(2, 0)];
    Arrow(reader, NSDownArrowFunctionKey, NSEventModifierFlagCommand);
    CheckReader(reader.selectedRange.location == reader.string.length &&
                reader.selectedRange.length == 0, "command-down moves to the document end");
    Arrow(reader, NSUpArrowFunctionKey, NSEventModifierFlagCommand);
    CheckReader(reader.selectedRange.location == 0, "command-up moves to the document start");
    [reader setSelectedRange:NSMakeRange(2, 0)];
    [scroll.contentView scrollToPoint:NSZeroPoint];
    for (int line = 0; line < 40; ++line) Arrow(reader, NSDownArrowFunctionKey);
    CheckReader(NSMinY(scroll.contentView.bounds) > 0 &&
                NSIntersectsRect([reader readerCaretRect], reader.visibleRect),
                "moving below the viewport scrolls to the caret");
    // Like Windows and Ubuntu: the view follows the caret one line at a time,
    // keeping it at the edge it crossed rather than jumping ahead.
    const CGFloat lineHeight = [reader.layoutManager lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL].size.height;
    CheckReader(std::fabs(NSMaxY([reader readerCaretRect]) - NSMaxY(scroll.contentView.bounds)) <= 1,
                "moving below the viewport keeps the caret at the bottom edge");
    const CGFloat before = NSMinY(scroll.contentView.bounds);
    Arrow(reader, NSDownArrowFunctionKey);
    CheckReader(std::fabs(NSMinY(scroll.contentView.bounds) - before - lineHeight) <= 1,
                "each further down arrow scrolls by one line");
    Arrow(reader, NSUpArrowFunctionKey);
    const NSUInteger lower = reader.selectedRange.location;
    for (int line = 0; line < 40; ++line) Arrow(reader, NSUpArrowFunctionKey);
    CheckReader(reader.selectedRange.location < lower &&
                NSMinY(scroll.contentView.bounds) == 0 &&
                NSIntersectsRect([reader readerCaretRect], reader.visibleRect),
                "moving above the viewport scrolls back to the caret");
    [reader setSelectedRange:NSMakeRange(10 * 23, 0)];
    [scroll.contentView scrollToPoint:NSMakePoint(0, NSMinY([reader readerCaretRect]))];
    [scroll reflectScrolledClipView:scroll.contentView];
    const CGFloat top = NSMinY(scroll.contentView.bounds);
    Arrow(reader, NSUpArrowFunctionKey);
    CheckReader(std::fabs(top - NSMinY(scroll.contentView.bounds) - lineHeight) <= 1 &&
                std::fabs(NSMinY([reader readerCaretRect]) - NSMinY(scroll.contentView.bounds)) <= 1,
                "moving above the viewport scrolls up by one line");
    CheckReader([reader.string isEqualToString:text] && !reader.editable,
                "caret navigation never changes the document");
    reader.string = @"A longer first line\nx\nA longer third line";
    [reader sizeToFit];
    [reader setSelectedRange:NSMakeRange(10, 0)];
    Arrow(reader, NSDownArrowFunctionKey);
    Arrow(reader, NSDownArrowFunctionKey);
    CheckReader(reader.selectedRange.location > 22, "vertical movement continues past a short line");
}

static void CheckHelp(NSWindow* owner)
{
    wavedsp::HelpTheme theme;
    theme.title = NSColor.redColor;
    theme.heading = NSColor.blueColor;
    theme.rule = NSColor.greenColor;
    NSAttributedString* help = wavedsp::HelpText(HelpMarkup(), theme);
    NSString* text = help.string;
    CheckReader([text hasPrefix:@"MacMR Help"] && [text containsString:@"Show in Finder"] &&
                [text containsString:@"settings.ini"] && ![text containsString:@"Ctrl"] &&
                ![text containsString:@"**"], "help is the Mac text without markup");
    CheckReader([[help attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nil] isEqual:NSColor.redColor],
                "help title uses the theme colour");
    const NSRange key = [text rangeOfString:@"⌘O\nOpen files"];
    CheckReader(key.location != NSNotFound, "shortcut keys are kept as table cells");
    NSParagraphStyle* style = [help attribute:NSParagraphStyleAttributeName atIndex:key.location effectiveRange:nil];
    NSTextTableBlock* block = (NSTextTableBlock*)style.textBlocks.firstObject;
    CheckReader([block isKindOfClass:NSTextTableBlock.class] && block.table.numberOfColumns == 2 &&
                [[help attribute:NSForegroundColorAttributeName atIndex:key.location effectiveRange:nil]
                    isEqual:NSColor.blueColor], "shortcut rows form a two column table");

    wavedsp::ShowHelp(owner, @"MacMR Help", HelpMarkup(), theme);
    NSWindow* window = wavedsp::OpenHelpWindow();
    CheckReader(window != nil && window.visible && [window.title isEqualToString:@"MacMR Help"] &&
                [((NSTextView*)window.firstResponder).string isEqualToString:text], "help opens in its own window");
    wavedsp::ShowHelp(owner, @"MacMR Help", HelpMarkup(), theme);
    CheckReader(wavedsp::OpenHelpWindow() == window, "help reuses its window");
    [(NSTextView*)window.firstResponder cancelOperation:nil];
    CheckReader(wavedsp::OpenHelpWindow() == nil && !window.visible, "Escape closes help");
}

// Table columns follow their content and code blocks become boxes.
static void CheckReaderLayout()
{
    macmr::core::RenderOptions options;
    options.widthTwips = 600 * 20;
    auto document = macmr::core::RenderMarkdown(
        "# Title\n\n| N | Description |\n| --- | --- |\n| 1 | a much longer description than the number beside it |\n\n"
        "```\nfirst line\nsecond line\n```\n", options);
    NSData* data = [NSData dataWithBytes:document.rtf.data() length:document.rtf.size()];
    NSTextView* view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 600, 100)];
    view.textContainerInset = NSZeroSize;
    view.textContainer.lineFragmentPadding = 0;
    [view.textStorage setAttributedString:[[NSAttributedString alloc] initWithRTF:data documentAttributes:nil]];
    macmr::core::LocatePositions(document, U16(view.textStorage.string));
    FitTables(view.textStorage, 600);
    BoxCodeBlocks(view.textStorage, document, 1.0);

    NSString* text = view.textStorage.string;
    const auto block = [&](NSString* word) -> NSTextTableBlock* {
        const NSRange at = [text rangeOfString:word];
        NSParagraphStyle* style = [view.textStorage attribute:NSParagraphStyleAttributeName atIndex:at.location
                                               effectiveRange:nil];
        return (NSTextTableBlock*)style.textBlocks.firstObject;
    };
    NSTextTableBlock* narrow = block(@"N\n");
    NSTextTableBlock* wide = block(@"Description");
    CheckReader(narrow.table.layoutAlgorithm == NSTextTableFixedLayoutAlgorithm &&
                [narrow valueTypeForDimension:NSTextBlockWidth] == NSTextBlockAbsoluteValueType &&
                [wide valueForDimension:NSTextBlockWidth] > 4 * [narrow valueForDimension:NSTextBlockWidth],
                "table columns are sized to their content");
    const auto bold = [&](NSString* word) {
        NSFont* font = [view.textStorage attribute:NSFontAttributeName atIndex:[text rangeOfString:word].location
                                    effectiveRange:nil];
        return (font.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0;
    };
    CheckReader(bold(@"Title") && !bold(@"Description") && !bold(@"much longer"),
                "table text is not bold, even right after a heading");
    NSTextTableBlock* code = block(@"first line");
    CheckReader([code isKindOfClass:NSTextTableBlock.class] && code.table.numberOfColumns == 1 && code.backgroundColor &&
                [code.table valueTypeForDimension:NSTextBlockWidth] == NSTextBlockPercentageValueType &&
                [text containsString:@"second line\n"], "a code block is one full width box without a blank last line");

    // Too wide even at its longest words: short columns stay whole and a
    // single long value breaks rather than widening its whole column.
    std::string markdown = "| Key | Status | Sample |\n| --- | --- | --- |\n";
    for (int row = 0; row < 10; ++row) {
        markdown += "| `Payload_Audio_v4_JitterBufferSizeMax_" + std::to_string(row) + "` | 100% / 7% | `" +
                    (row == 0 ? std::string(80, '9') : std::to_string(row)) + "` |\n";
    }
    options.widthTwips = 400 * 20;
    document = macmr::core::RenderMarkdown(markdown, options);
    data = [NSData dataWithBytes:document.rtf.data() length:document.rtf.size()];
    [view.textStorage setAttributedString:[[NSAttributedString alloc] initWithRTF:data documentAttributes:nil]];
    FitTables(view.textStorage, 400);
    text = view.textStorage.string;
    NSTextTableBlock* status = block(@"100% / 7%");
    NSTextTableBlock* sample = block(@"999");
    const NSRange word = [text rangeOfString:@"100% / 7%"];
    const CGFloat whole = [[view.textStorage attributedSubstringFromRange:word] size].width;
    CheckReader([status valueForDimension:NSTextBlockWidth] >= whole &&
                [sample valueForDimension:NSTextBlockWidth] < [block(@"Payload") valueForDimension:NSTextBlockWidth],
                "an overflowing table keeps short columns whole");
}

static NSData* PdfPage(CGFloat width, CGFloat height)
{
    NSView* page = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    return [page dataWithPDFInsideRect:page.bounds];
}

// One page of the test book, its text drawn once.
@interface ReaderTestPage : NSView
@property(nonatomic, copy) NSString* text;
@end

@implementation ReaderTestPage
- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    [self.text drawAtPoint:NSMakePoint(72, 700) withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:24]}];
}
@end

// A PDF of `pages` letter pages, each saying "Page N needle", with a
// two-level outline: "Part A" (page 1, children for pages 2 and 3) and
// "Part B" (page 5). Pages come from NSView: PDFKit drops an outline added
// to a CGPDFContext document when it writes it.
static PDFDocument* PdfBook(int pages)
{
    PDFDocument* document = nil;
    for (int page = 0; page < pages; ++page) {
        ReaderTestPage* view = [[ReaderTestPage alloc] initWithFrame:NSMakeRect(0, 0, 612, 792)];
        view.text = [NSString stringWithFormat:@"Page %d needle", page + 1];
        PDFDocument* one = [[PDFDocument alloc] initWithData:[view dataWithPDFInsideRect:view.bounds]];
        if (document == nil) {
            document = one;
        } else {
            [document insertPage:[[one pageAtIndex:0] copy] atIndex:document.pageCount];
        }
    }
    PDFOutline* root = [[PDFOutline alloc] init];
    auto entry = [&](PDFOutline* parent, NSString* label, int page) {
        PDFOutline* item = [[PDFOutline alloc] init];
        item.label = label;
        item.destination = [[PDFDestination alloc] initWithPage:[document pageAtIndex:page]
                                                        atPoint:NSMakePoint(0, 792)];
        [parent insertChild:item atIndex:parent.numberOfChildren];
        return item;
    };
    PDFOutline* partA = entry(root, @"Part A", 0);
    entry(partA, @"Chapter 2", 1);
    entry(partA, @"Chapter 3", 2);
    entry(root, @"Part B", 4);
    document.outlineRoot = root;
    return document;
}

// A one-page PDF with a bookmark "第三章" that lost the byte 09 of U+4E09,
// and an intact one inside it.
static std::string DamagedTitlePdf()
{
    const char* const objects[] = {
        "<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] >>",
        "<< /Type /Outlines /First 5 0 R /Last 5 0 R /Count 2 >>",
        "<< /Title <FEFF7B2C4E7AE0> /Parent 4 0 R /First 6 0 R /Last 6 0 R /Count 1 /Dest [3 0 R /Fit] >>",
        "<< /Title <FEFF8FB97F18> /Parent 5 0 R /Dest [3 0 R /Fit] >>",
    };
    std::string pdf = "%PDF-1.4\n";
    std::string table = "xref\n0 7\n0000000000 65535 f \n";
    int number = 0;
    for (const char* object : objects) {
        const std::string offset = std::to_string(pdf.size());
        table += std::string(10 - offset.size(), '0') + offset + " 00000 n \n";
        pdf += std::to_string(++number) + " 0 obj\n" + object + "\nendobj\n";
    }
    const std::string start = std::to_string(pdf.size());
    return pdf + table + "trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n" + start + "\n%%EOF\n";
}

static void WaitForFind(MmrPdfReader* reader)
{
    for (int i = 0; i < 200 && reader.searching; ++i) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

// The reading commands on a real multi-page PDF: contents, pages and
// labels, back and forward, find, rotation, fit page, layouts, password,
// printing, copying a page and the document details.
static void CheckPdfCommands(NSWindow* window, NSURL* folder)
{
    NSURL* book = [folder URLByAppendingPathComponent:@"book.pdf"];
    NSURL* locked = [folder URLByAppendingPathComponent:@"book-locked.pdf"];
    PDFDocument* document = PdfBook(6);
    CheckReader(document.pageCount == 6 && [document writeToURL:book], "book PDF written");
    CheckReader([document writeToURL:locked withOptions:@{PDFDocumentUserPasswordOption: @"user",
                                                         PDFDocumentOwnerPasswordOption: @"owner"}],
                "locked book written");

    MmrPdfReader* reader = [[MmrPdfReader alloc] initWithFrame:NSMakeRect(0, 0, 500, 400)];
    __block int found = 0;
    reader.findChanged = ^{
        ++found;
    };
    window.contentView = reader.view;
    reader.view.hidden = NO;
    NSURL* damaged = [folder URLByAppendingPathComponent:@"damaged-title.pdf"];
    const std::string bytes = DamagedTitlePdf();
    CheckReader([[NSData dataWithBytes:bytes.data() length:bytes.size()] writeToURL:damaged atomically:YES] &&
                    [reader openURL:damaged page:0] == nil && reader.outline.count == 2,
                "PDF with a damaged title opens");
    CheckReader([reader.outline[0].title isEqualToString:@"第三章"] && [reader.outline[1].title isEqualToString:@"边缘"],
                "a damaged title is repaired");

    CheckReader([reader openURL:book page:0] == nil && reader.pageCount == 6, "book opens");

    NSArray<MmrPdfOutlineEntry*>* outline = reader.outline;
    CheckReader(outline.count == 4, "outline is flattened");
    CheckReader([outline[0].title isEqualToString:@"Part A"] && outline[0].parent == -1 && outline[0].page == 0,
                "outline top entry");
    CheckReader(outline[1].parent == 0 && outline[1].page == 1 && outline[2].parent == 0,
                "outline children point at their parent");
    CheckReader(outline[3].parent == -1 && outline[3].page == 4, "outline second top entry");
    [reader goToOutlineEntry:3];
    CheckReader(reader.pageIndex == 4 && [reader currentOutlineEntry] == 3, "contents entry jumps to its page");
    CheckReader(reader.canGoBack && !reader.canGoForward, "a contents jump can be undone");
    [reader goBack];
    CheckReader(reader.pageIndex == 0 && reader.canGoForward, "back returns to the first page");
    [reader goForward];
    CheckReader(reader.pageIndex == 4, "forward returns to the jump");

    CheckReader([reader goToPage:2] && reader.pageIndex == 2, "go to page");
    CheckReader(![reader goToPage:9] && reader.pageIndex == 5, "a page past the end is refused, showing the last");
    [reader goToPage:2];
    CheckReader([reader pageForLabel:@"4"] == 3 && [reader pageForLabel:@"x"] == -1, "page labels");
    [reader nextPage];
    CheckReader(reader.pageIndex == 3, "next page");
    [reader previousPage];
    CheckReader(reader.pageIndex == 2, "previous page");
    [reader lastPage];
    CheckReader(reader.pageIndex == 5, "last page");
    [reader firstPage];
    CheckReader(reader.pageIndex == 0, "first page");

    [reader find:@"NEEDLE"];
    WaitForFind(reader);
    CheckReader(!reader.searching && reader.matchCount == 6 && reader.matchIndex == 0 && found > 0,
                "find matches every page, ignoring case");
    CheckReader([reader.selectedText caseInsensitiveCompare:@"needle"] == NSOrderedSame, "the match is selected");
    [reader findNext:YES];
    CheckReader(reader.matchIndex == 1 && reader.pageIndex == 1, "find next goes to the next page");
    [reader findNext:NO];
    [reader findNext:NO];
    CheckReader(reader.matchIndex == 5 && reader.pageIndex == 5, "find previous wraps to the end");
    [reader find:@"absent words"];
    WaitForFind(reader);
    CheckReader(reader.matchCount == 0 && reader.matchIndex == -1, "find without matches");
    [reader clearFind];
    CheckReader(reader.findText.length == 0 && reader.matchCount == 0, "find cleared");

    [reader fitWidth];
    const int width = reader.zoomPercent;
    [reader rotateBy:90];
    CheckReader(reader.rotation == 90 && reader.zoomPercent < width, "rotating refits the wider page");
    [reader rotateBy:-180];
    CheckReader(reader.rotation == 270, "rotating left wraps round");
    [reader rotateBy:90];
    CheckReader(reader.rotation == 0 && reader.zoomPercent == width, "rotation back to upright");
    [reader fitPage];
    CheckReader(reader.fit == MmrPdfFitPage && reader.zoomPercent < width, "fit page shows the whole page");
    [reader setFrame:NSMakeRect(0, 0, 500, 800)];
    CheckReader(reader.fit == MmrPdfFitPage, "fit page follows the window");
    [reader setFrame:NSMakeRect(0, 0, 500, 400)];

    [reader fitWidth];
    reader.layout = MmrPdfLayoutTwoContinuous;
    CheckReader(reader.layout == MmrPdfLayoutTwoContinuous && reader.zoomPercent < width,
                "two pages side by side share the width");
    reader.book = YES;
    CheckReader(reader.book, "book layout");
    reader.layout = MmrPdfLayoutSingle;
    CheckReader(reader.layout == MmrPdfLayoutSingle && reader.zoomPercent > width / 2 + 10,
                "one page at a time fits one page");
    reader.book = NO;
    reader.layout = MmrPdfLayoutSingleContinuous;
    CheckReader(reader.zoomPercent == width, "back to continuous pages");
    reader.showsAnnotations = NO;
    CheckReader(!reader.showsAnnotations, "annotations hidden");
    reader.showsAnnotations = YES;

    NSPasteboard* pasteboard = [NSPasteboard pasteboardWithUniqueName];
    CheckReader([reader copyPageToPasteboard:pasteboard], "page copied");
    CheckReader([pasteboard dataForType:NSPasteboardTypePDF].length > 0 &&
                [pasteboard dataForType:NSPasteboardTypePNG].length > 0, "copied page is PDF and PNG");
    [pasteboard releaseGlobally];

    NSArray<NSArray<NSString*>*>* info = [reader documentInfo];
    BOOL pages = NO;
    for (NSArray<NSString*>* row : info) {
        if ([row[0] isEqualToString:@"Pages"] && [row[1] isEqualToString:@"6"]) pages = YES;
    }
    CheckReader(info.count > 3 && pages, "document info lists the pages");

    NSURL* printed = [folder URLByAppendingPathComponent:@"printed.pdf"];
    NSPrintInfo* printInfo = [[NSPrintInfo alloc] initWithDictionary:@{
        NSPrintJobDisposition: NSPrintSaveJob, NSPrintJobSavingURL: printed}];
    NSPrintOperation* operation = [reader printOperationWithInfo:printInfo];
    CheckReader(operation != nil, "print operation");
    operation.showsPrintPanel = NO;
    operation.showsProgressPanel = NO;
    CheckReader([operation runOperation], "print runs");
    PDFDocument* paper = [[PDFDocument alloc] initWithURL:printed];
    CheckReader(paper.pageCount == 6, "every page is printed");

    BOOL needsPassword = NO;
    NSString* message = [reader openURL:locked page:0 password:nil locked:&needsPassword];
    CheckReader([message isEqualToString:@"This PDF is password protected."] && needsPassword,
                "locked PDF asks for a password");
    CheckReader(reader.pageCount == 6 && reader.canGoBack, "the shown PDF and its history stay");
    needsPassword = NO;
    message = [reader openURL:locked page:0 password:@"wrong" locked:&needsPassword];
    CheckReader([message isEqualToString:@"Wrong password for this PDF."] && needsPassword, "wrong password");
    needsPassword = YES;
    message = [reader openURL:locked page:2 password:@"user" locked:&needsPassword];
    CheckReader(message == nil && !needsPassword && reader.pageCount == 6 && reader.pageIndex == 2,
                "the password unlocks the PDF");
    CheckReader(!reader.canGoBack, "a new file starts a new history");
    [reader close];
}

// MmrPdfReader on real PDFKit: open, page and zoom, fit width capped at
// 200 %, and the spec's messages for locked and damaged files.
static void CheckPdf(NSWindow* window)
{
    const macmr::test::ScratchDir scratch("macmr-readertests-pdf");
    NSURL* folder = [NSURL fileURLWithPath:NsUtf8(scratch.Path().string()) isDirectory:YES];
    NSURL* wide = [folder URLByAppendingPathComponent:@"wide.pdf"];
    NSURL* narrow = [folder URLByAppendingPathComponent:@"narrow.pdf"];
    NSURL* locked = [folder URLByAppendingPathComponent:@"locked.pdf"];
    NSURL* damaged = [folder URLByAppendingPathComponent:@"damaged.pdf"];
    PDFDocument* document = [[PDFDocument alloc] initWithData:PdfPage(300, 400)];
    CheckReader(document != nil && [document writeToURL:wide], "test PDF written");
    CheckReader([[[PDFDocument alloc] initWithData:PdfPage(60, 80)] writeToURL:narrow], "narrow PDF written");
    CheckReader([document writeToURL:locked withOptions:@{PDFDocumentUserPasswordOption: @"user",
                                                         PDFDocumentOwnerPasswordOption: @"owner"}],
                "locked PDF written");
    CheckReader([@"%PDF-1.7\nnot really a PDF\n" writeToURL:damaged atomically:YES encoding:NSUTF8StringEncoding
                                                       error:nil], "damaged PDF written");

    MmrPdfReader* reader = [[MmrPdfReader alloc] initWithFrame:window.contentView.bounds];
    __block int changes = 0;
    reader.changed = ^{
        ++changes;
    };
    window.contentView = reader.view;
    reader.view.hidden = NO;
    CheckReader([reader openURL:wide page:5] == nil && reader.pageCount == 1 && reader.pageIndex == 0 &&
                changes > 0, "PDF opens, page clamped");
    CheckReader(reader.fitsWidth && reader.zoomPercent > 50 && reader.zoomPercent <= 200, "PDF fits the width");
    [reader zoomTo:150];
    CheckReader(reader.zoomPercent == 150 && !reader.fitsWidth, "PDF zoom");
    [reader setFrame:NSMakeRect(0, 0, 400, 300)];
    CheckReader(reader.zoomPercent == 150, "a fixed zoom survives resizing");
    [reader fitWidth];
    CheckReader(reader.fitsWidth && reader.zoomPercent <= 200, "PDF fit width again");
    CheckReader([reader openURL:narrow page:0] == nil && reader.fitsWidth && reader.zoomPercent == 200,
                "fit width stops at 200 %");

    NSString* message = [reader openURL:locked page:0];
    CheckReader([message isEqualToString:@"This PDF is password protected."], "locked PDF refused");
    message = [reader openURL:damaged page:0];
    CheckReader([message hasPrefix:@"Cannot open this PDF"], "damaged PDF refused");
    CheckReader(reader.pageCount == 1, "a refused file leaves the shown PDF");
    [reader close];
    CheckReader(reader.pageCount == 0, "closing releases the PDF");
    CheckPdfCommands(window, folder);
}

// The reader's translation path with a small dictionary: an English word
// shows its Chinese on hover, Chinese only when selected, and the menu
// offers Translate with the word.
static void CheckTranslation(NSWindow* window)
{
    State state;
    MmrController* controller = [[MmrController alloc] initWithState:&state];
    MmrReaderView* reader = [[MmrReaderView alloc] initWithFrame:NSMakeRect(0, 0, 500, 300)];
    reader.string = @"Looking at 中国 now";
    reader.editable = NO;
    reader.selectable = YES;
    reader.controller = controller;
    window.contentView = reader;
    [reader.layoutManager ensureLayoutForTextContainer:reader.textContainer];
    controller->reader_ = reader;
    controller->showingDocument_ = YES;
    MmrTranslator* translator = [[MmrTranslator alloc] initWithController:controller reader:reader];
    controller->translator_ = translator;
    [translator useDictionary:std::make_shared<core::Dictionary>(
        "看 看 [kan4] /to look at/to see/\n中國 中国 [Zhong1 guo2] /China/\n吃 吃 [chi1] /to eat/\n")];

    CheckReader([translator translateAtIndex:2 hover:YES] && translator.popupVisible,
                "hovering an English word shows a translation");
    NSString* shown = translator.popup.shownText;
    CheckReader([shown containsString:@"看"] && [shown containsString:@"kàn"] &&
                [shown containsString:@"to look at"] && [shown containsString:@"Looking \u2192 look"],
                "the popup shows headword, pinyin, senses and the word form");
    CheckReader([translator dismiss] && !translator.popupVisible, "Esc closes the popup");

    CheckReader(![translator translateAtIndex:11 hover:YES], "unselected Chinese is not translated on hover");
    [reader setSelectedRange:NSMakeRange(11, 2)];
    CheckReader([translator translateAtIndex:11 hover:YES], "selected Chinese is translated on hover");
    shown = translator.popup.shownText;
    CheckReader([shown containsString:@"中国"] && [shown containsString:@"Zhōng guó"] && [shown containsString:@"China"],
                "the Chinese selection shows its pinyin and meaning");
    [translator hide];

    const NSRect word = [reader firstRectForCharacterRange:NSMakeRange(11, 1) actualRange:nullptr];
    const NSPoint at = [window convertPointFromScreen:NSMakePoint(NSMidX(word), NSMidY(word))];
    NSEvent* click = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:at modifierFlags:0 timestamp:0
                                    windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    NSMenu* menu = [reader menuForEvent:click];
    CheckReader(menu.numberOfItems == 6 && [[menu itemAtIndex:0].title isEqualToString:@"Translate \u201c中国\u201d"] &&
                [menu itemAtIndex:0].enabled && [[menu itemAtIndex:2].title isEqualToString:@"Copy"] &&
                [[menu itemAtIndex:3].title isEqualToString:@"Select All"] &&
                [menu itemAtIndex:5].state == NSControlStateValueOff,
                "the reader menu offers Translate, Copy, Select All and Translate on Hover (off at first)");
    controller->translator_ = nil;
    window.contentView = nil;
}

// A book drawn as the reader draws it: its RTF read by AppKit and its
// pictures attached from inside the book. With MACMR_RENDER_DIR set, the
// page is also written there as a PNG, for a look at it.
static NSTextView* RenderBook(MmrController* controller, core::Tab& tab, const fs::path& path, CGFloat width)
{
    tab = core::Tab{};
    tab.path = path;
    tab.epub = true;
    core::RenderOptions options;
    options.widthTwips = static_cast<int>(width * 20);
    options.theme = core::Theme::AyuLight;
    core::Refresh(tab, false, options, BookFontCheck());
    NSTextView* view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, width, 100)];
    view.verticallyResizable = YES;
    view.textContainer.lineFragmentPadding = 0;
    NSData* rtf = [NSData dataWithBytes:tab.document.rtf.data() length:tab.document.rtf.size()];
    [view.textStorage setAttributedString:[[NSAttributedString alloc] initWithRTF:rtf documentAttributes:NULL]];
    core::LocatePositions(tab.document, U16(view.textStorage.string));
    [controller attachPictures:tab.document path:tab.path book:tab.book.get() to:view.textStorage width:width zoom:1.0];
    [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
    [view sizeToFit];
    if (const char* folder = std::getenv("MACMR_RENDER_DIR")) {
        NSBitmapImageRep* bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
        [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
        const fs::path png = fs::path(folder) / path.filename().replace_extension(".png");
        [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:NsUtf8(png.string())
                                                                                   atomically:YES];
    }
    return view;
}

static NSArray<NSTextAttachment*>* Attachments(NSTextStorage* storage)
{
    NSMutableArray<NSTextAttachment*>* found = [NSMutableArray array];
    [storage enumerateAttribute:NSAttachmentAttributeName inRange:NSMakeRange(0, storage.length) options:0
                     usingBlock:^(id value, NSRange range, BOOL* stop) {
                         (void)range;
                         (void)stop;
                         if ([value isKindOfClass:[NSTextAttachment class]]) [found addObject:value];
                     }];
    return found;
}

// An EPUB opens with its contents, its pictures from inside the book (a
// glyph picture at its em size) and its fonts.
static void CheckBook()
{
    State state;
    MmrController* controller = [[MmrController alloc] initWithState:&state];
    const fs::path data = MACMR_TEST_DATA;
    core::Tab tab;
    NSTextView* view = RenderBook(controller, tab, data / "book.epub", 500);
    NSString* text = view.textStorage.string;
    CheckReader(tab.document.headings.size() == 6 && tab.document.headings[0].title == u"Chapter One" &&
                [[text substringWithRange:NSMakeRange(static_cast<NSUInteger>(tab.document.headings[0].position), 11)]
                    isEqualToString:@"Chapter One"], "a book opens with its contents at their headings");
    NSArray<NSTextAttachment*>* pictures = Attachments(view.textStorage);
    CheckReader(pictures.count == 2 && pictures[0].image != nil &&
                NSWidth(pictures[0].bounds) == PixelSize(pictures[0].image).width,
                "a book's picture comes from inside it");
    const NSSize pixels = PixelSize(pictures[1].image);
    CheckReader(NSWidth(pictures[1].bounds) == std::round(0.8 * 12) &&
                NSHeight(pictures[1].bounds) == std::round(0.8 * 12 * pixels.height / pixels.width),
                "a glyph picture is drawn at its em size");

    view = RenderBook(controller, tab, data / "fonts.epub", 500);
    text = view.textStorage.string;
    const auto family = [&](NSString* word) {
        const NSRange at = [text rangeOfString:word];
        NSFont* font = at.location == NSNotFound ? nil
                                                 : [view.textStorage attribute:NSFontAttributeName atIndex:at.location
                                                                effectiveRange:NULL];
        return font.familyName ?: @"";
    };
    CheckReader([family(@"Quoted") isEqualToString:@"Georgia"] && [family(@"aside") isEqualToString:@"Courier New"] &&
                [family(@"typed") isEqualToString:@"Courier New"], "a book's fonts are used when installed");
    CheckReader(![family(@"Missing") isEqualToString:@"Georgia"] && ![family(@"Missing") isEqualToString:@"Courier New"],
                "a missing font falls back to the body font");
    if (const char* extra = std::getenv("MACMR_RENDER_BOOK")) {
        RenderBook(controller, tab, extra, 600);
    }
}

int main()
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        ReaderTestWindow* window = [[ReaderTestWindow alloc]
            initWithContentRect:NSMakeRect(0, 0, 500, 300)
                      styleMask:NSWindowStyleMaskTitled
                        backing:NSBackingStoreBuffered defer:NO];
        window.testKey = YES;
        MmrReaderView* reader = [[MmrReaderView alloc] initWithFrame:NSMakeRect(0, 0, 500, 300)];
        reader.string = @"Read-only reader\nSecond line";
        reader.editable = NO;
        reader.selectable = YES;
        reader.insertionPointColor = NSColor.redColor;
        window.contentView = reader;
        [window makeFirstResponder:reader];
        [reader setSelectedRange:NSMakeRange(3, 0)];
        [reader restartReaderCaret];
        CheckReader([reader readerCaretVisible], "focused read-only reader has a caret");
        NSRect first = [reader readerCaretRect];
        CheckReader(first.size.width == 2 && first.size.height > 0 &&
                    NSIntersectsRect(first, reader.bounds), "caret has a visible text position");
        NSData* visible = ReaderPixels(reader);
        window.testKey = NO;
        [reader restartReaderCaret];
        CheckReader(![reader readerCaretVisible], "inactive window hides the caret");
        CheckReader(![visible isEqualToData:ReaderPixels(reader)], "caret is actually painted");

        window.testKey = YES;
        [reader setSelectedRange:NSMakeRange(18, 0)];
        CheckReader(NSMinY([reader readerCaretRect]) > NSMinY(first), "caret follows selection to another line");
        [reader setSelectedRange:NSMakeRange(reader.string.length, 0)];
        CheckReader([reader readerCaretRect].size.height > 0, "caret works at the end of the document");
        [reader setSelectedRange:NSMakeRange(0, 4)];
        CheckReader(![reader readerCaretVisible], "text selection hides the caret");
        [reader setSelectedRange:NSMakeRange(3, 0)];
        [reader restartReaderCaret];
        visible = ReaderPixels(reader);
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        CheckReader(![visible isEqualToData:ReaderPixels(reader)], "caret blinks");
        [window makeFirstResponder:nil];
        CheckReader(![reader readerCaretVisible], "unfocused reader hides the caret");
        [window makeFirstResponder:reader];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        CheckReader([ReaderPixels(reader) isEqualToData:visible],
                    "refocusing restores the caret without moving the selection");
        reader.string = @"";
        [reader setSelectedRange:NSMakeRange(0, 0)];
        CheckReader([reader readerCaretRect].size.height > 0, "empty reader has valid caret geometry");
        reader.string = @"Line\n";
        [reader setSelectedRange:NSMakeRange(reader.string.length, 0)];
        CheckReader([reader readerCaretRect].origin.y > first.origin.y, "caret follows a trailing newline");
        CheckReader(!reader.editable, "reader remains read-only");
        CheckNavigation(reader, window);
        CheckHelp(window);
        CheckReaderLayout();
        CheckPdf(window);
        CheckTranslation(window);
        CheckBook();
        std::cout << "Reader caret, help, PDF, translation and book tests passed.\n";
    }
}
