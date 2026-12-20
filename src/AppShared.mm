/************************************************************************
 *
 *  MacMR - Application helpers
 *
 *  FILE:      AppShared.mm
 *
 *  PURPOSE:   Strings, colours, fonts and drawing shared by the views and
 *             the controller, and the welcome and help text.
 *
 *  Update:    2026.12 Split from MacmrApp.mm
 *
 ************************************************************************/

#include "AppShared.h"

#include <algorithm>
#include <cmath>

namespace macmr::app {

/*****************************************************************************
 * NsUtf8 / NsUtf16 / U16
 *
 * Paths and messages are UTF-8 in the core, reader text is UTF-16. A string
 * that is not valid UTF-8 becomes empty rather than nil, so it can never
 * reach an AppKit setter that rejects nil.
 *
 *****************************************************************************/
NSString* NsUtf8(const std::string& text)
{
    NSString* value = [[NSString alloc] initWithBytes:text.data()
                                               length:text.size()
                                             encoding:NSUTF8StringEncoding];
    return value != nil ? value : @"";
}

NSString* NsUtf16(const std::u16string& text)
{
    return [NSString stringWithCharacters:reinterpret_cast<const unichar*>(text.data())
                                   length:text.size()];
}

std::u16string U16(NSString* text)
{
    std::u16string value(text.length, u'\0');
    if (!value.empty()) {
        [text getCharacters:reinterpret_cast<unichar*>(value.data())
                      range:NSMakeRange(0, text.length)];
    }
    return value;
}

NSColor* Colour(std::uint32_t rgb)
{
    return [NSColor colorWithSRGBRed:static_cast<CGFloat>((rgb >> 16) & 0xff) / 255.0
                               green:static_cast<CGFloat>((rgb >> 8) & 0xff) / 255.0
                                blue:static_cast<CGFloat>(rgb & 0xff) / 255.0
                               alpha:1.0];
}

NSRect NsRect(const core::Rect& rect)
{
    return NSMakeRect(rect.x, rect.y, rect.width, rect.height);
}

NSFont* UiFont()
{
    return [NSFont systemFontOfSize:kUiFontSize];
}

NSFont* SmallFont()
{
    return [NSFont systemFontOfSize:kSmallFontSize];
}

/*****************************************************************************
 * DrawLabel
 *
 * WinMDV's Text(): one line, vertically centred, cut with an ellipsis when
 * it does not fit. Used only from drawRect: of the flipped chrome views.
 *
 *****************************************************************************/
void DrawLabel(NSString* text, NSRect rect, NSFont* font, NSColor* colour,
               NSTextAlignment alignment)
{
    if (rect.size.width <= 0 || text.length == 0) {
        return;
    }
    NSMutableParagraphStyle* paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    paragraph.alignment = alignment;
    NSDictionary* attributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: colour,
        NSParagraphStyleAttributeName: paragraph,
    };
    const CGFloat line = std::ceil(font.ascender - font.descender + font.leading);
    const NSRect box = NSMakeRect(rect.origin.x,
                                  rect.origin.y + (rect.size.height - line) / 2.0,
                                  rect.size.width, line);
    [text drawInRect:box withAttributes:attributes];
}

void Fill(NSRect rect, std::uint32_t rgb)
{
    [Colour(rgb) setFill];
    NSRectFill(rect);
}

// `over` laid on `base` at `percent`, for hover shades, as WinMDV's Mix().
std::uint32_t Mix(std::uint32_t base, std::uint32_t over, int percent)
{
    const auto blend = [&](int shift) {
        const int a = static_cast<int>((base >> shift) & 0xff);
        const int b = static_cast<int>((over >> shift) & 0xff);
        return static_cast<std::uint32_t>(a + (b - a) * percent / 100) << shift;
    };
    return blend(16) | blend(8) | blend(0);
}

// A tracking area over the whole view that reports moves and the exit,
// for views that light up what is under the mouse.
void TrackMouse(NSView* view)
{
    for (NSTrackingArea* area in view.trackingAreas) {
        [view removeTrackingArea:area];
    }
    [view addTrackingArea:[[NSTrackingArea alloc]
                              initWithRect:NSZeroRect
                                   options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                           NSTrackingActiveAlways | NSTrackingInVisibleRect
                                     owner:view
                                  userInfo:nil]];
}

