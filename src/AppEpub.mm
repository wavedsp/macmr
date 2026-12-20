/************************************************************************
 *
 *  MacMR - EPUB books and the contents menu
 *
 *  FILE:      AppEpub.mm
 *
 *  PURPOSE:   The controller's book half: the installed-font check the
 *             core reads a book's fonts with, pictures from inside the
 *             book, links within it and the book part of the smoke test.
 *             Also the contents pane's Expand All / Collapse All menu, for
 *             headings, a book's contents and a PDF's outline alike.
 *             Port of the EPUB parts of WinMR's main.cpp.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "AppShared.h"

#include <algorithm>
#include <sstream>
#include <stdexcept>

namespace macmr::app {

/*****************************************************************************
 * BookFontCheck
 *
 * WinMR asks EnumFontFamilies; here the installed families, by lower case
 * name, are listed once. Chinese and Windows names are mapped to the Mac's
 * own faces by the core before they get here.
 *
 *****************************************************************************/
core::epub::FontCheck BookFontCheck()
{
    static NSDictionary<NSString*, NSString*>* families = [] {
        NSMutableDictionary<NSString*, NSString*>* names = [NSMutableDictionary dictionary];
        for (NSString* family in [[NSFontManager sharedFontManager] availableFontFamilies]) {
            names[family.lowercaseString] = family;
        }
        return [names copy];
    }();
    return [](const std::u16string& name) -> std::u16string {
        NSString* found = families[NsUtf16(name).lowercaseString];
        return found != nil ? U16(found) : std::u16string();
    };
}

} // namespace macmr::app

@implementation MmrController (Epub)

/*****************************************************************************
 * pictureFor:path:book:
 *
 * A book's picture ("epub-picture:N") is read from inside it, and cached
 * under the book file's size and time so a reload of a changed book reads
 * it again; any other picture is a local file.
 *
 *****************************************************************************/
- (NSImage*)pictureFor:(const std::u16string&)target path:(const fs::path&)path book:(const core::epub::Book*)book
{
    size_t index = 0;
    if (book == nullptr || !core::epub::PictureIndex(target, index)) {
        const auto file = core::PictureFile(target, path);
        return file ? [self pictureAt:*file] : nil;
    }
    if (index >= book->pictures.size()) {
        return nil;
    }
    std::error_code error;
    const auto size = fs::file_size(path, error);
    const auto time = error ? fs::file_time_type{} : fs::last_write_time(path, error);
    NSString* key = [NSString stringWithFormat:@"%@|%llu|%lld|epub-picture:%zu", NsUtf8(path.string()),
                                               static_cast<unsigned long long>(error ? 0 : size),
                                               static_cast<long long>(time.time_since_epoch().count()), index];
    NSImage* image = [pictures_ objectForKey:key];
    if (image == nil) {
        const auto bytes = book->Picture(index);
        if (bytes.empty()) {
            return nil;
        }
        image = [[NSImage alloc] initWithData:[NSData dataWithBytes:bytes.data() length:bytes.size()]];
        if (image == nil || !image.valid || PixelSize(image).width < 1) {
            return nil;
        }
        [pictures_ setObject:image forKey:key];
    }
    return image;
}

/*****************************************************************************
 * jumpToBookLink:
 *
 * WinMR's JumpToAnchor: a link within the book ("#epub-N") puts the caret
 * at its target. NO when it is not one, or leads outside the text.
 *
 *****************************************************************************/
- (bool)jumpToBookLink:(const std::u16string&)target
{
    const core::Tab* tab = state_->model.Current();
    const long found = tab != nullptr ? core::BookLinkPosition(*tab, target) : -1;
    if (found < 0) {
        return false;
    }
    const long position = std::min<long>(found, static_cast<long>(storage_.length));
    [window_ makeFirstResponder:reader_];
    [reader_ setSelectedRange:NSMakeRange(static_cast<NSUInteger>(position), 0)];
    [self revealPosition:position];
    return true;
}

/*****************************************************************************
 * smokeTestBook:matched:
 *
 * WinMR's book report: title, contents entries (and how many repeat the
 * text they lead to), pictures in the book and shown, and the first link
 * within the book that moves the caret. A link may rightly lead to where
 * it sits (a contents page pointing at its own file), so only fail when
 * none move. Edit Externally must be muted.
 *
 *****************************************************************************/
