#!/usr/bin/env python3
"""Language / script detection for TransMusic.

Regex definitions and the Japanese/CJK heuristics are ported from JiBA's
jibam.py (the same logic the user relies on for region detection).  Kept
dependency-free so the sidecar starts with the system python3.
"""
import re

JAPANESE_RE = re.compile(r"[　-ヿ㐀-䶿一-鿿豈-﫿ｦ-ﾝ]")
KANJI_RE = re.compile(r"[㐀-䶿一-鿿豈-﫿]")
HIRAGANA_RE = re.compile(r"[぀-ゟ]")
KATAKANA_RE = re.compile(r"[゠-ヿｦ-ﾝ]")
JAPANESE_UNIQUE_RE = re.compile(r"[々〆〤ゝゞゟ]")
HANGUL_RE = re.compile(r"[ᄀ-ᇿ㄰-㆏가-힯]")
THAI_RE = re.compile(r"[฀-๿]")
LATIN_RE = re.compile(r"[A-Za-z]")

# Distinctive simplified/traditional characters (subset from jibam) to tell
# zh-Hans from zh-Hant when only Han characters are present.
SIMPLIFIED_ONLY = set("汉龙马门国台后发里东当兰云书爱广学万车这号块气风鱼鸟电画术听岁灯线边请钟谁阳乡圣诞儿杰伦伟乐红颜说头诗为")
TRADITIONAL_ONLY = set("漢龍馬門國臺後發裡東當蘭雲書愛廣學萬車這號塊氣風魚鳥電畫術聽歲燈線邊請鐘誰陽鄉聖誕兒傑倫偉樂紅顏說頭詩為")


def has_kanji(t): return bool(t and KANJI_RE.search(t))
def has_hiragana(t): return bool(t and HIRAGANA_RE.search(t))
def has_katakana(t): return bool(t and KATAKANA_RE.search(t))
def has_kana(t): return has_hiragana(t) or has_katakana(t)
def has_japanese_unique(t): return bool(t and JAPANESE_UNIQUE_RE.search(t))
def has_hangul(t): return bool(t and HANGUL_RE.search(t))
def has_thai(t): return bool(t and THAI_RE.search(t))
def has_han(t): return bool(t and KANJI_RE.search(t))
def count_han(t): return len(KANJI_RE.findall(t)) if t else 0
def count_latin(t): return len(LATIN_RE.findall(t)) if t else 0


def detect_zh_script(text):
    if not text:
        return None
    simp = sum(1 for c in text if c in SIMPLIFIED_ONLY)
    trad = sum(1 for c in text if c in TRADITIONAL_ONLY)
    if simp and not trad:
        return "hans"
    if trad and not simp:
        return "hant"
    return None


def detect_song_language(text, xml_lang=None):
    """Return a coarse language family for a block of lyric text.

    One of: 'ja', 'ko', 'zh-hans', 'zh-hant', 'zh', 'en', 'other'.
    xml_lang (from the TTML <tt xml:lang>) is used as a strong prior.
    """
    text = text or ""
    xl = (xml_lang or "").lower()

    # Strong prior from the catalog's declared language.
    if xl.startswith("ja"):
        return "ja"
    if xl.startswith("ko"):
        return "ko"

    kana = has_kana(text)
    unique = has_japanese_unique(text)
    hangul = has_hangul(text)
    han = has_han(text)
    latin = count_latin(text)
    total_cjk = count_han(text) + len(KANJI_RE.findall(text))

    # Kana anywhere is a near-certain Japanese signal.
    if kana or unique:
        return "ja"
    if hangul:
        return "ko"
    if han:
        if xl.startswith("zh-hant") or xl.startswith("zh-hk") or xl.startswith("zh-tw"):
            return "zh-hant"
        if xl.startswith("zh"):
            return "zh-hans"
        script = detect_zh_script(text)
        if script == "hant":
            return "zh-hant"
        if script == "hans":
            return "zh-hans"
        return "zh"
    if latin:
        return "en"
    return "other"


# The user is a native Chinese reader whose main use case is JAPANESE songs.
# So we translate everything to Chinese EXCEPT songs that are already Chinese
# (translating Chinese -> Chinese is pointless).
def needs_translation(family):
    return family not in ("zh-hans", "zh-hant", "zh")


def target_region_for(family):
    """JiBA-style storefront hint: where the ORIGINAL catalog lives best."""
    return {
        "ja": "jp",
        "ko": "kr",
        "zh-hans": "cn", "zh": "cn",
        "zh-hant": "tw",
        "en": "us",
    }.get(family, "us")


if __name__ == "__main__":
    import sys
    samples = {
        "jp": "本当に大切なもの以外 全て捨ててしまえたら",
        "en": "Look at the stars, look how they shine for you",
        "zh": "我曾经跨过山和大海",
        "ko": "그대와 나 사랑은 영원히",
    }
    for k, v in samples.items():
        print(k, "->", detect_song_language(v), "needs_tr=", needs_translation(detect_song_language(v)))
