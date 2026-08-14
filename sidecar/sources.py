#!/usr/bin/env python3
"""Lyric sources for TransMusic.

Ports the essential fetch logic of 163MusicLyrics: search a song on NetEase
(and QQ Music as fallback), pull the timestamped original (``lrc``) and the
Chinese translation (``tlyric``).  Both share the same timestamps, which the
aligner exploits.
"""
import json
import re
import time
import urllib.parse
import urllib.request

_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"

_TS_RE = re.compile(r"\[(\d+):(\d+)(?:[.:](\d+))?\]")

# Credit / metadata lines that some sources embed as timestamped "lyrics".
_META_RE = re.compile(
    r"^\s*(作词|作詞|作曲|编曲|編曲|制作|製作|监制|監製|出品|发行|發行|录音|錄音|混音|"
    r"母带|母帶|吉他|贝斯|貝斯|鼓|键盘|鍵盤|和声|和聲|录音室|studio|"
    r"lyricist|composer|arranger|producer|mixing|mastered|mixed|written|"
    r"作\s*词|作\s*曲|词|詞|曲|编|編|OP|ED|SP)\s*[:：]",
    re.IGNORECASE)


def is_metadata_line(text):
    return bool(text and _META_RE.match(text.strip()))


def strip_metadata(lines):
    return [(t, s) for (t, s) in lines if not is_metadata_line(s)]


def _http_get(url, referer=None, timeout=12):
    req = urllib.request.Request(url)
    req.add_header("User-Agent", _UA)
    if referer:
        req.add_header("Referer", referer)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def parse_lrc(text):
    """Parse an LRC string into [(seconds, text)], sorted, blanks dropped."""
    out = []
    if not text:
        return out
    for line in text.splitlines():
        stamps = list(_TS_RE.finditer(line))
        if not stamps:
            continue
        body = _TS_RE.sub("", line).strip()
        if not body:
            continue
        for m in stamps:
            mm = int(m.group(1)); ss = int(m.group(2))
            frac = m.group(3) or "0"
            ms = int((frac + "000")[:3])
            t = mm * 60 + ss + ms / 1000.0
            out.append((t, body))
    out.sort(key=lambda x: x[0])
    return out


# ---------------------------------------------------------------- NetEase ---

def netease_search(title, artist, limit=8):
    q = f"{title} {artist}".strip()
    url = "https://music.163.com/api/search/get?" + urllib.parse.urlencode(
        {"s": q, "type": 1, "limit": limit, "offset": 0})
    try:
        data = json.loads(_http_get(url, referer="https://music.163.com"))
    except Exception as e:
        return []
    songs = (data.get("result") or {}).get("songs") or []
    res = []
    for s in songs:
        res.append({
            "id": s.get("id"),
            "name": s.get("name") or "",
            "artists": [a.get("name", "") for a in (s.get("artists") or [])],
            "duration": (s.get("duration") or 0) / 1000.0,
        })
    return res


def netease_lyric(song_id):
    url = f"https://music.163.com/api/song/lyric?id={song_id}&lv=1&tv=1&kv=1"
    try:
        data = json.loads(_http_get(url, referer="https://music.163.com"))
    except Exception:
        return None, None
    lrc = ((data.get("lrc") or {}).get("lyric")) or ""
    tlyric = ((data.get("tlyric") or {}).get("lyric")) or ""
    return strip_metadata(parse_lrc(lrc)), strip_metadata(parse_lrc(tlyric))


# -------------------------------------------------------------------- QQ ----

def qq_search(title, artist, limit=8):
    q = f"{title} {artist}".strip()
    url = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?" + urllib.parse.urlencode(
        {"w": q, "n": limit, "p": 1, "format": "json", "cr": 1, "new_json": 1})
    try:
        data = json.loads(_http_get(url, referer="https://y.qq.com"))
    except Exception:
        return []
    songs = (((data.get("data") or {}).get("song") or {}).get("list")) or []
    res = []
    for s in songs:
        singers = s.get("singer") or []
        res.append({
            "mid": s.get("mid") or s.get("songmid"),
            "name": s.get("title") or s.get("name") or "",
            "artists": [x.get("name", "") for x in singers],
            "duration": s.get("interval", 0),
        })
    return res


def qq_lyric(song_mid):
    url = ("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?"
           + urllib.parse.urlencode({"songmid": song_mid, "format": "json",
                                     "nobase64": 1, "g_tk": 5381}))
    try:
        raw = _http_get(url, referer="https://y.qq.com").decode("utf-8", "ignore")
        # response is JSON, sometimes wrapped; strip callback if present
        raw = raw[raw.find("{"): raw.rfind("}") + 1]
        data = json.loads(raw)
    except Exception:
        return None, None
    lrc = strip_metadata(parse_lrc(data.get("lyric") or ""))
    tlyric = strip_metadata(parse_lrc(data.get("trans") or ""))
    return lrc, tlyric


if __name__ == "__main__":
    import sys
    title = sys.argv[1] if len(sys.argv) > 1 else "Yellow"
    artist = sys.argv[2] if len(sys.argv) > 2 else "Coldplay"
    hits = netease_search(title, artist)
    print("netease hits:", [(h["id"], h["name"], h["artists"]) for h in hits[:5]])
    if hits:
        lrc, tl = netease_lyric(hits[0]["id"])
        print(f"lrc lines={len(lrc)} tlyric lines={len(tl)}")
        for t, s in (tl or [])[:4]:
            print(f"  [{t:6.2f}] {s}")
