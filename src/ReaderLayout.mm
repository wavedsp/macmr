/************************************************************************
 *
 *  MacMR - Reader layout
 *
 *  FILE:      ReaderLayout.mm
 *
 *  PURPOSE:   The layout Cocoa's RTF reader cannot express: table columns
 *             sized to their content and code blocks drawn as one filled
 *             box. Both run on the text storage after the RTF is read.
 *
 *  Update:    2026.12 Created for MacMR
 *
 ************************************************************************/

#include "AppShared.h"

#include <algorithm>
#include <cmath>
#include <map>
#include <vector>

namespace macmr::app {

namespace {

// The single line width of a run of reader text, laid out on its own.
CGFloat TextWidth(NSTextStorage* storage, NSRange range)
{
    if (range.length == 0) {
        return 0;
    }
    NSMutableAttributedString* piece = [[storage attributedSubstringFromRange:range] mutableCopy];
    [piece removeAttribute:NSParagraphStyleAttributeName range:NSMakeRange(0, piece.length)];
    const NSRect bounds = [piece boundingRectWithSize:NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX)
                                              options:NSStringDrawingUsesLineFragmentOrigin];
    return std::ceil(NSWidth(bounds));
}

bool Space(unichar ch)
{
    return ch == ' ' || ch == '\t' || ch == '\n' || ch == 0x2028 || ch == 0xa0;
}

struct Cell {
    NSTextTableBlock* block;
    CGFloat widest = 0;     // the whole text on one line
    CGFloat narrowest = 0;  // the longest word or picture, below which it overflows
};

// Measures one cell paragraph: each line (cells break at U+2028) for the
// natural width, each word for the minimum.
void Measure(NSTextStorage* storage, NSRange range, Cell& cell)
{
    NSString* text = storage.string;
    NSUInteger end = NSMaxRange(range);
    while (end > range.location && [text characterAtIndex:end - 1] == '\n') {
        --end;
    }
    NSUInteger line = range.location;
    NSUInteger word = range.location;
    for (NSUInteger at = range.location; at <= end; ++at) {
        const bool last = at == end;
        const unichar ch = last ? ' ' : [text characterAtIndex:at];
        if (last || ch == 0x2028) {
            cell.widest = std::max(cell.widest, TextWidth(storage, NSMakeRange(line, at - line)));
            line = at + 1;
        }
        if (Space(ch)) {
            cell.narrowest = std::max(cell.narrowest, TextWidth(storage, NSMakeRange(word, at - word)));
            word = at + 1;
        }
    }
}

CGFloat Extra(NSTextBlock* block, NSRectEdge edge)
{
    return [block widthForLayer:NSTextBlockPadding edge:edge] + [block widthForLayer:NSTextBlockBorder edge:edge] +
           [block widthForLayer:NSTextBlockMargin edge:edge];
}

// The widths clamp(cap, lower[i], upper[i]) with the one cap that makes
// them add up to `room` (lower must add up to no more than room, upper to
// no less): the columns that want little get all of it, the rest share
// what is left equally.
std::vector<CGFloat> Level(const std::vector<CGFloat>& lower, const std::vector<CGFloat>& upper, CGFloat room)
{
    const auto total = [&](CGFloat cap) {
        CGFloat sum = 0;
        for (size_t i = 0; i < lower.size(); ++i) {
            sum += std::clamp(cap, lower[i], upper[i]);
        }
        return sum;
    };
    CGFloat low = 0;
    CGFloat high = *std::max_element(upper.begin(), upper.end());
    for (int step = 0; step < 40; ++step) {
        const CGFloat middle = (low + high) / 2;
        (total(middle) > room ? high : low) = middle;
    }
    std::vector<CGFloat> widths(lower.size());
    for (size_t i = 0; i < lower.size(); ++i) {
        widths[i] = std::floor(std::clamp(low, lower[i], upper[i]));
    }
    return widths;
}

// Column widths by HTML's automatic table layout. Each column has a
// min-content width (its longest word or picture) and a max-content width
// (its widest cell on one line). When every column fits at max-content it
// gets that and the table is only as wide as it needs; else each column
// gets its min-content plus a share of the room left in proportion to how
// much more it wants.
//
// When even the min-content widths do not fit, a browser lets the table
// overflow and scroll sideways. The reader cannot, so it breaks words where
// that costs least: a column whose whole content is short (up to
// `shortest`) keeps it on one line, the rest first get the word width most
// of their cells need (`typical`), so one very long value breaks rather
// than its whole column, and what is left goes to the columns with longer
// words, the narrowest wants first.
std::vector<CGFloat> ColumnWidths(const std::vector<CGFloat>& widest, const std::vector<CGFloat>& narrowest,
                                  const std::vector<CGFloat>& typical, CGFloat room, CGFloat shortest)
{
    const size_t count = widest.size();
    std::vector<CGFloat> most(count);
    CGFloat wanted = 0;
    CGFloat least = 0;
    for (size_t i = 0; i < count; ++i) {
        most[i] = std::max(widest[i], narrowest[i]);
        wanted += most[i];
        least += narrowest[i];
    }
    if (wanted <= room) {
        return most;
    }
    std::vector<CGFloat> widths(count);
    if (least <= room) {
        for (size_t i = 0; i < count; ++i) {
            widths[i] = std::floor(narrowest[i] + (most[i] - narrowest[i]) * (room - least) / (wanted - least));
        }
        return widths;
    }
    std::vector<CGFloat> lower(count);
    std::vector<CGFloat> upper(count);
    CGFloat needed = 0;
    for (size_t i = 0; i < count; ++i) {
        const bool whole = most[i] <= shortest;
        upper[i] = whole ? most[i] : narrowest[i];
        lower[i] = whole ? most[i] : std::min(typical[i], narrowest[i]);
        needed += lower[i];
    }
    if (needed > room) {
        return Level(std::vector<CGFloat>(count, 0), lower, room);
    }
    return Level(lower, upper, room);
}

} // namespace

