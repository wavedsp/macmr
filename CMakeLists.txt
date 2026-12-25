cmake_minimum_required(VERSION 3.24)

# The GUI is Objective-C++ and only exists on macOS. The document, settings
# and tab model are plain C++17, so they and the tests build anywhere, which
# keeps the core honest. MD4C is C on every platform.
if(APPLE)
    project(macmr VERSION 1.5.0 LANGUAGES C CXX OBJCXX)
else()
    project(macmr VERSION 1.5.0 LANGUAGES C CXX)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_XCODE_SCHEME_DEBUG_DOCUMENT_VERSIONING OFF)

option(MACMR_WARNINGS_AS_ERRORS "Treat warnings in MacMR's own C++ code as errors" ON)

if(APPLE)
    set(CMAKE_OBJCXX_STANDARD 17)
    set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
    # Apple silicon and Intel. Drop to one architecture to halve build time.
    if(NOT CMAKE_OSX_ARCHITECTURES)
        set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64")
    endif()
    if(NOT CMAKE_OSX_DEPLOYMENT_TARGET)
        set(CMAKE_OSX_DEPLOYMENT_TARGET "12.0")
    endif()
endif()

# ---------------------------------------------------------------------------
# MD4C - the Markdown parser, pinned to the same commit and hash as WinMDV.
# ---------------------------------------------------------------------------
include(FetchContent)
FetchContent_Declare(md4c
    URL https://codeload.github.com/mity/md4c/tar.gz/7fc1815a5eeba2af7d6120a76202bf59f3b6e6e4
    URL_HASH SHA256=924d9a5443b7fa44a341feb027ae7bfd5db7696278920b17474799dce06ed959
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE
    SOURCE_SUBDIR unused
)
FetchContent_MakeAvailable(md4c)
add_library(macmr_parser STATIC
    "${md4c_SOURCE_DIR}/src/md4c.c"
    "${md4c_SOURCE_DIR}/src/entity.c"
)
target_include_directories(macmr_parser PUBLIC "${md4c_SOURCE_DIR}/src")
set_target_properties(macmr_parser PROPERTIES POSITION_INDEPENDENT_CODE ON)

set(MACMR_CXX_WARNINGS
    $<$<CXX_COMPILER_ID:MSVC>:/W4>
    $<$<NOT:$<CXX_COMPILER_ID:MSVC>>:-Wall;-Wextra;-Wpedantic>
)
if(MACMR_WARNINGS_AS_ERRORS)
    list(APPEND MACMR_CXX_WARNINGS
        $<$<CXX_COMPILER_ID:MSVC>:/WX>
        $<$<NOT:$<CXX_COMPILER_ID:MSVC>>:-Werror>
    )
endif()

# ---------------------------------------------------------------------------
# macmr_core - portable renderer, settings file and tab model.
# No toolkit headers here. If this list ever needs a UI header, something has
# leaked into the wrong layer.
# ---------------------------------------------------------------------------
add_library(macmr_core STATIC
    src/core/Convert.cpp
    src/core/Emoji.cpp
    src/core/Dictionary.cpp
    src/core/Epub.cpp
    src/core/EpubArchive.cpp
    src/core/EpubConverter.cpp
    src/core/EpubStyles.cpp
    src/core/Highlight.cpp
    src/core/MdDocument.cpp
    src/core/PdfTitle.cpp
    src/core/PlainText.cpp
    src/core/Settings.cpp
    src/core/TabBook.cpp
    src/core/TabModel.cpp
    src/core/TextFonts.cpp
)
target_include_directories(macmr_core PUBLIC src)
target_link_libraries(macmr_core PUBLIC macmr_parser)
# GB18030 text is decoded with iconv: libiconv on macOS, part of libc on Linux.
find_package(Iconv REQUIRED)
target_link_libraries(macmr_core PRIVATE Iconv::Iconv)
# EPUB books are ZIP archives: zlib inflates them (the system libz on macOS).
find_package(ZLIB REQUIRED)
target_link_libraries(macmr_core PRIVATE ZLIB::ZLIB)
target_compile_options(macmr_core PRIVATE $<$<COMPILE_LANGUAGE:CXX>:${MACMR_CXX_WARNINGS}>)
target_compile_definitions(macmr_core PUBLIC MACMR_VERSION="${PROJECT_VERSION}")

