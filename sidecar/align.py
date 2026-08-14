#!/usr/bin/env python3
"""Align Apple Music TTML lines to an external source's translated lines.

The hard case the user called out: Apple Music may render as one line what
QQ/NetEase split into two (and vice-versa), and choruses repeat identical
lines.  NetEase's original ``lrc`` and its ``tlyric`` share timestamps, so we:

  1. Pair each source translation line with its original text (by timestamp).
  2. Run a *time-aware* sequence DP between AM's ORIGINAL lines and the source's
     ORIGINAL lines.  Text similarity drives the match; a time-consistency term
     (using a globally-estimated offset) keeps repeated chorus lines from being
     matched to the wrong occurrence.  The DP allows 1:1, 1:2, 2:1 and skips.
  3. Carry each source line's translation onto the AM line(s) it aligned to.
"""
import re
from difflib import SequenceMatcher

_PUNCT_RE = re.compile(r"[\s　,.!?;:'\"()\[\]{}、。！？；：，「」『』（）ー~\-—…·・]+")


def _norm(s):
    return _PUNCT_RE.sub("", (s or "").lower())


def _sim(a, b):
    a, b = _norm(a), _norm(b)
    if not a and not b:
        return 1.0
    if not a or not b:
        return 0.0
    return SequenceMatcher(None, a, b).ratio()


def pair_source(orig_lines, trans_lines, tol=0.35):
    """Join source original lines with their translation by nearest timestamp.

    Returns [(ts, original_text, translation_or_None)] over the original set.
    """
    paired = []
    tsort = sorted(trans_lines, key=lambda x: x[0])
    for ts, otext in orig_lines:
        best, best_d = None, 1e9
        for tt, ttext in tsort:
            d = abs(tt - ts)
            if d < best_d:
                best_d, best = d, ttext
        paired.append((ts, otext, best if best_d <= tol else None))
    return paired


def _anchor_offset(am, src):
    """median(am.begin - src.ts) over confident (>=0.6) text matches."""
    anchors = []
    for (ts, o, t) in src:
        best_s, best_begin = 0.0, None
        for ln in am:
            sc = _sim(ln["text"], o)
            if sc > best_s:
                best_s, best_begin = sc, ln["begin"]
        if best_s >= 0.6 and best_begin is not None:
            anchors.append(best_begin - ts)
    if not anchors:
        return None
    anchors.sort()
    return anchors[len(anchors) // 2]


def _time_pen(dt):
    """No penalty within 2.5s; grows beyond, capped."""
    a = abs(dt)
    if a <= 2.5:
        return 0.0
    return min(0.7, (a - 2.5) * 0.18)


def align(am_lines, src_orig, src_trans):
    """Return {am_key: translation_text} for AM lines that got a translation.

    am_lines: [{"key","begin","end","text"}] in document order.
    src_orig / src_trans: [(ts, text)] from the source (lrc / tlyric).
    """
    if not am_lines or not src_trans:
        return {}

    paired = pair_source(src_orig, src_trans)
    src = [(ts, o, t) for (ts, o, t) in paired if t]
    if not src:
        return {}
    src.sort(key=lambda x: x[0])
    am = sorted(am_lines, key=lambda x: x["begin"])

    have_times = any(ln["begin"] > 0 for ln in am) and any(s[0] > 0 for s in src)
    off = _anchor_offset(am, src) if have_times else None
    if off is None:
        off = (am[0]["begin"] - src[0][0]) if have_times else 0.0
    use_time = have_times

    # Drop source lines that fall well outside the AM lyric time span once the
    # global offset is applied — these are intro/outro credit lines (artist,
    # title, 作词…) that Apple Music does not display.
    if use_time:
        first = am[0]["begin"]
        last = max((ln["end"] if ln["end"] > ln["begin"] else ln["begin"]) for ln in am)
        src = [s for s in src if (first - 4.0) <= (s[0] + off) <= (last + 4.0)]
        if not src:
            return {}

    n, m = len(am), len(src)
    NEG = -1e9
    GAP = 0.75  # cost of skipping a line on either side

    # A near-zero-similarity match must score BELOW skipping both lines
    # (2*GAP), so junk/credit lines are dropped rather than force-matched.
    def mscore(sim, dt=None):
        s = 2.5 * sim - 1.55
        if use_time and dt is not None:
            s -= _time_pen(dt)
        return s

    dp = [[NEG] * (m + 1) for _ in range(n + 1)]
    bk = [[None] * (m + 1) for _ in range(n + 1)]
    dp[0][0] = 0.0
    for i in range(n + 1):
        for j in range(m + 1):
            if dp[i][j] == NEG:
                continue
            base = dp[i][j]
            if i < n and base - GAP > dp[i + 1][j]:
                dp[i + 1][j] = base - GAP
                bk[i + 1][j] = (i, j, "skipAM", [])
            if j < m and base - GAP > dp[i][j + 1]:
                dp[i][j + 1] = base - GAP
                bk[i][j + 1] = (i, j, "skipSRC", [])
            if i < n and j < m:
                dt = am[i]["begin"] - (src[j][0] + off)
                sc = base + mscore(_sim(am[i]["text"], src[j][1]), dt)
                if sc > dp[i + 1][j + 1]:
                    dp[i + 1][j + 1] = sc
                    bk[i + 1][j + 1] = (i, j, "1:1", [j])
            # 1 AM : 2 source
            if i < n and j + 1 < m:
                dt = am[i]["begin"] - (src[j][0] + off)
                merged = src[j][1] + src[j + 1][1]
                sc = base + mscore(_sim(am[i]["text"], merged), dt) + 0.05
                if sc > dp[i + 1][j + 2]:
                    dp[i + 1][j + 2] = sc
                    bk[i + 1][j + 2] = (i, j, "1:2", [j, j + 1])
            # 2 AM : 1 source
            if i + 1 < n and j < m:
                dt = am[i]["begin"] - (src[j][0] + off)
                merged = am[i]["text"] + am[i + 1]["text"]
                sc = base + mscore(_sim(merged, src[j][1]), dt) + 0.05
                if sc > dp[i + 2][j + 1]:
                    dp[i + 2][j + 1] = sc
                    bk[i + 2][j + 1] = (i, j, "2:1", [j])

    best_ij, best_sc = (0, 0), NEG
    for i in range(n + 1):
        for j in range(m + 1):
            if dp[i][j] > best_sc:
                best_sc, best_ij = dp[i][j], (i, j)

    assign = {}
    i, j = best_ij
    while (i, j) != (0, 0):
        step = bk[i][j]
        if step is None:
            break
        pi, pj, op, srcidx = step
        if op in ("1:1", "1:2"):
            assign[pi] = srcidx
        elif op == "2:1":
            assign[pi] = srcidx
            assign[pi + 1] = srcidx
        i, j = pi, pj

    out = {}
    for ai, sidx in assign.items():
        trans = "".join(src[s][2] for s in sidx if src[s][2])
        if trans:
            out[am[ai]["key"]] = trans
    return out


if __name__ == "__main__":
    am = [
        {"key": "L1", "begin": 33.3, "end": 40.0, "text": "Look at the stars look how they shine for you"},
        {"key": "L2", "begin": 42.0, "end": 47.0, "text": "And everything you do"},
    ]
    src_orig = [(33.7, "Look at the stars"), (36.7, "Look how they shine for you"), (42.0, "And everything you do")]
    src_trans = [(33.7, "抬头仰望繁星"), (36.7, "看它们为你闪耀"), (42.0, "你所做的一切")]
    print(align(am, src_orig, src_trans))
