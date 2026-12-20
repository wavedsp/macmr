/************************************************************************
 *
 *  MacMR - Tab Model Unit Test
 *
 *  FILE:      tests/TabModelTests.cpp
 *
 *  PURPOSE:   The 20 tab limit and the refused-file report, tab closing
 *             and cycling, file reloading with WinMDV's stamp rules, link
 *             classification, the contents outline and the tab strip and
 *             minimum width arithmetic.
 *
 *             Run by CTest as tabmodel_tests.
 *
 *  Update:    2026.11 Created for MacMDV, port of WinMDV
 *
 ************************************************************************/

#include "core/TabModel.h"
#include "TestSupport.h"

#include <algorithm>
#include <chrono>
#include <fstream>
#include <iostream>

using namespace macmr::core;
using macmr::test::Check;

namespace fs = std::filesystem;

namespace {

void Write(const fs::path& path, const std::string& text) {
  std::ofstream output(path, std::ios::binary | std::ios::trunc);
  output << text;
}

/*****************************************************************************
 * TestLimit
 *
 * The 21st file is refused and reported, never silently dropped, and a
 * file already open is selected rather than refused.
 *
 *****************************************************************************/
void TestLimit() {
  const macmr::test::ScratchDir scratch("macmr-tabs");
  TabModel model;
  for (int i = 0; i < 25; ++i) Write(scratch.Path() / ("f" + std::to_string(i) + ".md"), "# F\n");
  for (int i = 0; i < 20; ++i) {
    Check(model.Add(scratch.Path() / ("f" + std::to_string(i) + ".md")) == AddOutcome::Added, "Added below the limit");
  }
  Check(model.tabs.size() == kMaxTabs && model.active == 19, "Twenty tabs, the last active");
  Check(model.Rows() == 2, "Two rows past ten");
  Check(model.Add(scratch.Path() / "f20.md") == AddOutcome::Refused, "21st refused");
  Check(model.Add(scratch.Path() / "f20.md") == AddOutcome::Refused && model.refused.size() == 1, "Refused once only");
  for (int i = 21; i < 25; ++i) model.Add(scratch.Path() / ("f" + std::to_string(i) + ".md"));
  Check(model.Add(scratch.Path() / "." / "f3.md") == AddOutcome::Selected && model.active == 3, "Open file reselected");
  Check(model.Add(scratch.Path() / "nothing.md") == AddOutcome::NotFound, "Missing file");
  Check(model.Add(scratch.Path()) == AddOutcome::NotFound, "Folder is not a file");
  const auto refused = model.TakeRefused();
  Check(refused.size() == 5 && model.refused.empty(), "Refused batch taken");
  const auto message = RefusedMessage(refused);
  Check(message.rfind("MacMR can keep up to 20 files open. Close a tab, then open again:\n\nf20.md\n", 0) == 0,
    "Warning text");
  Check(RefusedStatus(5) == "5 file(s) not opened: tab limit reached", "Status text");
  std::vector<fs::path> many(13, fs::path("/x/a.md"));
  Check(RefusedMessage(many).find("... and 3 more\n") != std::string::npos, "Long lists summarised");

  fs::create_hard_link(scratch.Path() / "f0.md", scratch.Path() / "link.md");
  Check(model.Add(scratch.Path() / "link.md") == AddOutcome::Selected && model.active == 0, "Same file by another name");
}

void TestCloseAndCycle() {
  const macmr::test::ScratchDir scratch("macmr-close");
  TabModel model;
  Check(model.Neighbour(1) == -1 && !model.Current(), "Empty model");
  for (int i = 0; i < 4; ++i) {
    Write(scratch.Path() / ("c" + std::to_string(i) + ".md"), "x");
    model.Add(scratch.Path() / ("c" + std::to_string(i) + ".md"));
  }
  model.Select(2);
  const auto activePath = model.Current()->path;
  model.Close(0);
  Check(model.active == 1 && model.Current()->path == activePath, "Closing to the left keeps the active file");
  model.Close(1);
  Check(model.active == 1 && model.tabs.size() == 2, "Closing the active tab selects its neighbour");
  model.Close(1);
  Check(model.active == 0, "Closing the last tab moves left");
  model.Close(7);
  Check(model.tabs.size() == 1, "Out of range close ignored");
  model.Close(0);
  Check(model.active == -1 && model.tabs.empty(), "All closed");
  for (int i = 0; i < 3; ++i) model.Add(scratch.Path() / ("c" + std::to_string(i) + ".md"));
  model.Select(0);
  Check(model.Neighbour(1) == 1 && model.Neighbour(-1) == 2, "Cycling wraps");
  model.Select(99);
  Check(model.active == 2, "Selection clamped");
}

/*****************************************************************************
 * TestRefresh
 *
 * Reading, re-rendering and the last good copy, as WinMDV's LoadCurrent.
 *
 *****************************************************************************/
void TestRefresh() {
  const macmr::test::ScratchDir scratch("macmr-refresh");
  const auto file = scratch.Path() / "doc.md";
  Write(file, "# One\n\ntext\n");
  Tab tab;
  tab.path = file;
  RenderOptions options;
  Refresh(tab, false, options);
  Check(tab.loaded && tab.document.headings.size() == 1 && tab.encoding == Encoding::Utf8, "First load");
  Check(!HasChanged(tab), "Unchanged after load");
  const auto rendered = tab.document.rtf;
  options.widthTwips = 9000;
  Refresh(tab, false, options);
  Check(tab.document.rtf == rendered, "Width change without tables keeps the render");
  options.theme = Theme::AyuLight;
  Refresh(tab, false, options);
  Check(tab.document.rtf.find("\\red250\\green250\\blue250") != std::string::npos, "Theme change re-renders");

  Write(file, "# One\n\n## Two\n\n| a |\n|---|\n| b |\n");
  // Some file systems keep whole seconds; make sure the stamp moves.
  fs::last_write_time(file, fs::last_write_time(file) + std::chrono::seconds(2));
  Check(HasChanged(tab), "Change on disk noticed");
  Refresh(tab, false, options);
  Check(tab.document.headings.size() == 2 && tab.document.hasTables, "Changed file read again");
  options.widthTwips = 15000;
  Refresh(tab, false, options);
  Check(tab.document.rtf.find("\\cellx14900") != std::string::npos, "Width change with a table re-renders");

  Write(file, "# \xe4\xb8\xad\xe6\x96");
  fs::last_write_time(file, fs::last_write_time(file) + std::chrono::seconds(4));
  bool failed = false;
  try { Refresh(tab, false, options); } catch (const std::exception&) { failed = true; }
  Check(failed && tab.document.headings.size() == 2, "Partial write keeps the last good copy");

  fs::remove(file);
  failed = false;
  try { Refresh(tab, true, options); } catch (const std::exception&) { failed = true; }
  Check(failed && tab.loaded, "Deleted file reported, document kept");
  Check(!HasChanged(tab), "A missing file is not a change");

  // A file that cannot be read on first load is retried only after it changes.
  Tab locked;
  locked.path = scratch.Path() / "legacy.md";
  Write(locked.path, "caf\xe9");
  Refresh(locked, false, options);
  Check(locked.encoding == Encoding::Legacy, "Legacy file on first load");
  Tab broken;
  broken.path = scratch.Path() / "broken.md";
  broken.encoding = Encoding::Utf8;
  Write(broken.path, "ok \xe4\xb8");
  failed = false;
  try { Refresh(broken, false, options); } catch (const std::exception&) { failed = true; }
  Check(failed && !broken.loaded && !HasChanged(broken), "Failed first load stamped, not retried until it changes");

  // Local pictures beside the document are drawn; missing, empty, remote
  // and non-picture files stay links.
  fs::create_directories(scratch.Path() / "img");
  Write(scratch.Path() / "img" / "a b.png", "png");
  Write(scratch.Path() / "img" / "empty.png", "");
  Write(scratch.Path() / "notes.txt", "text");
  Tab pictured;
  pictured.path = scratch.Path() / "pictures.md";
  Write(pictured.path, "![a](img/a%20b.png) ![m](img/missing.png) ![e](img/empty.png) "
    "![w](https://example.com/w.png) ![t](notes.txt)\n");
  Refresh(pictured, false, RenderOptions{});
  Check(pictured.document.pictures.size() == 1 && pictured.document.pictures[0].target == u"img/a%20b.png",
    "Only the local picture is drawn");
  Check(PictureFile(u"img/a%20b.png", pictured.path) == scratch.Path() / "img" / "a b.png", "Picture file resolved");

  // A .txt novel gets chapter headings and a paragraph per line; the same
  // text in a .md file stays Markdown.
  const std::string novel = "书名\n\n第一章 开始\n第一行。\n第二行。\n第二章 结束\n尾。\n";
  Tab text;
  text.path = scratch.Path() / "novel.TXT";
  Write(text.path, novel);
  Refresh(text, false, RenderOptions{});
  Check(text.document.headings.size() == 3 && text.document.headings[1].title == u"第一章 开始" &&
    text.document.headings[1].level == 2 && text.sourceEdits.size() == 3, "Plain text chapter headings");
  Check(text.document.text.find(u"第一行。\n第二行。") != std::u16string::npos, "Plain text lines are paragraphs");
  Tab markdown;
  markdown.path = scratch.Path() / "novel.md";
  Write(markdown.path, novel);
  Refresh(markdown, false, RenderOptions{});
  Check(markdown.document.headings.empty() && markdown.sourceEdits.empty() &&
    markdown.document.text.find(u"第一行。 第二行。") != std::u16string::npos, "Markdown is unchanged");
}

void TestLinks() {
  const fs::path document = "/Users/me/docs/guide.md";
  auto action = ClassifyLink(u"#Install%20Steps", document);
  Check(action.kind == LinkKind::Anchor && action.anchor == u"Install Steps", "Anchor decoded");
  action = ClassifyLink(u"HTTPS://Example.com/x", document);
  Check(action.kind == LinkKind::Web && action.url == "HTTPS://Example.com/x", "Web link, any case");
  Check(ClassifyLink(u"mailto:me@example.com", document).kind == LinkKind::Web, "Mail link");
  action = ClassifyLink(u"../notes/My%20File.MD#part-2", document);
  Check(action.kind == LinkKind::Markdown && action.path == "/Users/me/notes/My File.MD" && action.fragment == u"#part-2",
    "Relative Markdown with fragment");
  Check(ClassifyLink(u"read.txt", document).kind == LinkKind::Markdown, "Text file opens in a tab");
  action = ClassifyLink(u"img/shot.PNG", document);
  Check(action.kind == LinkKind::Image && action.path == "/Users/me/docs/img/shot.PNG", "Picture");
  Check(ClassifyLink(u"scan.TIFF", document).kind == LinkKind::Image &&
    ClassifyLink(u"old.bmp", document).kind == LinkKind::Image, "Every inline picture format opens as a picture");
  Check(ClassifyLink(u"/abs/other.md", document).path == "/abs/other.md", "Absolute path");
  Check(ClassifyLink(u"times/10:30.md", document).kind == LinkKind::Markdown, "Colon after a slash is a name");
  Check(ClassifyLink(u"file:///etc/passwd.md", document).kind == LinkKind::Ignore, "file: scheme ignored");
  Check(ClassifyLink(u"javascript:alert(1)", document).kind == LinkKind::Ignore, "Scripts ignored");
  Check(ClassifyLink(u"tool.app", document).kind == LinkKind::Ignore, "Applications ignored");
  Check(ClassifyLink(u"run.sh", document).kind == LinkKind::Ignore, "Scripts ignored by extension");
  Check(ClassifyLink(u"", document).kind == LinkKind::Ignore, "Empty link");
  action = ClassifyLink(u"papers/Spec.PDF#page=2", document);
  Check(action.kind == LinkKind::Markdown && action.path == "/Users/me/docs/papers/Spec.PDF" && action.fragment.empty(),
    "PDF opens in a tab without a fragment");

  const auto rendered = RenderMarkdown("# A\n## B\n#### C\n## D\n# E\n");
  Check(FindHeading(rendered, u"c") == 2 && FindHeading(rendered, u"zz") == -1, "Find heading by slug");
  const auto parents = OutlineParents(rendered);
  Check(parents == std::vector<long>{-1, 0, 1, 0, -1}, "Outline nesting, skipped level nests one deeper");
  Check(OutlineParents(rendered, 2).size() == 2, "Outline capped");
  Check(HeadingAt(rendered, 0) == 0 && HeadingAt(rendered, rendered.headings[3].position) == 3 &&
    HeadingAt(rendered, rendered.headings[3].position - 1) == 2, "Heading at a position");
}

/*****************************************************************************
 * TestPdf
 *
 * PDF tabs are known by extension or header, also when restored from the
 * session, and report the page and the zoom in the status line.
 *
 *****************************************************************************/
void TestPdf() {
  const macmr::test::ScratchDir scratch("macmr-pdf");
  Write(scratch.Path() / "a.PDF", "not even a PDF");
  Write(scratch.Path() / "renamed.md", "%PDF-1.7\n");
  Write(scratch.Path() / "notes.md", "# %PDF-\n");
  Write(scratch.Path() / "short.md", "%PD");
  Check(IsPdfFile(scratch.Path() / "a.PDF") && IsPdfFile(scratch.Path() / "renamed.md"), "PDF by extension or header");
  Check(!IsPdfFile(scratch.Path() / "notes.md") && !IsPdfFile(scratch.Path() / "short.md") &&
    !IsPdfFile(scratch.Path() / "missing.md"), "Markdown is not a PDF");

  TabModel model;
  model.Add(scratch.Path() / "notes.md");
  model.Add(scratch.Path() / "a.PDF");
  Check(!model.tabs[0].pdf && model.tabs[1].pdf, "Added tabs know their kind");
  model.tabs[1].scroll = 4;
  Settings settings;
  WriteSession(settings, model, ViewState{});
  TabModel restored;
  RestoreTabs(settings, restored);
  Check(restored.tabs.size() == 2 && !restored.tabs[0].pdf && restored.tabs[1].pdf && restored.tabs[1].scroll == 4,
    "Restored PDF tab keeps its page");

  Tab& pdf = model.tabs[1];
  const auto prefix = pdf.path.string();
  Check(PdfStatus(pdf, 2, 12, 120) == prefix + "  |  Page 3 of 12  |  120%  |  PDFKit", "PDF status");
  Check(PdfStatus(pdf, 40, 12, 80) == prefix + "  |  Page 12 of 12  |  80%  |  PDFKit", "PDF page clamped");

  Check(ClampPdfZoom(3) == kMinPdfZoom && ClampPdfZoom(5000) == kMaxPdfZoom && ClampPdfZoom(130) == 130,
    "PDF zoom clamped");
  Check(StepPdfZoom(100, 1) == 125 && StepPdfZoom(110, 1) == 125 && StepPdfZoom(110, -1) == 100 &&
    StepPdfZoom(800, 1) == kMaxPdfZoom && StepPdfZoom(10, -1) == kMinPdfZoom && StepPdfZoom(163, -1) == 150,
    "PDF zoom steps through the presets");
  Check(NormalRotation(0) == 0 && NormalRotation(-90) == 270 && NormalRotation(450) == 90 &&
    NormalRotation(-720) == 0, "Rotation normalised");

  const std::vector<PdfPlace> places = {{0, 700}, {1, 792}, {1, 300}, {-1, 0}, {3, 792}};
  Check(PdfEntryAt(places, {0, 792}) == -1, "Above the first entry there is none");
  Check(PdfEntryAt(places, {0, 700}) == 0 && PdfEntryAt(places, {1, 500}) == 1, "Entry being read");
  Check(PdfEntryAt(places, {2, 792}) == 2 && PdfEntryAt(places, {5, 0}) == 4, "Later entries win once reached");
  Check(PdfEntryAt({{2, 500}, {2, 500}}, {2, 500}) == 1, "A tie goes to the later entry");

  Check(ParsePageNumber("3", 12) == 2 && ParsePageNumber(" 12\t", 12) == 11, "Page number parsed");
  Check(ParsePageNumber("0", 12) == -1 && ParsePageNumber("13", 12) == -1 && ParsePageNumber("", 12) == -1 &&
    ParsePageNumber("2a", 12) == -1 && ParsePageNumber("-1", 12) == -1 &&
    ParsePageNumber("99999999999", 12) == -1, "Bad page numbers refused");

  pdf.pdfZoom = 250;
  pdf.pdfRotation = 270;
  model.tabs[0].pdfZoom = 300;
  ViewState view;
  view.pdfLayout = 3;
  view.pdfBook = true;
  view.pdfThumbnails = true;
  view.pdfDarkPages = true;
  view.pdfAnnotations = false;
  Settings saved;
  WriteSession(saved, model, view);
  auto records = saved.GetSection("History");
  // Neither tab was selected again, so the later-added PDF leads.
  Check(records.count("Zoom0") && !records.count("Zoom1"), "Only PDF documents save a zoom");
  TabModel again;
  RestoreTabs(saved, again);
  Check(again.tabs[1].pdfZoom == 250 && again.tabs[1].pdfRotation == 270 && again.tabs[0].pdfZoom == kPdfFitWidth,
    "PDF zoom and rotation restored");
  const ViewState back = ReadViewState(saved);
  Check(back.pdfLayout == 3 && back.pdfBook && back.pdfThumbnails && back.pdfDarkPages && !back.pdfAnnotations,
    "PDF view settings restored");
  records["Zoom0"] = "-1";
  records["Rotation0"] = "91";
  saved.SetSection("History", records);
  saved.SetInt("PdfLayout", 9);
  RestoreTabs(saved, again = TabModel{});
  Check(again.tabs[1].pdfZoom == kPdfFitPage && again.tabs[1].pdfRotation == 90 && ReadViewState(saved).pdfLayout == 3,
    "Odd PDF settings are tamed");
  records["Zoom0"] = "4";
  saved.SetSection("History", records);
  RestoreTabs(saved, again = TabModel{});
  Check(again.tabs[1].pdfZoom == kMinPdfZoom, "Saved PDF zoom clamped");
}

/*****************************************************************************
 * TestBook
 *
 * An EPUB tab: its table of contents becomes the headings with place
 * slugs, the contents fold to the top level once (and stay as the reader
 * leaves them, across sessions), links within the book find their place,
 * and a re-render keeps the contents.
 *
 *****************************************************************************/
void TestBook() {
  const macmr::test::ScratchDir scratch("macmr-book");
  const fs::path book = scratch.Path() / "Book.EPUB";
  fs::copy_file(fs::path(MACMR_TEST_DATA) / "book.epub", book);
  TabModel model;
  model.Add(book);
  Tab& tab = model.tabs[0];
  Check(tab.epub && !tab.pdf, "EPUB tab");
  Refresh(tab, false, RenderOptions{});
  Check(tab.book && tab.source == tab.book->markdown && tab.document.headings.size() == 6, "Book contents as headings");
  const char16_t* slugs[] = {u"1", u"1.1", u"1.2", u"2", u"2.1", u"2.2"};
  for (size_t i = 0; i < 6; ++i) Check(tab.document.headings[i].slug == slugs[i], "Place slugs");
  Check(tab.document.headings[0].title == u"Chapter One" && tab.document.headings[3].level == 1, "Entry kept");
  Check(tab.folded && tab.collapsed == std::set<std::u16string>{u"1", u"2"}, "Folded to the top level");
  Check(tab.document.pictures.size() == 2 && tab.document.pictures[1].emWidth == 0.8, "Book pictures drawn");
  Check(DocumentStatus(tab) == book.string() + "  |  The Test Book  |  6 contents entries", "Book status");

  // The link "the table" leads to the "A Table" entry.
  const auto link = std::find_if(tab.document.links.begin(), tab.document.links.end(),
    [](const Link& candidate) { return candidate.label == u"the table"; });
  Check(link != tab.document.links.end(), "Book link rendered");
  Check(BookLinkPosition(tab, link->target) == tab.document.headings[5].position, "Book link position");
  Check(BookLinkPosition(tab, u"#epub-999") == -1 && BookLinkPosition(tab, u"#a-table") == -1, "Not a book link");

  tab.collapsed.clear();
  RenderOptions zoomed;
  zoomed.zoomPercent = 150;
  Refresh(tab, false, zoomed);
  Check(tab.renderZoom == 150 && tab.document.headings.size() == 6 && tab.collapsed.empty() &&
    tab.document.pictures[1].emPoints == 18, "Re-render keeps the contents and the reader's folding");
  Settings settings;
  WriteSession(settings, model, ViewState{});
  TabModel restored;
  RestoreTabs(settings, restored);
  Check(restored.tabs[0].epub && restored.tabs[0].folded, "Folded state saved");
  Refresh(restored.tabs[0], false, RenderOptions{});
  Check(restored.tabs[0].collapsed.empty(), "A saved book is not folded again");

  const auto action = ClassifyLink(u"other.epub", book);
  Check(action.kind == LinkKind::Markdown && action.path == scratch.Path() / "other.epub", "EPUB link opens a tab");
  Write(scratch.Path() / "bad.epub", "not a zip");
  model.Add(scratch.Path() / "bad.epub");
  bool failed = false;
  try {
    Refresh(model.tabs[1], false, RenderOptions{});
  } catch (const std::runtime_error& error) {
    failed = std::string(error.what()) == "This is not an EPUB book.";
  }
  Check(failed && !model.tabs[1].loaded, "Broken book reported");
}

/*****************************************************************************
 * TestLayout
 *
 * WinMDV's geometry: tabs 190 at most, ten to a row, a second row past ten,
 * and a minimum width that keeps the toolbar and five characters per tab.
 *
 *****************************************************************************/
void TestLayout() {
  Check(LayoutTabs(0, 900).empty(), "No tabs");
  auto tabs = LayoutTabs(3, 1200);
  Check(tabs[0].tab.x == 8 && tabs[0].tab.width == 190 && tabs[1].tab.x == 200, "Wide window caps tab width");
  Check(tabs[0].close.width == 27 && tabs[0].close.x == 8 + 190 - 27, "Close box");
  tabs = LayoutTabs(14, 1016);
  Check(tabs.size() == 14 && tabs[0].tab.width == 98, "Ten per row share the width");
  Check(tabs[10].tab.x == 8 && tabs[10].tab.y == kTabRowHeight + 3, "Eleventh tab starts the second row");
  Check(tabs[9].tab.x + tabs[9].tab.width <= 1016 - 8, "Row fits the window");
  Check(StripHeight(10) == 38 && StripHeight(11) == 76, "Strip height");
  Check(tabs[0].tab.Contains(10, 10) && !tabs[0].tab.Contains(10, 1), "Hit test");

  const auto buttons = LayoutToolbar(38);
  Check(buttons.size() == 9 && buttons[0].x == 10 && buttons[0].y == 43 && buttons[2].width == 123, "Toolbar");
  const double toolbar = buttons.back().x + buttons.back().width;
  const double minimumTab = MinimumTabWidth(50);
  Check(minimumTab == 91, "Minimum tab width");
  Check(MinimumClientWidth(0, minimumTab) >= toolbar && MinimumClientWidth(0, minimumTab) == 10 + 711 + 63 + 3,
    "Toolbar sets the minimum with few tabs");
  Check(MinimumClientWidth(20, minimumTab) == 16 + 10 * 93, "Ten tabs set the minimum");
  const auto narrow = LayoutTabs(10, MinimumClientWidth(10, minimumTab));
  Check(narrow[0].label.width >= 50, "Five characters fit at the minimum width");
  Check(SidebarLimit(700) == 380 && SidebarLimit(400) == 180, "Reader keeps 320 points");
  Check(ClampSidebar(10) == 180 && ClampSidebar(9999) == 600 && ClampSidebar(300) == 300, "Sidebar clamp");
  Check(TextWidthTwips(664) == 12000 && TextWidthTwips(10) == 2400, "Text width");

  const auto scale = LayoutScaleControl(1000, 700, 25);
  Check(scale.percent.x == 1000 - 12 - 42 && scale.track.width == 120 &&
    scale.track.x == scale.larger.x - 8 - 120 && scale.smaller.x == scale.track.x - 8 - 16, "Text size control");
  Check(scale.area.x == scale.smaller.x && scale.area.x + scale.area.width == 988, "Text size control area");
  Check(ScaleAtX(scale.track, scale.track.x - 50) == 50 && ScaleAtX(scale.track, scale.track.x + 999) == 250,
    "Track ends clamp");
  Check(ScaleAtX(scale.track, ScaleX(scale.track, 100)) == 100 && ScaleAtX(scale.track, ScaleX(scale.track, 170) + 2) == 170,
    "Track position round trip");
  Check(SnapScale(104) == 100 && SnapScale(105) == 110 && SnapScale(0) == 50, "Text size snapping");
}

/*****************************************************************************
 * TestHistory
 *
 * WinMR's [History]: a closed document keeps its place and its Translate
 * on Hover, a new one starts with hover off, records go most recently used
 * first, and past kMaxHistory the oldest closed ones are dropped.
 *
 *****************************************************************************/
void TestHistory() {
  const macmr::test::ScratchDir scratch("macmr-history");
  const auto a = scratch.Path() / "a.md";
  const auto b = scratch.Path() / "b.md";
  Write(a, "# A\n");
  Write(b, "# B\n");
  TabModel model;
  model.Add(a);
  Check(!model.tabs[0].hoverTranslate, "Translate on Hover off for a new document");
  model.tabs[0].scroll = 300;
  model.tabs[0].hoverTranslate = true;
  model.tabs[0].collapsed = {u"x"};
  model.Add(b);
  Check(model.history.size() == 2 && model.history[0].path.filename() == "b.md", "Opening moves to the top");
  model.Close(0);
  Check(model.history[0].path.filename() == "a.md" && model.history[0].scroll == 300, "Closing remembers");
  model.Add(a);
  Check(model.tabs[1].scroll == 300 && model.tabs[1].hoverTranslate && model.tabs[1].collapsed.count(u"x"),
    "Reopening takes the record");

  Settings settings;
  WriteSession(settings, model, ViewState{});
  TabModel restored;
  RestoreTabs(settings, restored);
  Check(restored.tabs.size() == 2 && !restored.tabs[0].hoverTranslate && restored.tabs[1].hoverTranslate,
    "Hover restored per document");

  for (size_t i = 0; i < kMaxHistory + 5; ++i) {
    Tab closed;
    closed.path = scratch.Path() / ("gone" + std::to_string(i) + ".md");
    model.Remember(closed);
  }
  model.Remember(model.tabs[0], false);
  const auto listed = [&](const fs::path& path) {
    return std::any_of(model.history.begin(), model.history.end(),
      [&](const DocumentRecord& record) { return record.path == path; });
  };
  Check(model.history.size() == kMaxHistory && listed(model.tabs[0].path) && listed(model.tabs[1].path),
    "History capped, open documents kept");
  Check(!listed(scratch.Path() / "gone0.md") && listed(scratch.Path() / ("gone" + std::to_string(kMaxHistory + 4) + ".md")),
    "The oldest closed documents go first");
}

} // namespace

int main() {
  try {
    TestLimit();
    TestCloseAndCycle();
    TestRefresh();
    TestLinks();
    TestPdf();
    TestBook();
    TestHistory();
    TestLayout();
    std::cout << "PASS: tab limit, closing, reloading, links, PDF tabs, books, history, outline and layout\n";
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << "\n";
    return 1;
  }
  return 0;
}
