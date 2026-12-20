/************************************************************************
 *
 *  MacMR - Dictionary Unit Test
 *
 *  FILE:      tests/DictionaryTests.cpp
 *
 *  PURPOSE:   Checks the CC-CEDICT parsing and both lookups on a small
 *             dictionary: the longest Chinese word first, traditional
 *             text shown simplified, pinyin tone marks, English senses
 *             and inflections, word counts and verbs in the ranking, the
 *             word under a position and selection splitting. When the
 *             build downloaded CC-CEDICT, also loads the real dictionary
 *             (with its word counts) and checks common words.
 *
 *             Run by CTest as macmr_dictionarytests.
 *
 *  Update:    2026.12 Ported from WinMR's dictionary_test.cpp
 *
 ************************************************************************/

#include "core/Dictionary.h"
#include "TestSupport.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>

using namespace macmr::core;

namespace {

void Check(bool condition, const std::string& message) {
  macmr::test::Check(condition, message.c_str());
}

bool Lists(const Translation& result, std::u16string_view headword, size_t within) {
  for (size_t i = 0; i < result.words.size() && i < within; ++i) {
    if (result.words[i].headword == headword) return true;
  }
  return false;
}

const char* Sample =
  "\xEF\xBB\xBF# CC-CEDICT\n"
  "# comment lines are skipped\n"
  "中 中 [zhong1] /China/Chinese/surname Zhong/\n"
  "中國 中国 [Zhong1 guo2] /China/\n"
  "中國人 中国人 [Zhong1 guo2 ren2] /Chinese person/\n"
  "人 人 [ren2] /person/people/CL:個|个[ge4]/\n"
  "喫 吃 [chi1] /to eat/to consume/\n"
  "吃飯 吃饭 [chi1 fan4] /to have a meal/to eat/\n"
  "書 书 [shu1] /book/letter/\n"
  "女 女 [nu:3] /female/woman/\n"
  "綠 绿 [lu:4] /green/\n"
  "好 好 [hao3] /good/well/\n"
  "好 好 [hao4] /to be fond of/\n"
  "了 了 [le5] /(completed action marker)/\n"
  "樓 楼 [lou2] /house with more than one story/storied building/floor/\n"
  "跑 跑 [pao3] /to run/\n"
  "看 看 [kan4] /to see/to look at/to read/\n"
  "樣子 样子 [yang4 zi5] /appearance/look/\n"
  "模樣 模样 [mu2 yang4] /look/style/\n"
  "幸福 幸福 [xing4 fu2] /happiness/happy/blessed/\n"
  "broken line without brackets\n";

void CheckSample() {
  const Dictionary dictionary(Sample);
  Check(dictionary.Size() == 18, "wrong entry count " + std::to_string(dictionary.Size()));

  auto result = dictionary.Chinese(u"中国人很好");
  Check(result.chinese && result.length == 3 && result.query == u"中国人", "longest Chinese match");
  Check(result.words.size() == 3 && result.words[0].headword == u"中国人" && result.words[1].headword == u"中国" &&
    result.words[2].headword == u"中", "Chinese matches longest first");
  Check(result.words[1].pinyin == u"Zhōng guó", "pinyin of a name");
  Check(result.words[2].senses.size() == 3 && result.words[2].senses[0] == u"China", "senses");

  result = dictionary.Chinese(u"中國");
  Check(result.words.size() == 2 && result.length == 2 && result.words[0].headword == u"中国",
    "traditional text shown simplified");
  Check(dictionary.Chinese(u"人").words[0].senses[2] == u"CL:个[ge4]", "references shown simplified");
  Check(dictionary.Chinese(u"xyz").words.empty(), "no match");

  Check(PinyinMarks(u"nu:3 lu:4 hao3 le5 lou2 xue2 gui4 zhuang4") == u"nǚ lǜ hǎo le lóu xué guì zhuàng",
    "pinyin marks");
  Check(PinyinMarks(u"Ai4 er3 lan2 r5") == u"Ài ěr lán r", "pinyin case and neutral");

  result = dictionary.English(u"eat");
  Check(!result.words.empty() && result.words[0].headword == u"吃", "eat");
  Check(Lists(result, u"吃饭", 3), "eat inside a sense");
  Check(dictionary.English(u"eating").query == u"eat", "eating stem");
  Check(dictionary.English(u"Books").words[0].headword == u"书", "plural");
  Check(dictionary.English(u"running").words[0].headword == u"跑", "doubled consonant");
  Check(dictionary.English(u"happy").words[0].headword == u"幸福", "later sense");
  Check(dictionary.English(u"people").words[0].headword == u"人", "noun");
  Check(dictionary.English(u"zebra").words.empty(), "unknown English");
  Check(dictionary.English(u"ge4").words.empty(), "classifier note is no key");

  const std::u16string text = u"He said 中国人 are well-known.";
  auto target = WordAt(text, 9);
  Check(target.chinese && target.start == 9 && target.length == text.size() - 9, "Chinese target");
  target = WordAt(text, 4);
  Check(!target.chinese && target.start == 3 && target.length == 4, "English target");
  Check(WordAt(text, 2).length == 0, "space is no target");

  result = TranslateAt(dictionary, text, 1);
  Check(result.words.empty() && result.start == 0 && result.length == 2, "He has no translation");
  result = TranslateAt(dictionary, text, 8);
  Check(result.start == 8 && result.length == 3 && result.words[0].headword == u"中国人", "Chinese at a position");
  result = TranslateAt(dictionary, text, 17);
  Check(result.start == 16 && result.length == 4 && result.words[0].headword == u"好", "well inside well-known");

  result = TranslateText(dictionary, u"  中国人吃饭，中国人好  ");
  Check(result.chinese && result.start == 2 && result.words.size() == 3 && result.words[0].headword == u"中国人" &&
    result.words[1].headword == u"吃饭" && result.words[2].headword == u"好" && result.words[2].pinyin == u"hǎo" &&
    result.more == 1, "selection split once each, first reading only");
  result = TranslateText(dictionary, u"好");
  Check(result.words.size() == 2 && result.words[1].pinyin == u"hào", "one-word selection shows every reading");
  result = TranslateText(dictionary, u" Eat ");
  Check(!result.chinese && result.words[0].headword == u"吃", "English selection");
  // NSTextView ends paragraphs with line and paragraph separators too.
  result = TranslateText(dictionary, u"\u2028eat\u2029");
  Check(result.start == 1 && result.length == 3 && result.words[0].headword == u"吃", "separators trimmed");

  // Without counts the nouns win "look"; with them the common verb 看
  // ("to look at") does, and the best noun follows it.
  Dictionary counted(Sample);
  Check(counted.AddFrequencies("看 66641 v\n样子 5676 n\n模样 900 n\nnot-a-word x\n") == 3, "counted entries");
  result = counted.English(u"look");
  Check(result.words.size() == 3 && result.words[0].headword == u"看" && result.words[1].headword == u"样子",
    "counts and the verb first, then a noun");
  Check(dictionary.English(u"look").words[0].headword != u"看", "no counts, no common verb");

  bool threw = false;
  try { Dictionary empty("# nothing\n"); } catch (const std::runtime_error&) { threw = true; }
  Check(threw, "empty dictionary accepted");

  // Malformed UTF-8 is replaced, not fatal, and the rest of the line reads.
  const Dictionary broken("\xE4\xB8 \xE4\xB8\xAD [zhong1] /middle/\n\xFF\xFE x [x1] /odd/\n");
  Check(broken.Size() == 2 && broken.Chinese(u"中").words.at(0).senses.at(0) == u"middle", "malformed UTF-8");
}

// Load reads the file and the word counts beside it.
void CheckLoad() {
  const macmr::test::ScratchDir scratch("macmr-dictionary");
  const auto path = scratch.Path() / kDictionaryFileName;
  std::ofstream(path, std::ios::binary) << Sample;
  Check(Dictionary::Load(path)->English(u"look").words[0].headword != u"看", "loaded without counts");
  std::ofstream(scratch.Path() / kFrequencyFileName, std::ios::binary) << "看 66641 v\n样子 5676 n\n";
  Check(Dictionary::Load(path)->English(u"look").words[0].headword == u"看", "word counts loaded beside it");
  bool threw = false;
  try { Dictionary::Load(scratch.Path() / "missing.u8"); } catch (const std::runtime_error&) { threw = true; }
  Check(threw, "missing dictionary accepted");
}

#ifdef MACMR_CEDICT
std::string Ascii(std::u16string_view text) { return std::string(text.begin(), text.end()); }

void CheckReal() {
  const auto start = std::chrono::steady_clock::now();
  const auto dictionary = Dictionary::Load(MACMR_CEDICT);
  const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
  std::cout << "CC-CEDICT: " << dictionary->Size() << " entries loaded in " << ms << " ms\n";
  Check(dictionary->Size() > 100000, "real dictionary too small");

  auto result = dictionary->Chinese(u"中华人民共和国成立");
  Check(result.query == u"中华人民共和国", "longest real Chinese word");
  Check(Lists(dictionary->Chinese(u"中国"), u"中国", 1), "中国");
  const struct { const char16_t* english; const char16_t* chinese; size_t within; } words[] = {
    {u"eat", u"吃", 3}, {u"book", u"书", 3}, {u"water", u"水", 3}, {u"computer", u"电脑", 3},
    {u"love", u"爱", 3}, {u"China", u"中国", 3}, {u"eating", u"吃", 3}, {u"books", u"书籍", 4},
  };
  for (const auto& word : words) {
    Check(Lists(dictionary->English(word.english), word.chinese, word.within), "real English lookup " + Ascii(word.english));
  }
  if (std::filesystem::exists(std::filesystem::path(MACMR_CEDICT).parent_path() / kFrequencyFileName)) {
    const struct { const char16_t* english; const char16_t* chinese; } counted[] = {
      {u"look", u"看"}, {u"see", u"看"}, {u"eat", u"吃"}, {u"write", u"写"}, {u"play", u"玩"}, {u"time", u"时间"},
      {u"happy", u"高兴"}, {u"read", u"看"}, {u"people", u"人"},
    };
    for (const auto& word : counted) {
      Check(dictionary->English(word.english).words.at(0).headword == word.chinese,
        "counted English lookup " + Ascii(word.english));
    }
    Check(Lists(dictionary->English(u"look"), u"模样", 2), "a noun for look follows the verb");
  }
}
#endif

} // namespace

int main() {
  try {
    CheckSample();
    CheckLoad();
#ifdef MACMR_CEDICT
    CheckReal();
#endif
    std::cout << "PASS: dictionary parsing and lookups\n";
  } catch (const std::exception& error) {
    std::cerr << "FAIL: " << error.what() << "\n";
    return 1;
  }
  return 0;
}
