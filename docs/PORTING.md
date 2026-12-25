# Porting WinMDV to macOS

MacMR follows the pattern of MSap, the macOS port of WinSap: everything
that does not need a window toolkit lives in portable C++ under `src/core`
and is unit tested on any platform; the Cocoa code (`src/MacmrApp.mm`, the
controller, with `AppShared`, `AppViews.mm`, `AppPdf.mm` and `AppEpub.mm`) only binds it to
AppKit.

## What moved where

| WinMDV (Win32) | MacMR |
| --- | --- |
| `document.cpp` - MD4C to RTF, headings, links | `core/MdDocument.cpp`, same renderer |
| `MultiByteToWideChar` / `WideCharToMultiByte` with `MB_ERR_INVALID_CHARS` | `FromUtf8` / `ToUtf8`, own code, throw on the same invalid input (overlong forms, surrogates, > U+10FFFF, unpaired UTF-16) |
| ANSI code page fallback | `DecodeWindows1252`, a fixed table (see below) |
| GB18030 (`MultiByteToWideChar(54936)`, `LooksLikeGb18030`) | `DecodeGb18030` with iconv (libiconv on macOS, glibc on Linux; `find_package(Iconv)`), same detection; U+E5E5 from A3 A0 becomes U+3000 as in WinMR |
| WinMR's plain text half of `document.cpp` (`IsPlainText`, `ChapterRank`, `AddChapterHeadings`, `PlainTextToMarkdown`, `AddParagraphChapters`, `HardWrapped`) | `core/PlainText.cpp`, the same code on `std::u16string`, with ASCII-only stand-ins for `towlower`/`iswalnum` |
| `RenderMarkdown(..., plainText)` and the renderer's `SoftBreak` | `RenderOptions::plainText`, set by `core::Refresh` and printing for `.txt` files |
| `std::wstring` (UTF-16 on Windows) | `std::u16string` - `wchar_t` is 32 bit on macOS and Linux. Offsets are UTF-16 code units, which is what `NSString` and `NSRange` count |
| Settings read/write in `main.cpp` | `core/Settings.cpp`, same INI format, section `[MacMR]` for the session and `[History]` for per-document records (WinMR's `DocumentRecord`, `Remember`, `ApplyRecord`) |
| Tab list, 20-tab limit, refused list, stamps, `LoadCurrent` refresh rules, session keys, link classification, outline nesting, tab/toolbar geometry, minimum width | `core/TabModel.cpp`, all tested |
| RichEdit control | `NSTextView` (read-only, TextKit 1) fed with `-[NSAttributedString initWithRTF:documentAttributes:]` |
| TreeView contents | `NSOutlineView` |
| Splitter window | `MmrDividerView`, an 8 pt bar like WinMDV's (see below) |
| Owner-drawn tab strip and toolbar | `MmrChromeView`, drawn from `core::LayoutTabs` / `core::LayoutToolbar` |
| Tooltip control, `TTN_GETDISPINFO` | `addToolTipRect:owner:userData:` and `view:stringForToolTip:point:userData:` |
| Find edit box, `EM_FINDTEXTEXW` | the system find bar (`usesFindBar`, `performTextFinderAction:`) |
| `WM_TIMER` CheckFiles | 1 s `NSTimer`, same stamp rules (modification time and size) |
| Mutex + `WM_COPYDATA` single instance | Launch Services: macOS keeps one instance; files arrive in `application:openURLs:` |
| `WM_DROPFILES` | `NSPasteboardTypeFileURL` drag destination on the content view and the reader |
| `ShellExecute(open)` for links | `-[NSWorkspace openURL:]` |
| `ShellExecute(edit)` | default app for the file, or the default plain text editor if that is MacMR, or TextEdit |
| Inline pictures (`pictures.cpp`: WIC decode, `\pict` embedded in the RTF) | `NSTextAttachment` on the renderer's U+FFFC placeholder, `NSImage` cached by path, size and time |
| `PrintDlgW` + `EM_FORMATRANGE` | `NSPrintOperation` on an offscreen `MmrPrintView` (an `NSTextView` with its own page footer); Save as PDF is in the print panel |
| PDF viewing (PDFium rendering pages to bitmaps) | `MmrPdfReader` (`PdfReader.mm`) on PDFKit's `PDFView`: continuous pages, `autoScales` for fit width, `scaleFactor` for the text-size zoom, `PDFViewPageChangedNotification` for "Page n of N"; outline flattened for the sidebar, with titles that lost a byte repaired by `core/PdfTitle.cpp`, `PDFThumbnailView` for pages, `findString:` asynchronous search, `displayMode`/`displaysAsBook` for layouts, page `rotation`, a `PDFPage` subclass for dark pages, `unlockWithPassword:`, `printOperationForPrintInfo:`; the PDF commands are a controller category in `AppPdf.mm`; tab, session, zoom steps, rotation and page parsing in `core/TabModel.cpp` (`IsPdfFile`, `PdfStatus`, `StepPdfZoom`, `NormalRotation`, `PdfEntryAt`, `ParsePageNumber`) |
| WinMR's `dictionary.cpp` (CC-CEDICT parsing, English and Chinese lookups, `TranslateAt`, `TranslateText`) | `core/Dictionary.cpp`, the same code on `std::u16string` with its own UTF-8 decoder (malformed bytes become U+FFFD) and C++17 stand-ins for `std::bit_width` and `erase_if`; U+2028/U+2029 (NSTextView's line separators) count as spaces |
| WinMR's `translatepopup.cpp` (`WS_EX_NOACTIVATE` popup, GDI painting) | `MmrTranslatePopup` (`TranslatePopup.mm`): a borderless non-activating `NSPanel` that ignores the mouse, a child of the main window, drawn with `NSAttributedString` in the same layout and theme colours |
| WinMR's hover timer, popup timer, `ReaderMenu` and worker-thread load in `main.cpp` | `MmrTranslator` (`Translator.mm`): an `NSTrackingArea` for mouse moves, `NSTimer`s (0.5 s rest, 0.1 s watch), a local event monitor for click / key / wheel / Esc, `NSLayoutManager` for the character under the mouse and the word's rectangle, the reader's `menuForEvent:`, and a `dispatch_group` on a global queue for the load (the menu waits on it, as `WaitDictionary` does) |
| `cedict_ts.u8` / `jieba_dict.txt` next to `WinMR.exe` (`get-dependencies.ps1`) | `cmake/Dictionary.cmake` downloads the same pinned files at configure time; they ship in `MacMR.app/Contents/Resources` |
| WinMR's `epub.cpp` (zip reading with zlib's `inflate`, OPF/nav/NCX, XHTML to Markdown, contents fill-in, DRM and size checks) | `core/Epub.cpp` (package, contents, `Read`), split like the user prefers into `core/EpubArchive.cpp` (ZIP and inflate budget), `core/EpubStyles.cpp` (CSS fonts) and `core/EpubConverter.cpp` (XHTML to Markdown) behind the private `core/EpubInternal.h`; the same code on `std::u16string`, with the macOS system zlib (`find_package(ZLIB)`); `#epub-N` anchors and `epub-picture:N` targets kept |
| `EnumFontFamilies` for the book's `font-family` names | an `epub::FontCheck` callback injected by the app (`BookFontCheck` in `AppEpub.mm`, a case-insensitive lookup in `NSFontManager`'s families) so the core stays OS-free; `TextFonts.cpp` maps Chinese and Windows names (楷体, 宋体, SimSun, ...) to Mac families (Kaiti SC, Songti SC, ...) |
| `TextFonts` / `FontRun` and `\f` runs in the RichEdit RTF | `core/TextFonts.cpp` and `RenderOptions` font runs; the reader's fonts are `\f0`/`\f1`, a book's start at `\f2` (Cocoa's RTF reader takes family names) |
| `PictureEmTitle` (`em:WxH` pictures) | `ParseEmTitle`; the attachment is sized to W × H em of the text size (`emPoints`), a side of 0 keeping the aspect ratio |
| Picture sources (`epub-picture:N` from the archive) | `pictureFor:path:book:` in `AppEpub.mm` decodes the in-memory bytes with `NSImage`, cached by file, size, time and index |
| Book tabs in `main.cpp` (contents from `Book::contents`, first fold, `#epub-N` jumps, Edit muted) | `core/TabBook.cpp` (`UseBook`, `ApplyContents`, `ParentSlugs`, `BookLinkPosition`) and the `MmrController (Epub)` category in `AppEpub.mm` |
| Contents menu Expand All / Collapse All | `contentsMenu` in `AppEpub.mm`, for Markdown, EPUB and PDF outlines |
| `WinMR-convert` (`convert.cpp`, WIC shrinking of pictures) | `core/Convert.cpp` and `tools/macmr-convert.cpp`; pictures are shrunk with ImageIO/CoreGraphics by the same rule (96 dpi, JPEG quality 0.9); ImageIO reads a PNG's pHYs itself, so `PngResolution` is not needed |
| Code highlighting, emoji shortcodes, front matter | `core/Highlight.cpp`, `core/Emoji.cpp`, `core/MdDocument.cpp` - the same code as WinMDV, tested |
| Accelerator table, `WM_KEYDOWN` | menu key equivalents, plus a local key-down monitor for Ctrl+Tab, ⌘1-9, ⌘+ and F1/F3/F5/F6 |
| `GetWindowPlacement` / `rcNormalPosition` | the frame tracked while neither zoomed nor full screen; `Maximized` = zoomed or full screen |
| `%USERPROFILE%\.winmdv\settings.ini` | `~/Library/Application Support/MacMR/settings.ini` |

## Rendering: why RTF

The RTF writer is the part of WinMDV with the most behaviour in it - block
spacing, code backgrounds, quote bars, task boxes, table layout, zoom
scaling, colour tables per theme. Keeping it means MacMR renders the same
document the same way, and that the whole renderer stays testable on Linux.
The alternative, a neutral styled model converted to `NSAttributedString`,
would have duplicated all of that in untestable Objective-C++.

Cocoa's RTF reader is not RichEdit, so the writer was adjusted where they
differ:

- Character backgrounds are written as `\cb` as well as `\highlight` (Cocoa
  reads `\cb`; RichEdit reads `\highlight`). Code blocks use `\cbpat`/`\cb`.
- `\u` values are written unsigned, as Cocoa's own RTF writer does.
- Fonts are named by PostScript name (`HelveticaNeue`, `Menlo-Regular`).
- Tables are written as `\trowd ... \cell ... \row`, which Cocoa turns into
  `NSTextTable` blocks. Its plain text has one paragraph per cell and
  nothing extra per row; the renderer predicts the text that way. Cocoa
  ignores `\cellx` and lays every table out automatically, so the window
  then fixes each column to its measured content (`FitTables` in
  `ReaderLayout.mm`), the way HTML's automatic table layout does. HTML
  scrolls a table that is too wide even at its longest words, but the reader
  can't, so it breaks words instead. Short columns stay whole, and a column
  is cut back to the word width most of its cells need, so one long value
  doesn't widen it.
- Cocoa has no paragraph shading, so a code block's `\cb` fill would cover
  only each line's text. The renderer lists the code blocks
  (`Document::codeBlocks`) and the window turns each into a one cell
  `NSTextTable` box with the fill (`BoxCodeBlocks`).
- Table cells start with `\plain`, since `\pard` alone would carry bold
  over from a heading just before the table.
- Hyperlinks are **not** written as `\field` groups. Links are attached
  after parsing (below).

### Positions

The renderer records where it expects each heading and link to land in the
reader's text (UTF-16 offsets) and the text it expects there. After AppKit
parses the RTF, `core::LocatePositions` checks each prediction against the
actual `NSTextStorage` string and, only when it misses, searches a bounded
window around it, carrying any drift forward. That is WinMDV's own lookup
(RichEdit drops one tab per table row), moved into the core and tested. A
link that cannot be found gets no link attribute rather than a wrong one.

### Links

`showDocument:` removes any `NSLinkAttributeName` the RTF reader produced and
sets, for each located link, the attribute value to the link's **index** in
`Document::links`. `textView:clickedOnLink:atIndex:` looks the target up and
passes it to `core::ClassifyLink`, so a click never reaches the system
unchecked. Link appearance comes from `linkTextAttributes` (accent colour,
underline, pointing hand).

## Deliberate differences

- **Legacy encoding.** WinMDV falls back to the Windows ANSI code page,
  which is Windows-1252 on Western systems. MacMR always uses
  Windows-1252, implemented as a table in portable C++ so it is identical
  and testable everywhere (the five unassigned bytes map to C1 controls, as
  Windows' `MultiByteToWideChar` does).
- **GB18030.** WinMR tries GB18030 only when the Windows code page is not
  East Asian (otherwise the ANSI fallback is already Chinese). The Mac has
  no such code page, so MacMR always tries it before Windows-1252, with the
  same test: most byte pairs in A1-FE and the whole file valid GB18030.
- **Edit Externally in a `.txt` file.** WinMR opens the editor at the line
  of the shown text, whose heading lines have `#` added. MacMR notes the
  lines `AddChapterHeadings` rewrote (`LineEdit`) and `FilePlace` gives the
  line, column and offset in the file itself, so TextEdit's caret lands
  right too; on a heading line it goes to the line start.
- **Slug lower-casing.** WinMDV uses `CharLowerBuffW`. MacMR lower-cases
  ASCII, Latin-1, Latin Extended-A, Greek and Cyrillic itself; other scripts
  have no case. Headings in those scripts get the same slugs as before.
- **Colon rule for links.** WinMDV treats a colon anywhere but after a drive
  letter as a URL scheme. macOS has no drive letters, so only a colon before
  the first `/` makes a scheme; `notes/10:30.md` is a relative file.
- **Missing linked file.** In WinMDV a `.md` link to a missing file reports
  "File not found" but still tries to follow the `#fragment` in the current
  document. MacMR only follows the fragment when the file actually opened.
- **Find.** The system find bar replaces WinMDV's toolbar find box: same
  case-insensitive search, plus Find Next/Previous, highlighting of all
  matches and the standard ⌘F/⌘G keys. F3 / ⇧F3 still work.
- **Splitter.** An `NSSplitView` would fight the custom tab strip and the
  reader minimum (`core::SidebarLimit`), so the divider is a small view that
  does what WinMDV's does: drag, arrow keys ±10, Home 180, End 600, saved
  when the drag ends.
- **Single instance.** WinMDV keys its instance on the settings path, so a
  `--profile` test copy runs beside the user's. macOS starts one instance per
  bundle; `--profile` copies must be started from the binary directly.
- **Text size.** As in WinMDV, one size (50-250 %, saved as `TextScale`)
  covers the document and the contents. The slider at the right of the
  status line is drawn by `MmrStatusView` from `LayoutScaleControl`, in
  WinMDV's pixel numbers as points; ⌘ replaces Ctrl for the keys and the
  wheel. Other tabs' saved scroll offsets are scaled, as in WinMDV.
- **Edit Externally.** macOS has no "edit" verb; see the table above.
- **Reader context menu.** The reader's right-click menu is WinMR's
  (Translate, Copy, Select All, Translate on Hover), so NSTextView's own
  items (Look Up, Services, Speech, ...) are no longer offered there. The
  rest time is fixed at 0.5 s (WinMR uses the larger of Windows' hover
  time and 0.5 s; macOS has no such setting). EPUB is not ported, so only
  Markdown and text tabs translate.

## Window geometry

WinMDV's layout constants are in 96 dpi pixels; MacMR uses the same numbers
as points (tab row 38, toolbar 40, status 25, contents header 32, reader
padding 28 × 18, divider 8, sidebar 180-600, reader at least 320). The
minimum window width is computed by `core::MinimumClientWidth`: every
toolbar button visible, and with ten tabs in a row each still shows five
characters and an ellipsis (`core::MinimumTabWidth` from the measured width
of `abcde...` in the UI font). When a tab added beyond ten or twenty needs a
wider window, the window is widened, never the names squeezed below that.

The saved `Left`/`Top` are measured from the top-left of the main screen
(the one with the menu bar), as WinMDV measures from the primary monitor. A
saved frame that is on no connected screen is ignored.
