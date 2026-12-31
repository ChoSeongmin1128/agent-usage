"""한국어로 적은 글마다 영어가 있는지 본다. Rust는 core/tests/english.rs가 본다. 실행: python3 -m unittest Scripts/test_translations.py"""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KOREAN = re.compile("[\uac00-\ud7a3]")
VALUE = re.compile(r"%(?:\d+\$)?(?:@|lld|llu|ld|d|lf|f)")
# 개발할 때만 쓰는 화면과 개발자만 보는 오류
UNSEEN = {"ScreenSamples.swift", "ScreenCaptures.swift", "Captures.cs", "Demo.cs", "PanelTimings.cs", "AppShell.Demo.cs"}


def texts(source, opening, closing):
    """글마다 앞뒤 자리와, 끼워 넣은 값을 {}로 바꾼 내용. 끼워 넣은 식 안의 글도 찾는다."""
    found = []

    def read(at, is_filled):
        """따옴표 바로 뒤에서 시작해 닫는 따옴표 다음 자리를 돌려준다."""
        start, parts = at - 1, [""]
        while source[at] != '"':
            if is_filled and source.startswith(opening, at) and not source.startswith("{{", at):
                at, depth = at + len(opening), 1
                while depth:
                    if source[at] == '"':
                        at = read(at + 1, opening != "{" or source[at - 1] == "$")
                        continue
                    depth += (source[at] == opening[-1]) - (source[at] == closing)
                    at += 1
                parts.append("")
            else:
                step = 2 if source[at] == "\\" else 1
                parts[-1] += source[at:at + step]
                at += step
        found.append((start, at + 1, "{}".join(parts)))
        return at + 1

    at = 0
    while at < len(source):
        if source.startswith("//", at):
            at = source.find("\n", at) % (len(source) + 1)
        elif source.startswith("'\"'", at):
            at += 3
        elif match := re.compile(r'#"|"""|@"').match(source, at):
            ending = {'#"': '"#', '"""': '"""', '@"': '"'}[match[0]]
            at = source.index(ending, match.end()) + len(ending)
        elif source[at] == '"':
            at = read(at + 1, opening != "{" or source[at - 1] == "$")
        else:
            at += 1
    return found


def korean_texts(folder, extension, opening, closing):
    for path in sorted((ROOT / folder).rglob("*" + extension)):
        if path.name in UNSEEN or {"Tests", "artifacts"} & set(path.parts):
            continue
        source = path.read_text(encoding="utf-8")
        found = sorted(texts(source, opening, closing))
        for start, end, text in found:
            if KOREAN.search(text):
                following = next((text for at, _, text in found if at >= end), "")
                yield path, source, start, end, text, following


class TranslationTests(unittest.TestCase):
    def test_every_mac_text_has_english(self):
        strings = json.loads((ROOT / "AgentUsage/Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        english = {key: entry["localizations"]["en"]["stringUnit"]["value"] for key, entry in strings.items() if KOREAN.search(key)}
        for key, text in english.items():
            self.assertFalse(KOREAN.search(text), key)
            self.assertEqual(strings[key]["localizations"]["ko"]["stringUnit"]["value"], re.sub(r"\(설정 화면\)$", "", key))
            self.assertCountEqual(VALUE.findall(key), VALUE.findall(re.sub(r"\d+\$", "", text)), key)
        known = {VALUE.sub("{}", key) for key in english}
        written = set()
        for path, source, start, _, text, _ in korean_texts("AgentUsage", ".swift", "\\(", ")"):
            if source[:start].endswith("fatalError("):
                continue
            text = text.replace("\\n", "\n").replace('\\"', '"')
            written.add(text)
            self.assertIn(text, known, path.name)
        self.assertEqual(known - written, set(), "쓰지 않는 번역")

    def test_every_windows_text_has_english(self):
        for path, source, start, end, text, following in korean_texts("windows", ".cs", "{", "}"):
            before = source[:start].removesuffix("$")
            self.assertTrue(before.endswith("Say(") and re.match(r',\s*\$?"', source[end:]), f"{path.name}: {text}")
            self.assertFalse(KOREAN.search(following), f"{path.name}: {following}")


if __name__ == "__main__":
    unittest.main()