# CC-CEDICT and jieba's word counts for the translation popup.
include(cmake/Dictionary.cmake)
set(MACMR_DICTIONARY_FILES ${MACMR_CEDICT} ${MACMR_WORD_COUNTS})

# ---------------------------------------------------------------------------
# macmr - the AppKit application bundle.
# ---------------------------------------------------------------------------
if(APPLE)
    # The artwork is WinMR's own: assets/macmr.png is assets/macmr.svg
    # (a byte-identical copy of winmr.svg) rendered at 1024 x 1024. sips
    # scales it to every size the iconset needs and iconutil packs them.
    set(MACMR_APP_ICON_SOURCE "${CMAKE_SOURCE_DIR}/assets/macmr.png")
    set(MACMR_APP_ICONSET "${CMAKE_CURRENT_BINARY_DIR}/MacMR.iconset")
    set(MACMR_APP_ICON "${CMAKE_CURRENT_BINARY_DIR}/MacMR.icns")
    find_program(MACMR_SIPS_EXECUTABLE sips REQUIRED)
    find_program(MACMR_ICONUTIL_EXECUTABLE iconutil REQUIRED)

    add_custom_command(
        OUTPUT "${MACMR_APP_ICON}"
        COMMAND "${CMAKE_COMMAND}" -E rm -rf "${MACMR_APP_ICONSET}"
        COMMAND "${CMAKE_COMMAND}" -E make_directory "${MACMR_APP_ICONSET}"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 16 16 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_16x16.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 32 32 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_16x16@2x.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 32 32 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_32x32.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 64 64 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_32x32@2x.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 128 128 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_128x128.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 256 256 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_128x128@2x.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 256 256 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_256x256.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 512 512 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_256x256@2x.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 512 512 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_512x512.png"
        COMMAND "${MACMR_SIPS_EXECUTABLE}" -z 1024 1024 "${MACMR_APP_ICON_SOURCE}" --out "${MACMR_APP_ICONSET}/icon_512x512@2x.png"
        COMMAND "${MACMR_ICONUTIL_EXECUTABLE}" -c icns "${MACMR_APP_ICONSET}" -o "${MACMR_APP_ICON}"
        DEPENDS "${MACMR_APP_ICON_SOURCE}"
        COMMENT "Generating MacMR application icon"
        VERBATIM
    )

    add_executable(macmr MACOSX_BUNDLE
        src/main.mm
        src/MacmrApp.mm
        src/AppShared.mm
        src/AppViews.mm
        src/ReaderLayout.mm
        src/AppPdf.mm
        src/AppEpub.mm
        src/HelpWindow.mm
        src/PdfReader.mm
        src/TranslatePopup.mm
        src/Translator.mm
        ${MACMR_DICTIONARY_FILES}
        "${MACMR_APP_ICON}"
        LICENSE
        THIRD_PARTY_NOTICES.md
    )
    target_link_libraries(macmr PRIVATE macmr_core)
    target_compile_options(macmr PRIVATE
        $<$<COMPILE_LANGUAGE:OBJCXX>:-Wall;-Wextra;-fobjc-arc>
    )

    # Everything below ships with macOS; MD4C is the only third party code.
    target_link_libraries(macmr PRIVATE
        "-framework Cocoa"
        "-framework ApplicationServices"
        "-framework UniformTypeIdentifiers"
        "-framework PDFKit"
    )

    # The COMPILE_LANGUAGE generator expression above is ignored by the Xcode
    # generator, which would then compile the ARC code under manual retain and
    # release. Set the build setting as well so macmr.xcodeproj matches the
    # command line build.
    set_target_properties(macmr PROPERTIES
        XCODE_ATTRIBUTE_CLANG_ENABLE_OBJC_ARC YES
        XCODE_GENERATE_SCHEME YES
        OUTPUT_NAME "MacMR"
        MACOSX_BUNDLE_BUNDLE_NAME "MacMR"
        MACOSX_BUNDLE_GUI_IDENTIFIER "org.tianwang.macmr"
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_COPYRIGHT "Copyright 2026 Tian Wang"
        MACOSX_BUNDLE_ICON_FILE "MacMR.icns"
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_SOURCE_DIR}/src/Info.plist.in"
    )

    set_source_files_properties("${MACMR_APP_ICON}" PROPERTIES
        GENERATED TRUE
        MACOSX_PACKAGE_LOCATION "Resources"
    )
    # The licences travel inside the bundle, as WinMDV copies them beside
    # the executable.
    set_source_files_properties(LICENSE THIRD_PARTY_NOTICES.md PROPERTIES
        MACOSX_PACKAGE_LOCATION "Resources"
    )
    # The dictionary goes into Resources too; without it MacMR just offers
    # no translations.
    if(MACMR_DICTIONARY_FILES)
        set_source_files_properties(${MACMR_DICTIONARY_FILES} PROPERTIES
            MACOSX_PACKAGE_LOCATION "Resources"
        )
    endif()
    # macmr-convert: the command line book converter (core/Convert.h), its
    # pictures shrunk with ImageIO. It also travels in the bundle, beside
    # the app's own executable.
    add_executable(macmr_convert src/tools/macmr-convert.cpp)
    set_target_properties(macmr_convert PROPERTIES OUTPUT_NAME "macmr-convert")
    target_link_libraries(macmr_convert PRIVATE macmr_core
        "-framework CoreFoundation" "-framework ApplicationServices" "-framework ImageIO")
    target_compile_options(macmr_convert PRIVATE ${MACMR_CXX_WARNINGS})
    add_dependencies(macmr macmr_convert)

    # Finder shows the bundle directory's date, which a relink does not
    # change, so stamp the bundle whenever the app is rebuilt.
    add_custom_command(TARGET macmr POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different "$<TARGET_FILE:macmr_convert>" "$<TARGET_FILE_DIR:macmr>/"
        COMMAND touch "$<TARGET_BUNDLE_DIR:macmr>"
        VERBATIM
    )
