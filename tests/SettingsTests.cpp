/************************************************************************
 *
 *  MacMR - Settings Unit Test
 *
 *  FILE:      tests/SettingsTests.cpp
 *
 *  PURPOSE:   The INI format of settings.ini: parsing, escaping, the
 *             save/load round trip, default creation and the session keys
 *             WinMDV shares with MacMR.
 *
 *             Run by CTest as settings_tests.
 *
 *  Update:    2026.11 Created for MacMDV, port of WinMDV
 *
 ************************************************************************/

#include "core/Settings.h"
#include "core/TabModel.h"
#include "TestSupport.h"

#include <fstream>
#include <iostream>
#include <sstream>

using namespace macmr::core;
using macmr::test::Check;

namespace {

std::string ReadFile(const std::filesystem::path& path) {
  std::ifstream input(path, std::ios::binary);
  std::ostringstream text;
  text << input.rdbuf();
  return text.str();
}

void TestParse() {
  const auto settings = Settings::Parse(
    "\xef\xbb\xbf; comment\n# also a comment\n\n"
    "[Other]\nTheme=ignored\n"
    "[MacMR]\r\n  Theme = light \r\nSidebarWidth=320\nbroken line\n=novalue\n"
    "File0=/Users/me/a\\\\b\\nc.md\n");
  Check(settings.Get("Theme") == "light", "Section, trimming and CRLF");
  Check(settings.GetInt("SidebarWidth", 0) == 320, "Number");
  Check(settings.Get("File0") == "/Users/me/a\\b\nc.md", "Escapes decoded");
  Check(settings.Values().size() == 3, "Other sections, comments and broken lines ignored");
  Check(settings.GetInt("Theme", 7) == 7 && settings.GetInt("Missing", 9) == 9, "Integer fallbacks");
  Check(Settings::Parse("Count=2\n").GetInt("Count", 0) == 2, "Keys before any section");
  Check(Settings::Parse("[MacMR]\nCount=99999999999999999999\n").GetInt("Count", 3) == 3, "Overflow uses the fallback");
  Check(Settings::Parse("[MacMR]\nScroll0=-12\n").GetInt("Scroll0", 0) == -12, "Negative number");
}

void TestRoundTrip() {
  const macmr::test::ScratchDir scratch("macmr-settings");
  const auto file = scratch.Path() / "nested" / "settings.ini";
  Settings settings;
  settings.Set("File0", " /tmp/with = equals\\and\r\nbreaks.md ");
  settings.Set("Collapsed0", "intro\tusage\t");
  settings.SetInt("Count", 1);
  settings.Save(file);
  Check(std::filesystem::exists(file), "Folder created and file written");
  Check(!std::filesystem::exists(scratch.Path() / "nested" / "settings.ini.tmp"), "Temporary file renamed away");
  const auto loaded = Settings::Load(file);
  Check(loaded.Values() == settings.Values(), "Round trip");
  Check(ReadFile(file).find('\r') == std::string::npos, "One line per key");
  Check(Settings::Load(scratch.Path() / "none.ini").Empty(), "Missing file gives empty settings");

  settings.Set("File1", "x");
  settings.Set("File12", "y");
  settings.Set("FileDialogFolder", "keep");
  settings.EraseNumbered("File");
  Check(!settings.Has("File0") && !settings.Has("File12") && settings.Has("FileDialogFolder"), "Numbered keys erased");
}

void TestDefaults() {
  const macmr::test::ScratchDir scratch("macmr-defaults");
  const auto file = scratch.Path() / "MacMR" / "settings.ini";
  Check(CreateDefaultSettings(file), "Defaults written when missing");
  const auto settings = Settings::Load(file);
  Check(settings.GetInt("Count", -9) == 0 && settings.GetInt("Active", -9) == -1 &&
    settings.GetInt("SidebarWidth", 0) == 280 && settings.GetInt("TocVisible", 0) == 1 &&
    settings.Get("Theme") == "dark" && settings.GetInt("TextScale", 0) == 100, "Default values");
  Check(!CreateDefaultSettings(file), "Existing settings left alone");
  { std::ofstream(file, std::ios::trunc) << "; emptied by hand\n"; }
  Check(CreateDefaultSettings(file), "File without settings refilled");
  const auto view = ReadViewState(Settings());
  Check(view.sidebarWidth == 280 && view.tocVisible && view.theme == Theme::AyuDark && view.textScale == 100,
    "View defaults without a file");
}

void TestSessionKeys() {
  const macmr::test::ScratchDir scratch("macmr-session");
  std::vector<std::filesystem::path> files;
  for (int i = 0; i < 3; ++i) {
    files.push_back(scratch.Path() / ("doc" + std::to_string(i) + ".md"));
    std::ofstream(files.back()) << "# Doc\n";
  }
  TabModel model;
  for (const auto& file : files) model.Add(file);
  model.tabs[1].scroll = 812.6;
  model.tabs[1].collapsed = {u"intro", u"\u00e9t\u00e9"};
  model.Select(1);
  ViewState view;
  view.sidebarWidth = 333;
  view.tocVisible = false;
  view.theme = Theme::AyuLight;
  view.textScale = 140;
  model.tabs[1].hoverTranslate = true;
  Settings settings;
  settings.SetInt("HoverTranslate", 1);
  settings.SetInt("Scroll2", 5);
  settings.Set("File7", "stale");
  WriteSession(settings, model, view);
  WriteWindowFrame(settings, {40, 60, 1100, 760});
  Check(settings.GetInt("Count", 0) == 3 && settings.GetInt("Active", 0) == 1, "Count and active");
  Check(settings.Get("Theme") == "light" && settings.GetInt("TocVisible", 1) == 0, "View state");
  Check(!settings.Has("File7") && !settings.Has("Scroll2") && !settings.Has("HoverTranslate"),
    "Stale and older per-tab entries erased");
  const auto& history = settings.GetSection("History");
  Check(history.at("Count") == "3" && history.at("File0") == model.tabs[1].path.string(),
    "The selected document is the most recently used");
  Check(history.at("Scroll0") == "813" && history.at("Hover0") == "1" && history.at("Hover1") == "0",
    "Scroll rounded to whole points, hover per document");

  // Round trip through a file, then drop a file and restore.
  settings.Save(scratch.Path() / "settings.ini");
  std::filesystem::remove(files[0]);
  const auto loaded = Settings::Load(scratch.Path() / "settings.ini");
  TabModel restored;
  RestoreTabs(loaded, restored);
  Check(restored.tabs.size() == 2, "Missing file dropped");
  Check(restored.active == 0 && restored.tabs[0].path == model.tabs[1].path, "Active index follows the survivors");
  Check(restored.tabs[0].scroll == 813 && restored.tabs[0].collapsed == model.tabs[1].collapsed, "Scroll and folding");
  Check(restored.tabs[0].hoverTranslate && !restored.tabs[1].hoverTranslate, "Translate on Hover per document");
  Check(restored.history.size() == 3, "A missing file keeps its record");
  const auto restoredView = ReadViewState(loaded);
  Check(restoredView.sidebarWidth == 333 && !restoredView.tocVisible && restoredView.theme == Theme::AyuLight &&
    restoredView.textScale == 140, "View restored");

  // Settings of a version before [History] still restore their tabs.
  Settings old;
  old.SetInt("Count", 1);
  old.Set("File0", files[2].string());
  old.SetInt("Scroll0", 77);
  old.Set("Collapsed0", "a");
  TabModel migrated;
  RestoreTabs(old, migrated);
  Check(migrated.tabs.size() == 1 && migrated.tabs[0].scroll == 77 && migrated.tabs[0].collapsed.count(u"a") &&
    !migrated.tabs[0].hoverTranslate, "Older per-tab keys migrated");
  const auto frame = ReadWindowFrame(loaded);
  Check(frame && frame->left == 40 && frame->top == 60 && frame->width == 1100 && frame->height == 760, "Window frame");
  Check(!ReadWindowFrame(Settings()), "No frame without keys");

  Settings wide;
  wide.SetInt("SidebarWidth", 5000);
  Check(ReadViewState(wide).sidebarWidth == 600, "Sidebar width clamped");
  wide.SetInt("TextScale", 9999);
  Check(ReadViewState(wide).textScale == 250, "Text size clamped");
  wide.SetInt("TextScale", 134);
  Check(ReadViewState(wide).textScale == 130, "Text size snapped to a step");
  Check(ParseSlugs("a\t\tb\t\xff\t") == std::set<std::u16string>{u"a", u"b"}, "Empty and invalid slugs skipped");
}

} // namespace

int main() {
  try {
    TestParse();
    TestRoundTrip();
    TestDefaults();
    TestSessionKeys();
    std::cout << "PASS: settings parsing, escaping, round trip, defaults and session keys\n";
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << "\n";
    return 1;
  }
  return 0;
}