/*****************************************************************************
 * FitTables
 *
 * Cocoa reads every RTF table with the automatic layout and no widths,
 * which leaves the columns close to equal whatever they hold. Each
 * table's columns are measured here with the real fonts and pictures and
 * fixed to widths that fit `width`, so short columns stay narrow and the
 * long ones get the room. A table narrower than the page keeps its own
 * width, as on GitHub.
 *
 *****************************************************************************/
void FitTables(NSTextStorage* storage, CGFloat width)
{
    std::vector<NSTextTable*> tables;
    std::map<NSTextTable*, std::vector<Cell>> cells;
    std::map<NSTextTableBlock*, size_t> places;   // a block's entry in its table's cells
    // Content up to this wide counts as short: about 14 em of the table's
    // text, so it follows the text size.
    std::map<NSTextTable*, CGFloat> shortest;
    auto* shortestRef = &shortest;
    auto* tablesRef = &tables;
    auto* cellsRef = &cells;
    auto* placesRef = &places;
    [storage enumerateAttribute:NSParagraphStyleAttributeName
                        inRange:NSMakeRange(0, storage.length)
                        options:0
                     usingBlock:^(NSParagraphStyle* style, NSRange range, BOOL* stop) {
        (void)stop;
        for (NSTextBlock* block in style.textBlocks) {
            if (![block isKindOfClass:NSTextTableBlock.class]) {
                continue;
            }
            NSTextTableBlock* cellBlock = static_cast<NSTextTableBlock*>(block);
            NSTextTable* table = cellBlock.table;
            if (cellsRef->find(table) == cellsRef->end()) {
                tablesRef->push_back(table);
                NSFont* font = [storage attribute:NSFontAttributeName atIndex:range.location effectiveRange:NULL];
                (*shortestRef)[table] = 14 * (font ? font.pointSize : 11);
            }
            auto& list = (*cellsRef)[table];
            // A cell with several attribute runs is met more than once; its
            // measures add up into one entry.
            const auto place = placesRef->emplace(cellBlock, list.size());
            if (place.second) {
                list.push_back({cellBlock});
            }
            Measure(storage, range, list[place.first->second]);
        }
    }];

    for (NSTextTable* table : tables) {
        const auto& list = cells[table];
        const size_t count = static_cast<size_t>(std::max<NSUInteger>(1, table.numberOfColumns));
        std::vector<CGFloat> widest(count, 0);
        std::vector<CGFloat> narrowest(count, 0);
        std::vector<CGFloat> extra(count, 0);
        std::vector<std::vector<CGFloat>> words(count);
        for (const Cell& cell : list) {
            const size_t column = std::min(count - 1, static_cast<size_t>(std::max<NSInteger>(0, cell.block.startingColumn)));
            widest[column] = std::max(widest[column], cell.widest);
            narrowest[column] = std::max(narrowest[column], cell.narrowest);
            words[column].push_back(cell.narrowest);
            extra[column] = std::max(extra[column], Extra(cell.block, NSMinXEdge) + Extra(cell.block, NSMaxXEdge));
        }
        // The longest word of the cell at the 90th percentile.
        std::vector<CGFloat> typical(count, 0);
        for (size_t column = 0; column < count; ++column) {
            auto& sizes = words[column];
            if (sizes.empty()) {
                continue;
            }
            const size_t at = (sizes.size() - 1) * 9 / 10;
            std::nth_element(sizes.begin(), sizes.begin() + static_cast<std::ptrdiff_t>(at), sizes.end());
            typical[column] = sizes[at];
        }
        CGFloat room = width - Extra(table, NSMinXEdge) - Extra(table, NSMaxXEdge) - 1;
        for (const CGFloat value : extra) {
            room -= value;
        }
        const auto widths = ColumnWidths(widest, narrowest, typical, std::max<CGFloat>(count * 8, room), shortest[table]);
        for (const Cell& cell : list) {
            const size_t column = std::min(count - 1, static_cast<size_t>(std::max<NSInteger>(0, cell.block.startingColumn)));
            [cell.block setValue:std::max<CGFloat>(4, widths[column]) type:NSTextBlockAbsoluteValueType
                    forDimension:NSTextBlockWidth];
        }
        table.layoutAlgorithm = NSTextTableFixedLayoutAlgorithm;
        table.collapsesBorders = YES;
    }
    if (!tables.empty()) {
        [storage edited:NSTextStorageEditedAttributes range:NSMakeRange(0, storage.length) changeInLength:0];
    }
}