// A picture's size in pixels, which is its size in points at 100 %, as
// WinMDV shows a picture's pixels 1:1. NSImage.size follows the file's DPI
// instead, so a 144 dpi screenshot would come out at half size.
NSSize PixelSize(NSImage* image)
{
    NSInteger width = 0;
    NSInteger height = 0;
    for (NSImageRep* rep in image.representations) {
        if (rep.pixelsWide > width) {
            width = rep.pixelsWide;
            height = rep.pixelsHigh;
        }
    }
    return width > 0 && height > 0 ? NSMakeSize(width, height) : image.size;
}

// The macOS screen with the menu bar is screens[0]; WinMDV's Top is
// measured down from the top of the primary monitor, so this is the line
// both are measured from.
CGFloat MainScreenTop()
{
    NSScreen* primary = [NSScreen screens].firstObject;
    return primary != nil ? NSMaxY(primary.frame) : 0;
}

bool OnSomeScreen(NSRect frame)
{
    for (NSScreen* screen in [NSScreen screens]) {
        if (NSIntersectsRect(screen.visibleFrame, frame)) {
            return true;
        }
    }
    return false;
}

NSString* WelcomeText()
{
    return @"MacMR\n\nMulti-Reader for macOS\n\n"
           @"Open Markdown or PDF files with ⌘O, or drop files into this window.\n\n"
           @"⌘F  Find     ⌃Tab  Switch tabs     ⌘W  Close tab\n"
           @"⌘B  Toggle contents     ⌘E  Edit externally\n"
           @"⌘T  Switch between Ayu Dark and Ayu Light\n"
           @"⌘P  Print or save as PDF\n"
           @"⌘? or F1  MacMR Help\n"
           @"⌘+ / ⌘−  Text size or PDF zoom     ⌘0  Normal size or PDF fit width\n"
           @"PDF: ⌥⌘G  Go to page     ⌘[ / ⌘]  Back / forward     ⌥⌘L / ⌥⌘R  Rotate\n\n"
           @"Your tabs and reading positions are saved in "
           @"~/Library/Application Support/MacMR/settings.ini.";
}

