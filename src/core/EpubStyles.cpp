/************************************************************************
 *
 *  MacMR - EPUB Books
 *
 *  FILE:      core/EpubStyles.cpp
 *
 *  PURPOSE:   The little of a book's CSS MacMR applies: font-family of
 *             simple rules and style attributes, @font-face local() names,
 *             and the installed font each resolves to through the
 *             caller's FontCheck. Port of WinMR src/epub.cpp.
 *
 *  Update:    2026.12 Created for MacMR, port of WinMR
 *
 ************************************************************************/

#include "core/EpubInternal.h"
#include "core/MdDocument.h"
#include "core/PlainText.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>

namespace macmr::core::epub {

void Styles::AddSheet(std::string_view css) {
  std::string text;
  for (size_t i = 0; i < css.size(); ++i) {       // without comments
    if (css.substr(i, 2) == "/*") {
      const auto end = css.find("*/", i + 2);
      if (end == std::string_view::npos) break;
      i = end + 1;
      continue;
    }
    text += css[i];
  }
  size_t at = 0;
  while (at < text.size()) {
    while (at < text.size() && (Space(text[at]) || text[at] == ';' || text[at] == '}')) ++at;
    if (at >= text.size()) break;
    const auto open = text.find_first_of(text[at] == '@' ? "{;" : "{", at);
    if (open == std::string::npos) break;
    const auto prelude = Trim(std::string_view(text).substr(at, open - at));
    if (text[open] == ';') {      // @import, @charset
      at = open + 1;
      continue;
    }
    const auto close = BlockEnd(text, open);
    const auto body = std::string_view(text).substr(open + 1, close - open - 1);
    at = close + 1;
    if (StartsWith(prelude, '@')) {
      if (Lower(prelude) == "@font-face") FontFace(body);
      continue;                   // @media, @page and the like
    }
    Rule(prelude, body);
  }
}

std::string Styles::Family(const std::string& tag, const std::string& classes, const std::string& style) const {
  std::vector<std::string> names;
  for (size_t at = 0; at < classes.size();) {
    while (at < classes.size() && Space(classes[at])) ++at;
    const auto start = at;
    while (at < classes.size() && !Space(classes[at])) ++at;
    if (at > start) names.push_back(Lower(std::string_view(classes).substr(start, at - start)));
  }
  if (!style.empty()) {
    if (auto family = Declared(style); !family.empty()) return family;
  }
  std::string family;
  int best = -1;
  for (const auto& rule : rules) {
    if (rule.specificity < best || (!rule.tag.empty() && rule.tag != tag)) continue;
    if (!std::all_of(rule.classes.begin(), rule.classes.end(), [&](const std::string& name) {
      return std::find(names.begin(), names.end(), name) != names.end();
    })) continue;
    family = rule.family;     // a later rule of the same specificity wins
    best = rule.specificity;
  }
  return family;
}

Styles::Styles(const FontCheck& check) : installed(check) {}

std::u16string Styles::Resolve(const std::string& family) const {
  for (const auto& name : List(family)) {
    const auto lower = Lower(name);
    if (lower == "serif" || lower == "sans-serif" || lower == "cursive" || lower == "fantasy" ||
      lower == "system-ui" || lower == "inherit" || lower == "initial")
      return {};
    if (lower == "monospace") return u"Menlo";
    if (const auto face = faces.find(lower); face != faces.end()) {
      for (const auto& local : face->second) {
        if (auto installed = Installed(local); !installed.empty()) return installed;
      }
      continue;
    }
    if (auto installed = Installed(name); !installed.empty()) return installed;
  }
  return {};
}

std::string_view Styles::Trim(std::string_view text) {
  while (!text.empty() && Space(text.front())) text.remove_prefix(1);
  while (!text.empty() && Space(text.back())) text.remove_suffix(1);
  return text;
}

std::string Styles::Unquote(std::string_view text) {
  text = Trim(text);
  if (text.size() >= 2 && (text.front() == '"' || text.front() == '\'') && text.back() == text.front())
    text = text.substr(1, text.size() - 2);
  return std::string(Trim(text));
}

size_t Styles::BlockEnd(const std::string& text, size_t open) {
  int depth = 0;
  char quote = 0;
  for (size_t i = open; i < text.size(); ++i) {
    const char ch = text[i];
    if (quote) {
      if (ch == quote) quote = 0;
    } else if (ch == '"' || ch == '\'') quote = ch;
    else if (ch == '{') ++depth;
    else if (ch == '}' && --depth == 0) return i;
  }
  return text.size();
}

std::vector<std::string> Styles::Split(std::string_view text, char separator) {
  std::vector<std::string> parts(1);
  char quote = 0;
  int depth = 0;
  for (const char ch : text) {
    if (quote) {
      if (ch == quote) quote = 0;
    } else if (ch == '"' || ch == '\'') quote = ch;
    else if (ch == '(') ++depth;
    else if (ch == ')') --depth;
    else if (ch == separator && depth <= 0) {
      parts.emplace_back();
      continue;
    }
    parts.back() += ch;
  }
  return parts;
}

std::vector<std::string> Styles::List(const std::string& family) {
  std::vector<std::string> names;
  for (const auto& part : Split(family, ',')) {
    if (auto name = Unquote(part); !name.empty()) names.push_back(std::move(name));
  }
  return names;
}

std::string Styles::Declared(std::string_view body) {
  std::string family;
  for (const auto& declaration : Split(body, ';')) {
    const auto colon = declaration.find(':');
    if (colon == std::string::npos) continue;
    const auto property = Lower(Trim(std::string_view(declaration).substr(0, colon)));
    auto value = std::string(Trim(std::string_view(declaration).substr(colon + 1)));
    if (const auto important = Lower(value).find("!important"); important != std::string::npos)
      value = std::string(Trim(std::string_view(value).substr(0, important)));
    if (property == "font-family") family = value;
    else if (property == "font") {
      for (size_t at = 0; at < value.size();) {
        while (at < value.size() && Space(value[at])) ++at;
        const auto start = at;
        while (at < value.size() && !Space(value[at])) ++at;
        if (at > start && (isdigit(static_cast<unsigned char>(value[start])) || value[start] == '.')) {
          family = std::string(Trim(std::string_view(value).substr(at)));
          break;
        }
      }
    }
  }
  return family;
}

void Styles::Rule(std::string_view selectors, std::string_view body) {
  auto family = Declared(body);
  if (family.empty()) return;
  for (const auto& part : Split(selectors, ',')) {
    const auto selector = Lower(Trim(part));
    // Only a tag, classes, or both: descendants, ids and states are beyond this.
    if (selector.empty() || selector.find_first_of(" \t\r\n>+~:[]*#()|\\\"'") != std::string::npos) continue;
    Selector rule{{}, {}, 0, family};
    const auto dot = selector.find('.');
    rule.tag = selector.substr(0, dot);
    bool valid = true;
    for (size_t at = dot; at != std::string::npos;) {
      const auto next = selector.find('.', at + 1);
      auto name = selector.substr(at + 1, next == std::string::npos ? std::string::npos : next - at - 1);
      valid = valid && !name.empty();
      rule.classes.push_back(std::move(name));
      at = next;
    }
    if (!valid) continue;
    rule.specificity = static_cast<int>(rule.classes.size()) * 10 + (rule.tag.empty() ? 0 : 1);
    rules.push_back(std::move(rule));
  }
}

void Styles::FontFace(std::string_view body) {
  std::string family;
  std::vector<std::string> locals;
  for (const auto& declaration : Split(body, ';')) {
    const auto colon = declaration.find(':');
    if (colon == std::string::npos) continue;
    const auto property = Lower(Trim(std::string_view(declaration).substr(0, colon)));
    const auto value = std::string_view(declaration).substr(colon + 1);
    if (property == "font-family") family = Lower(Unquote(value));
    else if (property == "src") {
      for (const auto& source : Split(value, ',')) {
        const auto item = Trim(source);
        if (item.size() > 7 && Lower(item.substr(0, 6)) == "local(" && item.back() == ')')
          locals.push_back(Unquote(item.substr(6, item.size() - 7)));
      }
    }
  }
  if (!family.empty()) faces[family] = std::move(locals);
}

std::u16string Styles::Installed(const std::string& name) const {
  if (!installed) return {};
  static const std::map<std::u16string, std::vector<std::u16string>> aliases = {
    {u"宋体", {u"simsun", u"songti sc", u"stsong"}}, {u"新宋体", {u"nsimsun", u"songti sc", u"stsong"}},
    {u"楷体", {u"kaiti", u"kaiti sc", u"stkaiti"}}, {u"楷体_gb2312", {u"kaiti", u"kaiti sc", u"stkaiti"}},
    {u"仿宋", {u"fangsong", u"stfangsong"}}, {u"仿宋_gb2312", {u"fangsong", u"stfangsong"}},
    {u"黑体", {u"simhei", u"heiti sc", u"stheiti"}}, {u"微软雅黑", {u"microsoft yahei", u"pingfang sc"}},
    {u"等线", {u"dengxian", u"pingfang sc"}}, {u"幼圆", {u"youyuan", u"yuanti sc"}}, {u"隶书", {u"lisu", u"libian sc"}},
    {u"华文楷体", {u"stkaiti", u"kaiti sc"}}, {u"华文仿宋", {u"stfangsong"}}, {u"华文宋体", {u"stsong", u"songti sc"}},
    {u"华文中宋", {u"stzhongsong", u"songti sc"}}, {u"华文细黑", {u"stxihei", u"stheiti"}},
    {u"华文行楷", {u"stxingkai", u"xingkai sc"}}, {u"明体", {u"mingliu", u"lisong pro", u"songti tc"}},
    {u"细明体", {u"mingliu", u"lisong pro", u"songti tc"}}, {u"新细明体", {u"pmingliu", u"lisong pro", u"songti tc"}},
    {u"標楷體", {u"dfkai-sb", u"biaukaitc", u"kaiti tc"}}, {u"微軟正黑體", {u"microsoft jhenghei", u"pingfang tc"}},
    {u"simsun", {u"songti sc", u"stsong"}}, {u"nsimsun", {u"songti sc", u"stsong"}},
    {u"kaiti", {u"kaiti sc", u"stkaiti"}}, {u"kaiti_gb2312", {u"kaiti sc", u"stkaiti"}},
    {u"fangsong", {u"stfangsong"}}, {u"fangsong_gb2312", {u"stfangsong"}}, {u"simhei", {u"heiti sc", u"stheiti"}},
    {u"microsoft yahei", {u"pingfang sc"}}, {u"dengxian", {u"pingfang sc"}}, {u"youyuan", {u"yuanti sc"}},
    {u"lisu", {u"libian sc"}}, {u"stzhongsong", {u"songti sc"}}, {u"stxihei", {u"stheiti"}},
    {u"stxingkai", {u"xingkai sc"}}, {u"mingliu", {u"lisong pro", u"songti tc"}},
    {u"pmingliu", {u"lisong pro", u"songti tc"}}, {u"dfkai-sb", {u"biaukaitc", u"kaiti tc"}},
    {u"microsoft jhenghei", {u"pingfang tc"}}, {u"consolas", {u"menlo"}}};
  std::u16string key;
  try {
    key = FromUtf8(name);
  } catch (const std::exception&) {
    return {};
  }
  if (auto found = installed(key); !found.empty()) return found;
  for (auto& ch : key) {
    if (ch >= u'A' && ch <= u'Z') ch = static_cast<char16_t>(ch - u'A' + u'a');
  }
  if (const auto alias = aliases.find(key); alias != aliases.end()) {
    for (const auto& candidate : alias->second) {
      if (auto found = installed(candidate); !found.empty()) return found;
    }
  }
  return {};
}

} // namespace macmr::core::epub
