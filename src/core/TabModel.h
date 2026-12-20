/************************************************************************
 *
 *  MacMR - Tabs, Session and Layout Model
 *
 *  FILE:      core/TabModel.h
 *
 *  PURPOSE:   Everything about MacMR's tabs that does not need AppKit:
 *             the 20 tab limit and the report of refused files, loading
 *             and reloading a tab's file with WinMDV's stamp rules, the
 *             saved session, link classification, the contents outline,
 *             and the arithmetic of the two-row tab strip, the toolbar and
 *             the minimum window width. Kept here, out of the Cocoa code,
 *             so all of it is exercised by the tests on any platform.
 *
 *             Layout values are in points, which on the Mac play the part
 *             WinMDV's 96 dpi pixels play on Windows; the numbers are the
 *             same.
 *
 *  Update:    2026.11 Created for MacMDV, port of WinMDV
 *
 ************************************************************************/

#pragma once

#include "core/Epub.h"
#include "core/MdDocument.h"
#include "core/PlainText.h"
#include "core/Settings.h"

#include <cstdint>
#include <filesystem>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace macmr::core {

// ===== Limits =====

// Twenty files fit two readable rows of ten; WinMDV has the same cap.
constexpr size_t kMaxTabs = 20;
constexpr size_t kTabsPerRow = 10;
// A sidebar beyond this many headings is slow to build and no help to read.
constexpr size_t kMaxContents = 2000;
// Older WinMDV sessions could hold 100 tabs; nothing past that is read.
constexpr long kMaxSavedTabs = 100;
// Documents remembered in settings.ini's [History], open or not.
constexpr size_t kMaxHistory = 200;

// ===== Tabs =====

// A file's modification time and size, compared to notice a change on disk.
struct FileStamp {
  std::filesystem::file_time_type modified{};
  std::uintmax_t size = 0;
  bool operator==(const FileStamp& other) const { return modified == other.modified && size == other.size; }
  bool operator!=(const FileStamp& other) const { return !(*this == other); }
};

// Empty when the file cannot be examined (deleted, renamed, unreadable).
std::optional<FileStamp> StampOf(const std::filesystem::path& path);

struct Tab {
  std::filesystem::path path;
  std::string source;               // UTF-8 Markdown of the last good read
  std::vector<LineEdit> sourceEdits; // chapter lines of a .txt file made headings in `source`
  Document document;
  Encoding encoding = Encoding::Unknown;
  FileStamp stamp;
  bool loaded = false;              // a good copy has been read at least once
  // Reading position, in points from the top of the document.
  double scroll = 0;
  // A reload shorter than the old file clamps the scroll; `scroll` keeps the
  // wanted place while the view stays parked at `clampedAt`, so the place
  // comes back when the full file does.
  bool clamped = false;
  double clampedAt = 0;
  std::set<std::u16string> collapsed;   // folded contents entries, by slug
  // The options the document was rendered with; a change re-renders.
  int renderWidth = 0;
  int renderZoom = 0;
  Theme renderTheme = Theme::AyuDark;
  // Shown by PDFKit instead of rendered; `scroll` then holds the page index
  // and `source` and `document` stay empty.
  bool pdf = false;
  // A PDF's zoom (kPdfFitWidth, kPdfFitPage or a percentage) and the
  // rotation added to its pages (0, 90, 180 or 270); both are saved.
  int pdfZoom = 0;
  int pdfRotation = 0;
  // An EPUB book, read into Markdown (`source` is book->markdown); its
  // table of contents replaces the headings. `folded` is set once the
  // contents have been folded to the top level on first opening, and is
  // saved, so the reader's own folding is kept from then on.
  bool epub = false;
  std::shared_ptr<const epub::Book> book;
  bool folded = false;
  // Resting the mouse on a word shows its translation; per document, off
  // for a document never opened before.
  bool hoverTranslate = false;
};

