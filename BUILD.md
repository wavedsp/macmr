# Building MacMR

## Quick Start

```bash
cd <path-to-macmr>
./build.sh                  # Builds for this Mac's architecture and runs the tests
open build/MacMR.app       # Launch the app
```

Run `./build.sh --help` for the full set of options.

## Requirements

- macOS 12.0 or newer
- Apple silicon (arm64) or Intel (x86_64)
- CMake 3.24+ (`brew install cmake`)
- Xcode command line tools: `xcode-select --install`
- Full Xcode, for `./build.sh --xcode` only
- Network access on the first configure: CMake downloads MD4C
- zlib, for EPUB books: macOS's own `libz` (found by `find_package(ZLIB)`;
  on Linux install `zlib1g-dev` or your distribution's zlib headers)

## MD4C

MD4C is fetched by CMake `FetchContent` at the same pinned commit and SHA-256
as WinMDV:

```
https://codeload.github.com/mity/md4c/tar.gz/7fc1815a5eeba2af7d6120a76202bf59f3b6e6e4
SHA256 924d9a5443b7fa44a341feb027ae7bfd5db7696278920b17474799dce06ed959
```

A mismatching download fails the configure. MD4C is the only third party
code in the app; everything else ships with macOS. PDFs are drawn by Apple's
PDFKit (`PDFKit.framework`, part of macOS, linked by CMake); no PDF library
is downloaded or bundled.

## Building for Different Architectures

```bash
./build.sh              # this machine's own architecture - the default
./build.sh --arm        # Apple silicon, arm64
./build.sh --intel      # Intel, x86_64
./build.sh --universal  # One fat binary that runs on either Mac
./build.sh --xcode      # build-xcode/macmr.xcodeproj
./build.sh --clean      # delete the build directory first
```

`ARCH`, `BUILD_DIR` and `CONFIG` environment variables override the flags.
Run `--universal` before giving the app to an Intel Mac: a single
architecture build cannot catch the places where the two differ (`BOOL` is
`bool` on arm64 and `signed char` on x86_64).

Check the result with `lipo -info build/MacMR.app/Contents/MacOS/MacMR`;
`build.sh` prints it at the end.

## Application Icon

The artwork is WinMR's icon, unchanged:

- `assets/macmr.svg` is a byte-for-byte copy of WinMR's `src/winmr.svg`.
  It is the master; do not edit it.
- `assets/macmr.png` is that SVG rendered at 1024 x 1024, for example with
  librsvg (`rsvg-convert -w 1024 -h 1024 assets/macmr.svg -o
  assets/macmr.png`) or by drawing it with `NSImage` into a 1024 x 1024
  bitmap, which needs no extra tools.

  It is committed, so a Mac build needs no SVG tools. Re-run the command
  only if the SVG changes.

At build time CMake makes `MacMR.iconset` from the PNG with `sips -z`
(16, 32, 64, 128, 256, 512 and 1024 pixel images, the `@2x` variants
included), packs it with `iconutil -c icns` into `MacMR.icns`, and copies
that into `MacMR.app/Contents/Resources`. `Info.plist` names it as
`CFBundleIconFile`. Both tools are part of macOS.

## Dictionary

The translation popup needs CC-CEDICT and jieba's word counts, which are not
in the repository. `cmake/Dictionary.cmake` downloads them at configure time
into `<build>/dictionary` (once; a stamp file remembers the version) from the
URLs WinMR pins, with the same SHA-256 hashes: jieba's `dict.txt` must match
(it is saved as `jieba_dict.txt`); MDBG republishes CC-CEDICT under the same
URL, so a different hash only warns and the current file is used, as WinMR's
`get-dependencies.ps1` does. `cedict_ts.u8` is unpacked from the zip, and
both files go into `MacMR.app/Contents/Resources`. Set
`WAVEDSP_DEPS_MIRROR` (environment) to a folder holding `cedict-<version>.zip` and
`jieba-dict-<version>.txt` to build offline. If the download fails, or with
`-DMACMR_DICTIONARY=OFF`, MacMR builds without them and simply offers no
translation. The dictionary test (`macmr_dictionarytests`) then runs only on
its small built-in sample.

## Running

