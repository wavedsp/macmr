# ---------------------------------------------------------------------------
# The translation dictionary: CC-CEDICT (cedict_ts.u8) and jieba's word
# counts (dict.txt, shipped as jieba_dict.txt), pinned as WinMR pins them in
# native-dependencies.json. They are fetched at configure time into
# <build>/dictionary and copied into the bundle's Resources. Without them
# MacMR still builds; it then simply offers no translation.
#
# The archive is taken from the folder named by WAVEDSP_DEPS_MIRROR when it
# holds cedict-<version>.zip / jieba-dict-<version>.txt, as WinMR's
# get-dependencies.ps1 does, otherwise from the pinned URL. MDBG republishes
# CC-CEDICT daily under the same URL, so when the pinned checksum no longer
# matches, the current file is used with a warning, as WinMR does. jieba is
# pinned to a commit and must match.
#
# Sets MACMR_CEDICT and MACMR_WORD_COUNTS to the files, or to empty.
# ---------------------------------------------------------------------------

option(MACMR_DICTIONARY "Download CC-CEDICT and jieba's word counts for the translation popup" ON)

set(MACMR_CEDICT_VERSION "2026-12-17")
set(MACMR_CEDICT_URL "https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.zip")
set(MACMR_CEDICT_SHA256 "f820ae2932c5cfe9f07ec7b135a8473f81df903ecfdc9ad5d4e5230043a7289b")
set(MACMR_JIEBA_VERSION "dafc73425e618c1a0d562f84362b46bedf579bdb")
set(MACMR_JIEBA_URL "https://raw.githubusercontent.com/fxsjy/jieba/${MACMR_JIEBA_VERSION}/jieba/dict.txt")
set(MACMR_JIEBA_SHA256 "7197c3211ddd98962b036cdf40324d1ea2bfaa12bd028e68faa70111a88e12a8")

set(MACMR_DICTIONARY_DIR "${CMAKE_BINARY_DIR}/dictionary")
set(MACMR_CEDICT "")
set(MACMR_WORD_COUNTS "")

# Fetches `url` (or the mirror's `name`) to `file`. Sets `result` to the
# file's SHA-256, or to empty when it could not be had.
function(macmr_fetch_dependency name url file result)
    set(${result} "" PARENT_SCOPE)
    if(DEFINED ENV{WAVEDSP_DEPS_MIRROR} AND EXISTS "$ENV{WAVEDSP_DEPS_MIRROR}/${name}")
        file(COPY_FILE "$ENV{WAVEDSP_DEPS_MIRROR}/${name}" "${file}")
    else()
        message(STATUS "Downloading ${url}")
        file(DOWNLOAD "${url}" "${file}" STATUS status TIMEOUT 120 INACTIVITY_TIMEOUT 30)
        list(GET status 0 code)
        if(NOT code EQUAL 0)
            list(GET status 1 reason)
            file(REMOVE "${file}")
            message(WARNING "Cannot download ${url} (${reason}); MacMR builds without the translation dictionary.")
            return()
        endif()
    endif()
    file(SHA256 "${file}" hash)
    set(${result} "${hash}" PARENT_SCOPE)
endfunction()

if(MACMR_DICTIONARY)
    file(MAKE_DIRECTORY "${MACMR_DICTIONARY_DIR}")
    set(cedict_file "${MACMR_DICTIONARY_DIR}/cedict_ts.u8")
    set(cedict_stamp "${MACMR_DICTIONARY_DIR}/cedict.stamp")
    set(cedict_stamp_text "cedict ${MACMR_CEDICT_VERSION} ${MACMR_CEDICT_URL}")
    set(cedict_ready FALSE)
    if(EXISTS "${cedict_file}" AND EXISTS "${cedict_stamp}")
        file(READ "${cedict_stamp}" stamp)
        if(stamp STREQUAL cedict_stamp_text)
            set(cedict_ready TRUE)
        endif()
    endif()
    if(NOT cedict_ready)
        set(zip "${MACMR_DICTIONARY_DIR}/cedict-${MACMR_CEDICT_VERSION}.zip")
        macmr_fetch_dependency("cedict-${MACMR_CEDICT_VERSION}.zip" "${MACMR_CEDICT_URL}" "${zip}" hash)
        if(hash)
            if(NOT hash STREQUAL MACMR_CEDICT_SHA256)
                message(WARNING "CC-CEDICT ${MACMR_CEDICT_VERSION} has been republished upstream (SHA-256 ${hash}, "
                    "pinned ${MACMR_CEDICT_SHA256}); using the current dictionary.")
            endif()
            file(ARCHIVE_EXTRACT INPUT "${zip}" DESTINATION "${MACMR_DICTIONARY_DIR}" PATTERNS cedict_ts.u8)
            file(REMOVE "${zip}")
            if(EXISTS "${cedict_file}")
                file(WRITE "${cedict_stamp}" "${cedict_stamp_text}")
                set(cedict_ready TRUE)
            else()
                message(WARNING "The CC-CEDICT archive has no cedict_ts.u8; MacMR builds without the translation dictionary.")
            endif()
        endif()
    endif()
    if(cedict_ready)
        set(MACMR_CEDICT "${cedict_file}")
        message(STATUS "CC-CEDICT: ${cedict_file}")
    endif()

    set(jieba_file "${MACMR_DICTIONARY_DIR}/jieba_dict.txt")
    set(jieba_ready FALSE)
    if(EXISTS "${jieba_file}")
        file(SHA256 "${jieba_file}" hash)
        if(hash STREQUAL MACMR_JIEBA_SHA256)
            set(jieba_ready TRUE)
        endif()
    endif()
    if(NOT jieba_ready AND cedict_ready)
        macmr_fetch_dependency("jieba-dict-${MACMR_JIEBA_VERSION}.txt" "${MACMR_JIEBA_URL}" "${jieba_file}" hash)
        if(hash STREQUAL MACMR_JIEBA_SHA256)
            set(jieba_ready TRUE)
        elseif(hash)
            file(REMOVE "${jieba_file}")
            message(WARNING "jieba's dict.txt does not match its pinned SHA-256 (${hash}); "
                "translations are ranked without word counts.")
        endif()
    endif()
    if(jieba_ready AND cedict_ready)
        set(MACMR_WORD_COUNTS "${jieba_file}")
    endif()
endif()