// What a document remembers in [History] once it has been opened, kept
// after its tab is closed: where it was being read, its contents folding,
// a PDF's zoom and rotation, and its own Translate on Hover.
struct DocumentRecord {
  std::filesystem::path path;
  double scroll = 0;
  int pdfZoom = 0;
  int pdfRotation = 0;
  bool folded = false;
  std::set<std::u16string> collapsed;
  bool hoverTranslate = false;
};

// A ".pdf" file (any letter case), or one that starts with "%PDF-".
bool IsPdfFile(const std::filesystem::path& path);

enum class AddOutcome { Added, Selected, Refused, NotFound };

class TabModel {
public:
  std::vector<Tab> tabs;
  int active = -1;
  // Files turned away by the tab limit since the last TakeRefused.
  std::vector<std::filesystem::path> refused;
  // The documents' records, most recently used first. Opening, selecting
  // or closing a tab moves its document to the front; past kMaxHistory the
  // oldest records go, but never one of an open tab.
  std::vector<DocumentRecord> history;

  // Selects the file's tab, adding one if needed. The path is made absolute
  // and canonical, and an existing tab for the same file (another spelling,
  // other letter case on a case-insensitive volume, a hard link) is reused.
  // At kMaxTabs a new file goes to `refused` instead. A new tab takes its
  // document's record from `history`.
  AddOutcome Add(const std::filesystem::path& input);
  void Close(int index);
  void Select(int index);
  // Index of the tab `step` places away, wrapping round; -1 with no tabs.
  int Neighbour(int step) const;
  int Rows() const { return tabs.size() > kTabsPerRow ? 2 : 1; }
  Tab* Current();
  const Tab* Current() const;
  std::vector<std::filesystem::path> TakeRefused();

  // The tab takes its document's record, if there is one.
  void ApplyRecord(Tab& tab) const;
  // Stores the tab's state in its record; `used` also moves the record to
  // the front, otherwise a new record goes to the front and an existing
  // one stays in place.
  void Remember(const Tab& tab, bool used = true);
};

// True when the file's stamp has moved on from the tab's. A file that
// cannot be examined right now counts as unchanged.
bool HasChanged(const Tab& tab);

// WinMDV's LoadCurrent without the window: reads the file when it is new or
// `reload` is set or its stamp moved, otherwise re-renders only if the
// options changed (width only matters to tables). Throws on any failure and
// leaves the tab's last good document untouched. On a first load the stamp
// is taken before reading, so a file that fails is retried only once it
// changes, not on every poll.
// An EPUB is read with `fonts` (see Epub.h) and drawn with the book's
// fonts and pictures.
void Refresh(Tab& tab, bool reload, const RenderOptions& options, const epub::FontCheck& fonts = {});

// ===== Books =====

// The reader position Markdown byte `offset` is expected at: the start of
// the first run of text at or after it.
long ReaderPosition(const Document& document, size_t offset);

// Renders with a book's pictures ("epub-picture:N") and fonts. `book` is
// kept alive by the picture check; `options.fonts` points into it.
void UseBook(const std::shared_ptr<const epub::Book>& book, RenderOptions& options);

// A book with a table of contents lists it in the sidebar instead of the
// headings of its text. Slugs are the entry's place, "2.1.3", so folding
// is remembered by place.
void ApplyContents(Document& document, const epub::Book& book);

// The slugs of every listed heading that has children: the whole outline
// folded to its top level.
std::set<std::u16string> ParentSlugs(const Document& document, size_t limit = kMaxContents);

// Where a link within a book ("#epub-N") leads in the reader, using the
// difference found for the nearest contents entry at or above it; -1 when
// the link is not one or its target is not in the book.
long BookLinkPosition(const Tab& tab, std::u16string_view target);

// ===== Messages =====

std::string RefusedMessage(const std::vector<std::filesystem::path>& refused);
std::string RefusedStatus(size_t count);
std::string DocumentStatus(const Tab& tab);
// "path  |  Page 3 of 12  |  120%  |  PDFKit"; `page` counts from 0.
std::string PdfStatus(const Tab& tab, long page, long pages, int zoomPercent);

// ===== PDF =====

