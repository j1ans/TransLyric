#!/usr/bin/env python3
"""TransMusic sidecar daemon.

The injected dylib POSTs the parsed Apple Music TTML lines here; this process
decides the song language (JiBA logic), fetches a Chinese translation from
NetEase/QQ (163MusicLyrics logic), aligns it to the AM line boundaries, and
returns a {key: translation} map the dylib injects natively into the TTML.

Endpoint:  POST /translate   (JSON)  ->  JSON
Health:    GET  /health
"""
import json
import os
import sys
import time
import hashlib
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from difflib import SequenceMatcher

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdetect
import sources
import align

HOST = "127.0.0.1"
PORT = int(os.environ.get("TRANSMUSIC_PORT", "58471"))
SUPPORT = os.path.expanduser("~/Library/Application Support/TransMusic")
CACHE_DIR = os.path.join(SUPPORT, "cache")
LOG_PATH = os.path.join(SUPPORT, "transmusicd.log")
os.makedirs(CACHE_DIR, exist_ok=True)

_lock = threading.Lock()


def log(*a):
    msg = "[%s] %s" % (time.strftime("%H:%M:%S"), " ".join(str(x) for x in a))
    try:
        with open(LOG_PATH, "a") as f:
            f.write(msg + "\n")
    except Exception:
        pass
    print(msg, file=sys.stderr, flush=True)


def _norm(s):
    return "".join(c.lower() for c in (s or "") if c.isalnum())


def _name_sim(a, b):
    return SequenceMatcher(None, _norm(a), _norm(b)).ratio()


def _artist_overlap(am_artist, cand_artists):
    a = _norm(am_artist)
    if not a:
        return 0.5
    best = 0.0
    for c in cand_artists:
        best = max(best, SequenceMatcher(None, a, _norm(c)).ratio())
        if _norm(c) and (_norm(c) in a or a in _norm(c)):
            best = max(best, 0.9)
    return best


def pick_and_fetch(title, artist, duration):
    """Search NetEase then QQ; return (src_orig, src_trans, source_tag, cand)."""
    # ---- NetEase ----
    hits = sources.netease_search(title, artist)
    scored = []
    for h in hits:
        s = (_name_sim(title, h["name"]) * 0.6
             + _artist_overlap(artist, h["artists"]) * 0.4)
        if duration and h.get("duration"):
            if abs(h["duration"] - duration) <= 5:
                s += 0.1
        scored.append((s, h))
    scored.sort(key=lambda x: x[0], reverse=True)
    for s, h in scored[:4]:
        if s < 0.4:
            break
        lrc, tl = sources.netease_lyric(h["id"])
        if tl:
            return lrc, tl, "netease:%s" % h["id"], h
    # keep a translation-less netease hit as nothing; try QQ
    # ---- QQ ----
    try:
        qhits = sources.qq_search(title, artist)
    except Exception:
        qhits = []
    qscored = []
    for h in qhits:
        s = (_name_sim(title, h["name"]) * 0.6
             + _artist_overlap(artist, h["artists"]) * 0.4)
        qscored.append((s, h))
    qscored.sort(key=lambda x: x[0], reverse=True)
    for s, h in qscored[:4]:
        if s < 0.4:
            break
        lrc, tl = sources.qq_lyric(h["mid"])
        if tl:
            return lrc, tl, "qq:%s" % h["mid"], h
    return None, None, None, None


def cache_key(title, artist, nlines):
    return hashlib.sha1(("%s|%s|%d" % (title, artist, nlines)).encode("utf-8")).hexdigest()


