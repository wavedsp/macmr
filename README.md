# MacMR

Multi-Reader for macOS - a fast, read-only reader for Markdown, plain text,
PDF and EPUB books.

MacMR grew out of **MacMDV**, the macOS port of the Markdown viewer
**WinMDV**: it keeps their renderer, behaviour and look, and adds other
formats beside Markdown: PDF (through PDFKit) and EPUB books, as WinMR
does. Every file
opens in a tab with a table of contents, and reloads when it changes on
disk. MacMR never writes to a document.

## Features

- CommonMark and GitHub extensions (tables, task lists, strikethrough,
  autolinks) through MD4C, rendered natively - no web view, no JavaScript.
  Raw HTML is shown as text, never run. Table columns are sized to their
  content (short columns stay narrow, long text wraps in the wide ones) and
  table text is never bold; code blocks are drawn as one filled box, and
  inline code is scaled to the text around it.
- **Chinese ⇄ English translation**, as in WinMR: Markdown and text tabs look
  words up in CC-CEDICT (about 125 000 entries), shipped in
  `MacMR.app/Contents/Resources` as `cedict_ts.u8`. Rest the mouse on an
  English word for a moment and a popup shows its Chinese words (simplified,
  even for traditional text) with pinyin and meanings, most common first;
  inflected forms (`eating`, `books`, `tried`) are looked up as their base
  word, noted as `eating → eat`. Chinese has no spaces, so it is never
  guessed from the mouse alone: select a word or phrase, then rest the mouse
  on the selection. A one-word selection shows all its readings (行 xíng,
  háng), a longer one is split into dictionary words, longest match first,
  each with its main reading. Right-clicking (or Control-clicking) the text
  offers Translate (the selection, or the word under the mouse, Chinese
  included), Copy, Select All and Translate on Hover, which turns the hover
  popup on or off for that document: off for a new document and remembered
  per document (`Hover<n>` in settings.ini's `[History]`). The popup follows the
  theme and never takes the focus; it closes when the mouse leaves the word,
  on a click, scroll or key, or with Esc. The dictionary is read on a
  background queue the first time the mouse moves over the text. English
  results are ranked by the word counts of jieba's dictionary
  (`jieba_dict.txt`, beside `cedict_ts.u8`); without it the ranking falls
  back to guessing from common characters, and without `cedict_ts.u8`
  translation is simply not offered. PDFs are not translated.
- **Inline pictures**: local PNG, JPEG, GIF, BMP, WebP, TIFF and ICO files (up
  to 32 MB, decoded by `NSImage`) are drawn in the text at their own size
  scaled by the text size, shrunk to fit the reader width or their table column.
  Clicking a picture opens it in the default image viewer. Remote URLs and
  missing files stay `[Image: alt]` links.
- **PDF viewing**: `.pdf` files (or files starting with `%PDF-`) open in a
  tab like Markdown and are shown by macOS's own PDFKit, fitted to the window
  width (at most 200 %) by default. The status line shows "Page n of N" and
  the zoom; the page, zoom and rotation are remembered per tab.
  - **Contents**: the PDF's bookmarks in the sidebar, following the page;
    **PAGES** switches to page thumbnails.
  - **Find** (⌘F) in a find bar over the pages, with "n of N" matches.
  - **Go** menu: Go to Page (⌥⌘G, number or page label; also a click on the
    status), Back / Forward (⌘[ / ⌘]) through jumps and links,
    previous / next / first / last page.
  - **Zoom**: slider, ⌘+ / ⌘− and ⌘ + wheel 10 % to 800 %; ⌘0 fit width,
    ⌥⌘9 fit page, ⌥⌘0 actual size.
  - **Page Layout**: single or two pages side by side, continuous or not,
    with a Book option (cover alone); rotate with ⌥⌘L / ⌥⌘R.
  - Text selection, copy and drag; Copy Page as Image (⌥⌘C); a context
    menu with Look Up and Search with Google.
  - Links to pages, to other PDFs (`#page=N`) and to .md files; web and mail
    links open in the default app.
  - Password-protected PDFs ask for the password (kept in memory only);
    Document Info (⌘I); Print; Edit externally opens the default PDF app.
  - Dark PDF Pages (inverted in Ayu Dark) and Show PDF Annotations options.
  - Damaged files show an error as for Markdown.
- **EPUB books**: EPUB 2 and EPUB 3 `.epub` files open in a tab and are shown
  like Markdown, so find, text size, themes, printing and the contents sidebar
  all work. Each chapter of the reading order is converted from XHTML to
  Markdown (headings, paragraphs, emphasis, lists, quotes, code, tables,
  pictures, links; scripts, styles and page-break markers are dropped) and the
  chapters follow one another divided by a rule. The book's own table of
  contents (the EPUB 3 nav, else the EPUB 2 NCX) fills the contents sidebar,
  first folded to the top level; entries need not repeat the chapter's
  heading. When it lists less than the book holds, such as only its volumes,
  it is filled in from the book's own contents pages, else from chapter lines
  styled as paragraphs, nested under the entries they fall in. Books made from
  plain text that lost their line breaks are split again at each old
  paragraph's `　　` indent. Links within the book move to their place, links
  to other files and the web open as usual, and the book's pictures are drawn
  in the text straight from the archive. A picture standing for a rare
  character (sized in em, or of class `gaiji`) is drawn at the size of the
  text around it. Of the publisher's CSS only fonts are applied, such as
  quotes in KaiTi: the `font-family` of simple rules (tag, `.class`,
  `tag.class`) and `style` attributes, using installed fonts only (an
  `@font-face` counts through its `local()` names; Chinese and Windows font
  names such as 楷体, 宋体, 黑体, 仿宋 or SimSun map to the Mac's Kaiti SC,
  Songti SC, Heiti SC, STFangsong and so on). Headings and code keep the
  reader's fonts, and the body font, sizes and colours stay the reader's.
  Fixed-layout pages are not applied, and Edit Externally is muted. Books
  with DRM show "This EPUB is protected (DRM) and cannot be shown."; font
  obfuscation alone is not DRM and is read. Damaged books, and books over
  512 MB, show their error in the status line.
- **Chapter headings for plain text**: a `.txt` file without Markdown
  headings gets them from its chapter lines, so a novel has a contents
  sidebar. Short lines such as `第一卷`, `第一章 ...`, `第十回`, `第三节`,
  `序言`, `后记`, `Part One`, `Chapter 3`, `Chapter IV` or `Epilogue` become
  headings, ranked volume, chapter, section, and the first line becomes the
  title. Lines that end like a sentence, numbered list items and a plain
  list of chapter titles (repeated later) are left alone, as is a file with
  only one chapter line. Lines such as `1.“犯强汉者，虽远必诛！”` or
  `2.豺狼当道` after a blank line are chapters too when they are numbered 1,
  2, 3 and so on, at least three of them; the number must be followed
  directly by the title, so a Markdown list item (`1. text`) is never one.
  Only the shown text changes, never the file, and Edit Externally still
  opens the file at the line you are reading.
- **Plain text paragraphs**: each line of a `.txt` file is a paragraph, as
  most Chinese novels are written, even without blank lines between them. A
  hard-wrapped file (most lines broken near the same width, up to 160
  columns, like Project Gutenberg books) is read as Markdown instead: lines
  join into paragraphs that blank lines separate, and lines that start with
  `　`, a tab or two spaces still begin a new one. Chinese lines join with
  no space between them. `.md` files are rendered as before.
- **YAML front matter** (`---` at the very top) is shown as a highlighted
  code block instead of a rule and a heading, and is left out of the
  contents.
- **Syntax highlighting** in fenced code blocks with a language: C/C++, C#,
  Java/Kotlin, JavaScript/TypeScript, JSON, Python, PowerShell, shell, batch,
  Rust, Go, Swift, SQL, YAML, INI/TOML, XML/HTML, CSS, CMake, Lua, Ruby, PHP
  and diff; other code stays plain.
- **Emoji shortcodes** such as `:rocket:` and `:tada:` (the common GitHub
  set) outside code.
- **Help** (⌘?, F1 or the Help button) opens a scrollable guide to reading,
  the toolbar, the tab menu, the text size and every shortcut key, in the
  current theme; MacMR > About MacMR shows the version
- **Print or save as PDF** (⌘P or the Print button) through the system print
  panel; the paper always gets Ayu Light at 100 % with the file name and page
  number at the foot of each page.
- **Contents** sidebar listing the headings (up to 2000), nested by level.
  Click an entry to jump to it; the entry for the section you are reading is
  highlighted as you scroll. Folded entries are remembered per file.
  Right-clicking the contents (Markdown, EPUB or PDF) offers Expand All and
  Collapse All (folded to the top level). The sidebar is resizable with the
  mouse or, when focused, the arrow keys.
- **Tabs**: up to 20 files in at most two rows of ten. Every tab shows its
  file name, cut with an ellipsis when needed; hover for the full path.
  Opening a 21st file - from the Open panel, the Finder, a drop,
  `open -a MacMR` or a link - shows a warning listing what was not opened.
  Nothing is ever dropped silently.
- **Tab menu**: right-click (or Control-click) a tab for Copy File Name,
  Copy Full Path (to the clipboard; the status line confirms), Show in
  Finder, Reload and Close.
- **Links**: `#heading` scrolls within the document, a relative `.md`, `.pdf`
  or `.epub` link opens in a new tab (and follows its own `#fragment`), `http`, `https` and
  `mailto` go to the default browser or mail app, a linked picture opens in
  the default viewer. Anything else is ignored.
- **Auto reload**: the shown file is checked once a second and reloaded when
  it changes; the reading position is kept. A file that failed to load is
  retried, as WinMDV does.
- **Encodings**: UTF-8 with or without BOM, UTF-16 LE/BE with BOM, Chinese
  GB18030 (GBK, GB2312) when the text is mostly common Chinese characters,
  otherwise Windows-1252. Files above 64 MB are refused. In GBK text the
  undefined pair A3 A0, which old Chinese text tools wrote to indent
  paragraphs, is shown as a full-width space rather than a box.
- **Themes**: Ayu Dark and Ayu Light (MarkText's palettes), switched with the
  toolbar button or ⌘T and remembered.
- **Find** with the standard macOS find bar (⌘F, ⌘G, ⇧⌘G, also F3).
- **Text size**: one size, 50 % to 250 % in 10 % steps, for body text,
  headings, code, tables and the contents sidebar: drag the slider at the
  right of the status line, click its small or large "A", or use ⌘+ / ⌘−,
  ⌘ + wheel or the wheel over the slider; click the percentage or press ⌘0
  for 100 %. The reading position is kept when the size changes.
- Edit Externally (⌘E), drag and drop of files. If the editor cannot be
  started, the reason is shown in the status line. The reader shows a
  caret, placed by a click or a find; the editor opens at that line (or at
  the first line shown when the caret is scrolled away), as WinMDV does with
  Notepad. Xcode is told the line through its `xed` tool, Sublime Text and
  CotEditor through `subl` and `cot`, VS Code, BBEdit, TextMate and MacVim
  through their URL schemes. TextEdit takes no line, so MacMR moves its
  caret through the Accessibility API; that needs MacMR allowed under
  System Settings > Privacy & Security > Accessibility (asked once a run,
  and needed again after a rebuild changes the signature). Other editors
  open at the top.
- **Hover feedback**: toolbar buttons (with an accent underline), tabs, tab
  close boxes and the text-size "A" / "A" / percentage light up under the
  pointer and show a hand cursor; Edit, Reload and Print are drawn muted
  while no file is open.
- The session - open tabs, active tab, theme, text size, sidebar width and
  visibility, window frame - is saved in the `[MacMR]` section of
  `~/Library/Application Support/MacMR/settings.ini`. As in WinMR, each
  document also has a record in `[History]`, kept after its tab is closed:
  its reading position, folded contents, a PDF's zoom and rotation, and its
  own Translate on Hover (off at first). Records are in most recently used
  order (opening, switching to or closing a tab moves a document to the
  top), up to 200, and an open document's record is never dropped.

## Keyboard

| Keys | Action |
| --- | --- |
| ⌘O | Open files |
| ⌘W | Close tab |
| ⌃Tab / ⌃⇧Tab, ⌘} / ⌘{ | Next / previous tab |
| ⌘1 … ⌘9 | Go to tab |
| ⌘F, ⌘G / F3, ⇧⌘G / ⇧F3 | Find, next, previous |
| ⌘R / F5 | Reload |
| ⌘E | Edit externally |
| ⌘P | Print or save as PDF |
| ⌘B | Show or hide contents |
| F6 | Move focus between contents and document |
| ⌘T | Switch theme |
| ⌘+ / ⌘− / ⌘0 | Larger / smaller / normal text size (PDF: zoom, ⌘0 fits width) |
| ⌘ + wheel | Larger / smaller text size (PDF: zoom) |
| ⌥⌘G | PDF: go to page |
| ⌘[ / ⌘] | PDF: back / forward |
| ⌥⌘9 / ⌥⌘0 | PDF: fit page / actual size |
| ⌥⌘L / ⌥⌘R | PDF: rotate left / right |
| ⌥⌘C | PDF: copy page as image |
| ⌘I | PDF: document info |
| ⌘? / F1 | MacMR Help |
| Esc | Close the translation popup |

## Building

See [BUILD.md](BUILD.md). In short, on a Mac with the Xcode command line
tools and CMake:

```bash
./build.sh
open build/MacMR.app
```

The portable core (renderer, settings, tab model, dictionary) and its tests
also build on Linux; see BUILD.md. CMake downloads CC-CEDICT and jieba's
word counts (pinned URLs and SHA-256 hashes, `cmake/Dictionary.cmake`) and
copies them into the app bundle; `-DMACMR_DICTIONARY=OFF` builds without.

## Converting books

`macmr-convert`, built with MacMR (and copied into
`MacMR.app/Contents/MacOS`), converts every `.txt` and `.epub` book in a
folder (or the files given) to a Markdown file beside it, for MacMR or any
other Markdown viewer; it is WinMR's `WinMR-convert`. Text is decoded as
MacMR reads it (UTF-8, UTF-16, GBK/GB18030) and its chapters are found from
the whole book: the chapter lines MacMR knows (`第一章 ...`, `序言`,
`1.标题`), the titles of a contents list where they come again in the text,
series of lines that number the same words 1, 2, 3, and titles with a
subtitle after a dash. Hard wrapped lines are joined into paragraphs. An EPUB
book is converted as MacMR shows it: its pictures go to a `<name>.images`
folder (large or high-resolution pictures brought to 96 dpi and at most 1600
pixels with ImageIO, as WinMR does with WIC; the rest keep their bytes), the
table of contents becomes headings, links within the book lead to the
heading of the place they aim at (`#chapter-two`), and such chapter lines in its text are
added under them. A book that already has a `.md` is skipped unless `-f` is
given; `-r` also converts the folders below:

```bash
MacMR.app/Contents/MacOS/macmr-convert ~/Books        # writes ~/Books/<name>.md
MacMR.app/Contents/MacOS/macmr-convert -f -r ~/Books  # converts again, folders below too
```

## Layout

```
src/core/      Portable C++17: MdDocument (MD4C -> RTF), Settings (INI),
               TabModel (tabs, session, links, layout arithmetic),
               TabBook (a book's contents in a tab), Epub (EPUB -> Markdown:
               package and contents; EpubArchive = ZIP via zlib,
               EpubStyles = CSS fonts, EpubConverter = XHTML -> Markdown,
               EpubInternal.h shared), TextFonts (book fonts),
               Convert (macmr-convert),
               PlainText, Dictionary (CC-CEDICT lookups)
src/           Cocoa UI: main.mm, MacmrApp.{h,mm} (controller),
               AppShared.{h,mm} (shared state, helpers, interfaces),
               AppViews.mm (views), AppPdf.mm (PDF commands),
               AppEpub.mm (books, contents Expand / Collapse All),
               ReaderLayout.mm (table column widths, code boxes),
               HelpWindow.{h,mm}, PdfReader.{h,mm} (PDFKit),
               Translator.{h,mm} (hover and menu lookups),
               TranslatePopup.{h,mm} (the popup), Info.plist.in
src/tools/     macmr-convert.cpp (the converter, pictures via ImageIO)
cmake/         Dictionary.cmake (downloads the dictionary data)
tests/         Portable unit tests and Mac reader tests (CTest)
assets/        macmr.svg (WinMR's icon, unchanged) and macmr.png
docs/          PORTING.md - how WinMDV maps onto Cocoa
```

## License

MIT, see [LICENSE](LICENSE). Third party notices are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