endif()

# ---------------------------------------------------------------------------
# Tests - portable, so they run on the Mac and on Linux.
# ---------------------------------------------------------------------------
include(CTest)
if(BUILD_TESTING)
    if(APPLE)
        add_executable(macmr_readertests tests/ReaderTests.mm src/MacmrApp.mm src/AppShared.mm src/AppViews.mm src/ReaderLayout.mm
            src/AppPdf.mm src/AppEpub.mm src/HelpWindow.mm src/PdfReader.mm src/TranslatePopup.mm src/Translator.mm)
        target_compile_options(macmr_readertests PRIVATE -Wall -Wextra -fobjc-arc)
        target_compile_definitions(macmr_readertests PRIVATE MACMR_TEST_DATA="${CMAKE_SOURCE_DIR}/tests/data")
        target_link_libraries(macmr_readertests PRIVATE macmr_core
            "-framework Cocoa" "-framework ApplicationServices" "-framework UniformTypeIdentifiers"
            "-framework PDFKit")
        add_test(NAME macmr_readertests COMMAND macmr_readertests)
        set_tests_properties(macmr_readertests PROPERTIES TIMEOUT 30)
    endif()
    foreach(test_name ConvertTests DictionaryTests DocumentTests EpubTests PdfTitleTests SettingsTests TabModelTests)
        string(TOLOWER "${test_name}" test_target)
        add_executable(macmr_${test_target} tests/${test_name}.cpp)
        target_link_libraries(macmr_${test_target} PRIVATE macmr_core)
        target_compile_options(macmr_${test_target} PRIVATE ${MACMR_CXX_WARNINGS})
        add_test(NAME macmr_${test_target} COMMAND macmr_${test_target})
    endforeach()
    target_compile_definitions(macmr_epubtests PRIVATE MACMR_TEST_DATA="${CMAKE_SOURCE_DIR}/tests/data")
    target_link_libraries(macmr_epubtests PRIVATE ZLIB::ZLIB)
    target_compile_definitions(macmr_tabmodeltests PRIVATE MACMR_TEST_DATA="${CMAKE_SOURCE_DIR}/tests/data")
    target_compile_definitions(macmr_converttests PRIVATE MACMR_TEST_DATA="${CMAKE_SOURCE_DIR}/tests/data")
    if(MACMR_CEDICT)
        target_compile_definitions(macmr_dictionarytests PRIVATE MACMR_CEDICT="${MACMR_CEDICT}")
    endif()
endif()