- (std::string)smokeTestBook:(const std::u16string&)text matched:(size_t)matched
{
    const core::Tab* tab = state_->model.Current();
    if (tab == nullptr || !tab->book) {
        return {};
    }
    NSMenuItem* edit = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(editExternally:) keyEquivalent:@""];
    if ([self validateMenuItem:edit]) {
        throw std::runtime_error("Edit externally is not muted for a book.");
    }
    const auto book = tab->book;
    std::ostringstream report;
    report << "book_title=" << core::ToUtf8(book->title) << "\nbook_contents=" << book->contents.size()
           << "\nbook_contents_matched=" << matched << "\nbook_pictures=" << book->pictures.size()
           << "\nbook_pictures_shown=" << std::count(text.begin(), text.end(), u'\ufffc');
    __block size_t attached = 0;
    [storage_ enumerateAttribute:NSAttachmentAttributeName
                         inRange:NSMakeRange(0, storage_.length)
                         options:0
                      usingBlock:^(id value, NSRange range, BOOL* stop) {
                          (void)range;
                          (void)stop;
                          if ([value isKindOfClass:[NSTextAttachment class]] &&
                              static_cast<NSTextAttachment*>(value).image != nil) {
                              ++attached;
                          }
                      }];
    report << "\nbook_pictures_drawn=" << attached << "\nbook_fonts=" << book->fonts.faces.size() << "\n";
    bool tried = false;
    bool moved = false;
    const std::vector<core::Link> links = tab->document.links;
    for (const auto& link : links) {
        size_t index = 0;
        if (link.start < 0 || link.target.empty() || link.target[0] != u'#' ||
            !core::epub::LinkIndex(link.target, index) || core::BookLinkPosition(*tab, link.target) < 0) {
            continue;
        }
        [self openLink:link.target];
        tried = true;
        const long at = static_cast<long>(reader_.selectedRange.location);
        if (at == link.start) {
            continue;
        }
        moved = true;
        auto landed = text.substr(std::min(text.size(), static_cast<size_t>(at)), 40);
        if (const auto end = landed.find_first_of(u"\r\n\u2028\u2029"); end != std::u16string::npos) {
            landed.resize(end);
        }
        report << "book_link=" << core::ToUtf8(link.label) << "\nbook_link_target=" << core::ToUtf8(landed) << "\n";
        break;
    }
    if (tried && !moved) {
        throw std::runtime_error("No link within the book moved.");
    }
    return report.str();
}

// ===== Contents menu =====

/*****************************************************************************
 * contentsMenu / expandAllContents: / collapseAllContents:
 *
 * WinMR's right-click menu on the contents: unfold every entry, or fold
 * the tree to its top level. The folds are the tab's, as if made by hand,
 * so they are kept across reloads and sessions.
 *
 *****************************************************************************/
- (NSMenu*)contentsMenu
{
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Contents"];
    AddItem(menu, @"Expand All", @selector(expandAllContents:), @"", 0, self);
    AddItem(menu, @"Collapse All", @selector(collapseAllContents:), @"", 0, self);
    return menu;
}

// Whether any listed entry has entries under it to fold.
- (bool)contentsCanFold
{
    for (MmrHeadingNode* node in nodes_) {
        if (node.children.count != 0) {
            return true;
        }
    }
    return false;
}

- (void)foldAllContents:(bool)folded
{
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr || nodes_.count == 0) {
        return;
    }
    if (pdfOutline_) {
        // Every parent noted against what the PDF itself asks for.
        tab->collapsed.clear();
        for (MmrHeadingNode* node in nodes_) {
            if (node.children.count != 0) {
                tab->collapsed.insert(PdfFoldKey(node.index, !folded));
            }
        }
        [self rebuildPdfOutline];
    } else {
        tab->collapsed = folded ? core::ParentSlugs(tab->document) : std::set<std::u16string>{};
        [self rebuildOutline];
    }
    [self followScroll];
}

- (IBAction)expandAllContents:(id)sender
{
    (void)sender;
    [self foldAllContents:false];
}

- (IBAction)collapseAllContents:(id)sender
{
    (void)sender;
    [self foldAllContents:true];
}

/*****************************************************************************
 * smokeTestContents
 *
 * Collapse All leaves only the top level in the tree, Expand All every
 * entry; the tab's own folds are put back afterwards.
 *
 *****************************************************************************/
- (std::string)smokeTestContents
{
    core::Tab* tab = state_->model.Current();
    if (tab == nullptr || ![self contentsCanFold]) {
        return "contents_menu=none\n";
    }
    NSMenu* menu = outline_.menu;
    if (menu.numberOfItems != 2 || ![[menu itemAtIndex:0].title isEqualToString:@"Expand All"] ||
        ![[menu itemAtIndex:1].title isEqualToString:@"Collapse All"]) {
        throw std::runtime_error("Contents menu missing.");
    }
    const auto kept = tab->collapsed;
    [self collapseAllContents:[menu itemAtIndex:1]];
    const NSInteger folded = outline_.numberOfRows;
    [self expandAllContents:[menu itemAtIndex:0]];
    const NSInteger unfolded = outline_.numberOfRows;
    const NSInteger roots = static_cast<NSInteger>(roots_.count);
    const NSInteger all = static_cast<NSInteger>(nodes_.count);
    tab->collapsed = kept;
    if (pdfOutline_) {
        [self rebuildPdfOutline];
    } else {
        [self rebuildOutline];
    }
    if (folded != roots || unfolded != all) {
        throw std::runtime_error("Expand All / Collapse All failed.");
    }
    std::ostringstream report;
    report << "contents_menu=pass\ncontents_top_level=" << roots << "\n";
    return report.str();
}

@end