/*****************************************************************************
 * BoxCodeBlocks
 *
 * A code block is one paragraph whose characters carry the code fill; on
 * its own that shades only the text of each line, ragged at the right.
 * Each block found in the reader becomes an NSTextBlock instead: the fill
 * spans the text width (less any list or quote indent), with even padding
 * and a hairline border, whatever the lines' lengths.
 *
 *****************************************************************************/
void BoxCodeBlocks(NSTextStorage* storage, const core::Document& document, CGFloat zoom)
{
    NSString* text = storage.string;
    const NSUInteger length = text.length;
    [storage beginEditing];
    for (const core::CodeBlock& code : document.codeBlocks) {
        if (code.position < 0 || static_cast<NSUInteger>(code.position) >= length) {
            continue;
        }
        const NSRange range = [text paragraphRangeForRange:NSMakeRange(static_cast<NSUInteger>(code.position), 0)];
        NSColor* fill = [storage attribute:NSBackgroundColorAttributeName atIndex:range.location effectiveRange:NULL];
        NSParagraphStyle* style = [storage attribute:NSParagraphStyleAttributeName atIndex:range.location
                                      effectiveRange:NULL];
        if (fill == nil || style.textBlocks.count != 0) {
            continue;
        }
        // A shade darker than the fill on a light page, lighter on a dark one.
        NSColor* rgb = [fill colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        const bool lightFill = rgb != nil && rgb.brightnessComponent > 0.5;
        NSColor* border = [fill blendedColorWithFraction:lightFill ? 0.08 : 0.10
                                                 ofColor:lightFill ? NSColor.blackColor : NSColor.whiteColor];
        if (border == nil) {
            border = fill;
        }

        // A one cell table at the full width: a bare NSTextBlock is only as
        // wide as it is told, and a percentage would not leave room for the
        // padding.
        NSTextTable* table = [[NSTextTable alloc] init];
        table.numberOfColumns = 1;
        table.layoutAlgorithm = NSTextTableAutomaticLayoutAlgorithm;
        [table setValue:100 type:NSTextBlockPercentageValueType forDimension:NSTextBlockWidth];
        NSTextTableBlock* box = [[NSTextTableBlock alloc] initWithTable:table startingRow:0 rowSpan:1
                                                         startingColumn:0 columnSpan:1];
        box.backgroundColor = fill;
        [box setBorderColor:border];
        [box setWidth:1 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockBorder];
        [box setWidth:std::round(8 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding
                 edge:NSMinYEdge];
        [box setWidth:std::round(8 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding
                 edge:NSMaxYEdge];
        [box setWidth:std::round(12 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding
                 edge:NSMinXEdge];
        [box setWidth:std::round(12 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding
                 edge:NSMaxXEdge];
        // The renderer's indents are twips at 100 %.
        const CGFloat indent = (code.listDepth * 320.0 + code.quoteDepth * 280.0) * zoom / 20.0;
        [table setWidth:indent type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMinXEdge];
        [table setWidth:std::round(4 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin
                   edge:NSMinYEdge];
        [table setWidth:std::round(10 * zoom) type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin
                   edge:NSMaxYEdge];

        NSMutableParagraphStyle* boxed = [style mutableCopy];
        boxed.firstLineHeadIndent = 0;
        boxed.headIndent = 0;
        boxed.tailIndent = 0;
        boxed.paragraphSpacing = 0;
        boxed.paragraphSpacingBefore = 0;
        boxed.textBlocks = @[ box ];
        [storage addAttribute:NSParagraphStyleAttributeName value:boxed range:range];
        [storage removeAttribute:NSBackgroundColorAttributeName range:range];
    }
    [storage endEditing];
}

} // namespace macmr::app