// Tab::pdfZoom values that follow the window instead of a fixed percentage.
constexpr int kPdfFitWidth = 0;
constexpr int kPdfFitPage = -1;
// A fixed PDF zoom, in percent.
constexpr int kMinPdfZoom = 10;
constexpr int kMaxPdfZoom = 800;

int ClampPdfZoom(long percent);
// The next preset zoom above (`direction` > 0) or below the given one, as
// Preview steps: 10, 25, 50, 75, 100, 125, 150, 200, 300, 400, 600, 800.
int StepPdfZoom(int percent, int direction);
// 0, 90, 180 or 270 for any multiple of 90, negative ones included.
int NormalRotation(long degrees);

// Where a PDF contents entry points: a page counted from 0 (-1 when it
// has none) and the height on it in PDF units, larger being higher up.
struct PdfPlace {
  long page = -1;
  double top = 0;
};

// The contents entry being read at `place`: the last-placed entry at or
// above it, the later in the list on a tie; -1 when every entry is below.
long PdfEntryAt(const std::vector<PdfPlace>& entries, PdfPlace place);

// The page typed into "Go to Page", 1 to `pages`, as an index from 0; -1
// when the text is not a whole number in range.
long ParsePageNumber(std::string_view text, long pages);

// ===== Session =====

// Text size of the documents and the contents, in percent.
constexpr int kMinTextScale = 50;
constexpr int kMaxTextScale = 250;
constexpr int kTextScaleStep = 10;

// To the nearest step, within the range.
int SnapScale(long percent);

// The window-wide part of the session.
struct ViewState {
  int sidebarWidth = 280;     // points, 180 to 600
  bool tocVisible = true;
  Theme theme = Theme::AyuDark;
  int textScale = 100;        // percent, kMinTextScale to kMaxTextScale
  // How PDFs are shown, for every PDF tab.
  int pdfLayout = 0;          // 0 one page continuous, 1 one page, 2 two continuous, 3 two
  bool pdfBook = false;       // two pages: the first page alone, as a cover
  bool pdfThumbnails = false; // the sidebar shows pages instead of contents
  bool pdfDarkPages = false;  // pages inverted to dark while the theme is dark
  bool pdfAnnotations = true; // comments, highlights and form fields shown
};

ViewState ReadViewState(const Settings& settings);

// Reads [History] into `model.history`, then lists the saved tabs without
// loading them; each loads when first shown and takes its record. Files
// that have gone are dropped quietly, the active index follows the
// survivors, and files beyond kMaxTabs land in `model.refused`. Per-tab
// keys of an older [MacMR] section are used for a tab without a record.
void RestoreTabs(const Settings& settings, TabModel& model);

// Writes Count, Active, the view state and File for every tab into
// [MacMR], erasing entries left over from a longer session or an older
// version, and every record into [History] after remembering the open
// tabs' current state.
void WriteSession(Settings& settings, TabModel& model, const ViewState& view);

// Window frame in screen points, top measured down from the top of the
// main screen as WinMDV's Top is.
struct WindowFrame {
  long left = 0;
  long top = 0;
  long width = 0;
  long height = 0;
};

std::optional<WindowFrame> ReadWindowFrame(const Settings& settings);
void WriteWindowFrame(Settings& settings, const WindowFrame& frame);

// Slugs never contain a tab, so a tab separates them in one value.
std::string JoinSlugs(const std::set<std::u16string>& slugs);
std::set<std::u16string> ParseSlugs(const std::string& value);

// ===== Links =====

enum class LinkKind { Anchor, Web, Markdown, Image, Ignore };

struct LinkAction {
  LinkKind kind = LinkKind::Ignore;
  std::u16string anchor;            // Anchor: decoded slug
  std::string url;                  // Web: the target, UTF-8
  std::filesystem::path path;       // Markdown, Image: the file
  std::u16string fragment;          // Markdown: "#slug" to follow once open
};

// A document can come from anywhere, so a link is never handed to the
// system blindly. Web and mail links go to the browser; anything else must
// be a path relative to the document (or absolute): Markdown and PDF open
// (and EPUB) in a tab, a picture in the default viewer, and everything else, other URL
// schemes included, is ignored.
LinkAction ClassifyLink(std::u16string_view target, const std::filesystem::path& documentPath);