```bash
open build/MacMR.app                       # the normal way
open -a build/MacMR.app notes.md other.md  # open files, as the Finder does
build/MacMR.app/Contents/MacOS/MacMR notes.md
```

Command line options, as WinMDV's:

| Option | Meaning |
| --- | --- |
| `--profile <folder>` | Use `<folder>/settings.ini` instead of `~/Library/Application Support/MacMR/settings.ini` |
| `--smoke-test` | Self-check against the given file; saves no settings |
| `--report <file>` | With `--smoke-test`: write PASS/FAIL there and quit, exit code 0 or 1 |
| `--version`, `--help` | Print and exit |

Smoke test:

```bash
build/MacMR.app/Contents/MacOS/MacMR --smoke-test --report smoke.txt README.md
echo $?; cat smoke.txt
```

With a PDF the smoke test checks the page count, zoom, fit width and fit
page, that the PDF commands are enabled, go to page with back and forward,
rotation, layouts, find, printing, copying a page, document info and the
thumbnails (`pdf_pages`, `pdf_contents`, `pdf_zoom`, `pdf_fit_width`,
`pdf_fit_page`, `pdf_commands_on`, `pdf_pages_and_back`, `pdf_rotation`,
`pdf_layout`, `pdf_find`, `pdf_print`, `pdf_copy_page`, `pdf_info`,
`pdf_thumbnails` in the report):

```bash
cupsfilter LICENSE > build/sample.pdf 2>/dev/null
build/MacMR.app/Contents/MacOS/MacMR --smoke-test --report smoke-pdf.txt build/sample.pdf
echo $?; cat smoke-pdf.txt
```

With an EPUB book the smoke test also reports the contents (`contents`,
`contents_top_level` after Collapse All), the pictures read from the book and
drawn (`book_pictures_shown`, `book_pictures_drawn`), the book's fonts
(`book_fonts`) and a jump through its first internal link (`book_link`):

```bash
build/MacMR.app/Contents/MacOS/MacMR --smoke-test --report smoke-epub.txt tests/data/book.epub
echo $?; cat smoke-epub.txt
```

The test books in `tests/data` are made by
`python3 tests/data/make_test_epubs.py` (standard library only).

To make MacMR available from "Open With" in the Finder, copy it to
`/Applications` (Launch Services registers it on first launch). It declares
Markdown documents (`net.daringfireball.markdown`; `.md`, `.markdown`), PDF
documents (`com.adobe.pdf`) and EPUB books (`org.idpf.epub-container`;
`.epub`) with the Viewer role at Alternate rank, so it never takes over the
default editor, PDF viewer or Books.

## macmr-convert

The `macmr_convert` target builds `macmr-convert` (see README, "Converting
books"); it is built with the app and copied into
`MacMR.app/Contents/MacOS`:

```bash
build/MacMR.app/Contents/MacOS/macmr-convert ~/Books          # <name>.md beside each book
build/MacMR.app/Contents/MacOS/macmr-convert -f -r ~/Books    # replace, and folders below
```

It needs ImageIO, so it is built on macOS only; `macmr_converttests` tests
the portable part (`core/Convert.cpp`) everywhere.

## Portable Core on Linux

`CMakeLists.txt` enables `OBJCXX` and the app target only on Apple. Elsewhere
it builds MD4C, `macmr_core` and the tests, with
`-Wall -Wextra -Wpedantic -Werror`:

```bash
cmake -S . -B build-linux -DCMAKE_BUILD_TYPE=Release
cmake --build build-linux -j
ctest --test-dir build-linux --output-on-failure
```

Without CMake:

```bash
gcc -O2 -c <md4c>/src/md4c.c <md4c>/src/entity.c
g++ -std=c++17 -Wall -Wextra -Wpedantic -Werror -DMACMR_VERSION=\"1.5.0\" \
    -I src -I <md4c>/src src/core/*.cpp tests/DocumentTests.cpp md4c.o entity.o \
    -lz -o DocumentTests && ./DocumentTests
```

(likewise `SettingsTests.cpp`, `TabModelTests.cpp`, `EpubTests.cpp` and
`ConvertTests.cpp`; the last three need `-DMACMR_TEST_DATA=\"tests/data\"`).