def translate(payload):
    title = (payload.get("title") or "").strip()
    artist = (payload.get("artist") or "").strip()
    xml_lang = payload.get("xml_lang") or ""
    duration = payload.get("duration") or 0
    lines = payload.get("lines") or []
    force = bool(payload.get("force"))

    sample = " ".join(l.get("text", "") for l in lines[:12]) or title
    family = langdetect.detect_song_language(sample, xml_lang)
    region = langdetect.target_region_for(family)

    if not force and not langdetect.needs_translation(family):
        return {"skip": True, "reason": "family=%s no translation needed" % family,
                "family": family, "region": region}

    ck = cache_key(title, artist, len(lines))
    cpath = os.path.join(CACHE_DIR, ck + ".json")
    cached = None
    if os.path.exists(cpath):
        try:
            cached = json.load(open(cpath))
        except Exception:
            cached = None

    if cached and cached.get("src_orig") is not None:
        src_orig = [tuple(x) for x in cached["src_orig"]]
        src_trans = [tuple(x) for x in cached["src_trans"]]
        source = cached.get("source")
    else:
        src_orig, src_trans, source, cand = pick_and_fetch(title, artist, duration)
        if src_trans:
            try:
                json.dump({"src_orig": src_orig, "src_trans": src_trans, "source": source},
                          open(cpath, "w"), ensure_ascii=False)
            except Exception:
                pass

    if not src_trans:
        return {"skip": True, "reason": "no translated source found",
                "family": family, "region": region}

    # Drop source lines that are really title/artist credit headers leaking in
    # as "lyrics" (NetEase often puts artist/title at t=0).  Because the
    # original and translation share timestamps, we mark bad timestamps from
    # EITHER list and drop that timestamp from BOTH — otherwise a filtered
    # original re-pairs its stray translation onto a real line.
    tset = {_norm(title), _norm(artist)}
    tset.discard("")

    def _bad(text):
        return _norm(text) in tset or sources.is_metadata_line(text)

    bad_ts = set()
    for (t, s) in list(src_orig) + list(src_trans):
        if _bad(s):
            bad_ts.add(round(t, 2))
    if bad_ts:
        src_orig = [(t, s) for (t, s) in src_orig if round(t, 2) not in bad_ts]
        src_trans = [(t, s) for (t, s) in src_trans if round(t, 2) not in bad_ts]

    tmap = align.align(lines, src_orig, src_trans)

    # Debug dump: original AM line -> aligned translation, for eyeballing.
    try:
        dbgdir = os.path.join(SUPPORT, "debug")
        os.makedirs(dbgdir, exist_ok=True)
        safe = "".join(c for c in ("%s_%s" % (title, artist)) if c.isalnum() or c in " _-")[:80]
        with open(os.path.join(dbgdir, safe + ".txt"), "w") as f:
            f.write("family=%s source=%s matched=%d/%d\n\n" % (family, source, len(tmap), len(lines)))
            for l in lines:
                f.write("%-42s | %s\n" % (l.get("text", "")[:42], tmap.get(l["key"], "—")))
    except Exception:
        pass

    return {"skip": False, "family": family, "region": region,
            "source": source, "matched": len(tmap),
            "total": len(lines), "translations": tmap}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/health"):
            self._send(200, {"ok": True, "pid": os.getpid()})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self.path.startswith("/translate"):
            self._send(404, {"error": "not found"})
            return
        try:
            n = int(self.headers.get("Content-Length", 0))
            payload = json.loads(self.rfile.read(n) or b"{}")
        except Exception as e:
            self._send(400, {"error": "bad json: %s" % e})
            return
        t0 = time.time()
        try:
            res = translate(payload)
        except Exception as e:
            import traceback
            log("translate error:", traceback.format_exc())
            self._send(500, {"error": str(e)})
            return
        dt = (time.time() - t0) * 1000
        log("translate '%s / %s' family=%s skip=%s matched=%s/%s src=%s %.0fms" % (
            payload.get("title"), payload.get("artist"), res.get("family"),
            res.get("skip"), res.get("matched"), res.get("total"),
            res.get("source"), dt))
        self._send(200, res)


def main():
    log("TransMusic sidecar starting on %s:%d pid=%d" % (HOST, PORT, os.getpid()))
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    srv.serve_forever()


if __name__ == "__main__":
    main()