// WinMDV's Help Topics, with the Mac's keys, menus and places.
NSString* HelpMarkup()
{
    return @"# MacMR Help\n"
           @"MacMR is a fast, read-only Markdown, PDF and EPUB reader. Open .md, .txt, .pdf or .epub files with "
           @"**Open** or ⌘O, "
           @"drop them onto the window or the Dock icon, or choose MacMR in the Finder's Open With menu.\n"
           @"## Reading\n"
           @"- Up to 20 files open in tabs, in at most two rows of ten. The × or a middle-click closes a tab. "
           @"Point at a tab to see its full path.\n"
           @"- **Contents** shows the headings as a tree. Click one to go there; the current section follows as you "
           @"read. Right-click it for **Expand All** and **Collapse All** (Markdown, EPUB and PDF). Drag the divider "
           @"to resize the sidebar.\n"
           @"- Links to #headings scroll within the file, links to other .md files open in a new tab, and web and "
           @"mail links open in your browser or Mail.\n"
           @"- Local pictures are shown in the text; click one to open it in Preview or its own app.\n"
           @"- A file that changes on disk reloads by itself and keeps your place.\n"
           @"- A .txt file shows each line as a paragraph, as Chinese novels are written; hard-wrapped text such as "
           @"a Project Gutenberg book is joined into paragraphs instead. Chapter lines such as 第一章, 第十回, 序言, "
           @"Chapter 3 or Epilogue become headings in **Contents**, and the first line the title. Only the shown "
           @"text changes, never the file.\n"
           @"- Text files may be UTF-8, UTF-16, Chinese GB18030 (GBK, GB2312) or Windows-1252.\n"
           @"## Translation\n"
           @"- Chinese and English words in Markdown and text files can be looked up in the CC-CEDICT "
           @"dictionary that comes with MacMR.\n"
           @"- English: rest the mouse on a word for a moment to see its Chinese. Plain word forms are found too "
           @"(eating, books, tried).\n"
           @"- Chinese: select a word or phrase, then rest the mouse on the selection to see its pinyin and meanings. "
           @"Chinese has no spaces between words, so MacMR does not guess the word under the mouse by itself.\n"
           @"- Right-click or Control-click the text for **Translate** (the selection, or the word under the mouse, "
           @"Chinese included), **Copy**, **Select All** and **Translate on Hover**, which turns the hover "
           @"translation on or off for this document. It is off for a document opened for the first time.\n"
           @"- The translation closes when the mouse leaves the word, or with a click, a scroll, a key or Esc.\n"
           @"## EPUB books\n"
           @"EPUB books are shown like Markdown, so Find, the text size, themes and Print work as usual.\n"
           @"- **Contents** lists the book's own table of contents, first folded to the top level; it is filled in "
           @"from the book's contents pages or chapter lines when it lists only volumes.\n"
           @"- Links within the book move to their place; the book's pictures are shown in the text, and pictures "
           @"standing for rare characters at the size of the text.\n"
           @"- The book's fonts are used where they are installed (楷体 as Kaiti SC, and so on); headings, code, "
           @"sizes and colours stay MacMR's. Edit externally is off for books.\n"
           @"- Books with DRM cannot be shown; damaged books show why in the status line.\n"
           @"- macmr-convert, in MacMR.app/Contents/MacOS, converts .txt and .epub books to Markdown files beside "
           @"them (pictures in a <name>.images folder); -f converts again, -r includes the folders below.\n"
           @"## PDF\n"
           @"PDFs are shown by macOS PDFKit, fitted to the window width (at most 200%). The status line shows the "
           @"page and the zoom; click the page to go to another.\n"
           @"- **Contents** lists the PDF's own bookmarks; the entry you are reading is highlighted. Click **PAGES** "
           @"at the top of the sidebar for page thumbnails, **CONTENTS** to go back. A PDF without bookmarks shows "
           @"its pages.\n"
           @"- **Find** (⌘F) searches every page; Return or ⌘G goes to the next match, ⇧Return or ⇧⌘G to the "
           @"previous, Esc closes the bar.\n"
           @"- **Go** menu: Go to Page (⌥⌘G, a number or the label printed on the page), Back and Forward (⌘[ and "
           @"⌘]) through contents entries, links and pages jumped to, and the previous, next, first and last page.\n"
           @"- **View** menu: the text size keys, slider and ⌘ + scroll zoom from 10% to 800%; ⌘0 fits the width, "
           @"Fit Page (⌥⌘9) the whole page, Actual Size (⌥⌘0) 100%. Page Layout shows one or two pages side by "
           @"side, continuous or a page (or pair) at a time, with Book putting the cover alone. Rotate Left and "
           @"Right (⌥⌘L, ⌥⌘R) turn the pages; zoom and rotation are kept with the tab. Dark PDF Pages inverts the "
           @"pages in Ayu Dark; Show PDF Annotations hides comments and form fields.\n"
           @"- Select text with the mouse and copy it with ⌘C, or drag it to another app. Edit ▸ Copy Page as "
           @"Image (⌥⌘C) copies the whole page. Right-click for Copy, Look Up, Search with Google, Copy Page, "
           @"Rotate and the zoom.\n"
           @"- Links to pages move within the PDF and can be undone with Back; links to other PDFs and .md files "
           @"open a tab (at the page named by #page=N).\n"
           @"- A password-protected PDF asks for its password, kept until MacMR quits. File ▸ Document Info (⌘I) "
           @"shows the title, author, dates, page size and security. Print prints the PDF as it is; Edit externally "
           @"opens it in its default app, or Preview.\n"
           @"- The arrow keys move the caret, and the page scrolls a line at a time when the caret reaches the top "
           @"or bottom.\n"
           @"## Toolbar\n"
           @"Open\tOpen one or more Markdown, PDF or EPUB files\n"
           @"Find\tShow the find bar\n"
           @"Edit externally\tOpen the file at the line you are reading in the app that opens .md files: VS Code, "
           @"Xcode, Sublime Text, BBEdit, CotEditor, TextMate, MacVim or TextEdit\n"
           @"Reload\tRead the file again\n"
           @"Print\tPrint in Ayu Light; choose PDF ▸ Save as PDF in the print panel for a PDF\n"
           @"Contents\tShow or hide the contents sidebar\n"
           @"Ayu Dark / Light\tSwitch the theme\n"
           @"Help, About\tThis page, and the version\n"
           @"Buttons light up under the pointer. Edit externally, Reload and Print are muted while no file is open.\n"
           @"> To choose the editor, select a .md file in the Finder, choose File ▸ Get Info, pick the app under "
           @"Open with and click Change All. TextEdit can only go to the line once MacMR is allowed in System "
           @"Settings ▸ Privacy & Security ▸ Accessibility. Xcode opens Markdown at the top.\n"
           @"## Tab menu\n"
           @"Control-click or right-click a tab for **Copy File Name**, **Copy Full Path**, **Show in Finder**, "
           @"**Reload** and **Close**.\n"
           @"## Text size\n"
           @"One size, 50% to 250%, applies to the whole document and the contents. Drag the slider at the right of the "
           @"status line, click its small or large A, or use the keys below. Click the percentage for 100%.\n"
           @"## Shortcut keys\n"
           @"### Files and tabs\n"
           @"⌘O\tOpen files\n"
           @"⌘W\tClose the tab\n"
           @"⇧⌘W\tClose the window\n"
           @"⌃Tab / ⌃⇧Tab\tNext or previous tab\n"
           @"⌘} / ⌘{\tNext or previous tab\n"
           @"⌘1 … ⌘9\tGo to tab 1 … 9\n"
           @"⌘R or F5\tReload\n"
           @"⌘E\tEdit externally\n"
           @"⌘P\tPrint or save as PDF\n"
           @"⌘I\tPDF document info\n"
           @"### Reading\n"
           @"⌘F\tFind\n"
           @"⌘G / ⇧⌘G\tFind next or previous\n"
           @"F3 / ⇧F3\tFind next or previous\n"
           @"Esc\tClose the translation or the find bar\n"
           @"⌘B\tShow or hide the contents\n"
           @"F6\tMove between the contents and the document\n"
           @"⌘T\tSwitch between Ayu Dark and Ayu Light\n"
           @"⌃⌘F\tEnter or leave full screen\n"
           @"### PDF\n"
           @"⌥⌘G\tGo to page\n"
           @"⌘[ / ⌘]\tBack or forward\n"
           @"⌥⌘9\tFit page\n"
           @"⌥⌘0\tActual size\n"
           @"⌥⌘L / ⌥⌘R\tRotate left or right\n"
           @"⌥⌘C\tCopy page as image\n"
           @"### Text size\n"
           @"⌘= / ⌘−\tLarger or smaller text\n"
           @"⌘ + scroll\tLarger or smaller text\n"
           @"⌘0\tNormal size\n"
           @"### Help\n"
           @"⌘? or F1\tThis page\n"
           @"Esc or ⌘W\tClose this page\n"
           @"> On a MacBook keyboard, hold fn for F1, F3, F5 and F6, or turn on “Use F1, F2, etc. keys as standard "
           @"function keys” in System Settings ▸ Keyboard.\n"
           @"## Settings\n"
           @"Open tabs, reading positions, the window, the sidebar, the theme and the text size are kept in "
           @"~/Library/Application Support/MacMR/settings.ini. Each document, even after its tab is closed, "
           @"remembers where you were reading, its contents folding and its own Translate on Hover (off at "
           @"first), for the 200 most recently used documents.\n";
}

NSMenuItem* AddItem(NSMenu* menu, NSString* title, SEL action, NSString* key,
                    NSEventModifierFlags modifiers, id target, NSInteger tag)
{
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    item.keyEquivalentModifierMask = modifiers;
    item.target = target;
    item.tag = tag;
    [menu addItem:item];
    return item;
}

NSMenu* AddMenu(NSMenu* bar, NSString* title)
{
    NSMenuItem* holder = [[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""];
    NSMenu* menu = [[NSMenu alloc] initWithTitle:title];
    holder.submenu = menu;
    [bar addItem:holder];
    return menu;
}

} // namespace macmr::app