// Pictures larger than this are shown as links rather than decoded.
constexpr std::uintmax_t kMaxPictureBytes = 32u * 1024u * 1024u;

// ".png", ".JPG" ... with the dot; the formats drawn inline.
bool IsPictureExtension(std::u16string_view extension);

// The file an image's src names when it is a local picture that can be
// drawn inline: a picture extension, a regular file, 1 byte to 32 MB.
std::optional<std::filesystem::path> PictureFile(std::u16string_view target,
  const std::filesystem::path& documentPath);

// Index of the heading with this slug, or -1.
long FindHeading(const Document& document, std::u16string_view slug);

// ===== Contents outline =====

// Parent of each listed heading (-1 for the top level), for the first
// `limit` headings. A skipped level (H1 then H3) simply nests one deeper.
std::vector<long> OutlineParents(const Document& document, size_t limit = kMaxContents);

// The heading the reader is in at text position `position`: the last one
// starting at or before it, 0 when the position is above the first.
size_t HeadingAt(const Document& document, long position);

// ===== Layout =====

constexpr double kTabRowHeight = 38;
constexpr double kToolbarHeight = 40;
constexpr double kStatusHeight = 25;
constexpr double kContentsHeaderHeight = 32;
constexpr double kReaderPaddingX = 28;
constexpr double kReaderPaddingY = 18;
constexpr double kReaderMinimum = 320;
constexpr double kMinimumHeight = 420;
constexpr int kSidebarMinimum = 180;
constexpr int kSidebarMaximum = 600;

struct Rect {
  double x = 0;
  double y = 0;
  double width = 0;
  double height = 0;
  bool Contains(double px, double py) const { return px >= x && px < x + width && py >= y && py < y + height; }
};

// Rectangles of one tab in a top-down coordinate space starting at the
// window's top-left, as WinMDV paints them.
struct TabRects {
  Rect tab;       // the whole tab, also its tooltip area
  Rect label;     // the file name, truncated with an ellipsis to fit
  Rect close;     // the close box at the right
  Rect underline; // the accent line under the active tab
};

// Ten tabs a row, all the same width, shrinking to fit the window, so every
// open file always has a tab on screen.
std::vector<TabRects> LayoutTabs(size_t count, double clientWidth);
double StripHeight(size_t count);

enum class ToolCommand { Open, Find, Edit, Reload, Print, Contents, Theme, Help, About };

struct ToolButton {
  ToolCommand command;
  const char* label;    // Theme shows the palette name instead
  double width;
};

const std::vector<ToolButton>& ToolButtons();
// Button rectangles left to right, `top` being the bottom of the tab strip.
std::vector<Rect> LayoutToolbar(double top);

// The narrowest tab that still shows five characters and an ellipsis, plus
// the label inset and the close box; `ellipsisTextWidth` is the measured
// width of "abcde...".
double MinimumTabWidth(double ellipsisTextWidth);

// The narrowest content area that keeps every toolbar button and, with ten
// tabs to a row, a readable part of each file name.
double MinimumClientWidth(size_t tabCount, double minimumTabWidth);

// Whatever the saved width, the reader keeps at least kReaderMinimum.
double SidebarLimit(double clientWidth);
int ClampSidebar(long width);

// Twips of text width for a reader of `readerWidth` points: less the two
// horizontal insets and room for a scroller, as WinMDV's TextWidthTwips.
int TextWidthTwips(double readerWidth);

// The text size control at the right of the status line, as WinMDV paints
// it: a small "A", the slider track, a large "A" and the percentage, which
// resets to 100 when clicked. `right` is the status line's right edge.
struct ScaleControlRects {
  Rect smaller;
  Rect track;
  Rect larger;
  Rect percent;
  Rect area;    // all four, also the tooltip area
};

ScaleControlRects LayoutScaleControl(double right, double top, double height);

// The text size at `x` along the track, snapped, and back.
int ScaleAtX(const Rect& track, double x);
double ScaleX(const Rect& track, int percent);

} // namespace macmr::core
