# TransMusic

![效果图](docs/screenshot.png)

给 macOS **Apple Music** 加中文翻译歌词的注入插件。灵感/思路来自 iOS 越狱插件
[TransLyric](https://github.com/j1ans/TransLyric)（hook TTML）、歌词源逻辑参考
[163MusicLyrics](https://github.com/jitwxs/163MusicLyrics)、语言/地区判定逻辑参考 JiBA。

保留 Apple Music 原有的**逐字/逐行歌词**，只在每行下方**原生**叠加一行中文翻译
（用 Apple 自己的 `<translations>` TTML 标记，自动渲染，无需任何开关）。

## 工作原理

```
Apple Music ──(原始 TTML)──▶  transmusic.dylib  ──HTTP──▶  transmusicd.py (sidecar)
   ▲                          (注入 MSVLyricsTTMLParser        │  ① 语言检测(JiBA 逻辑)
   │                           -initWithTTMLData:)              │  ② 抓网易云/QQ 译文
   └──────(带 <translations> 的 TTML)◀── 注入 ◀──────────────┘  ③ 时间轴对齐(1↔2 分合)
```

- **dylib**（`src/hook.mm`）：hook `-[MSVLyricsTTMLParser initWithTTMLData:]`，解析行、
  取 now-playing 曲名/艺人（MediaRemote），请求 sidecar，把返回的译文用 `itunes:key` +
  `<translations>` 注入回 TTML。原文（含逐字 `<span>`）原样保留。
- **sidecar**（`sidecar/*.py`）：
  - `langdetect.py` 语言判定：中文歌跳过（译文目标就是中文），日/英/韩等翻译成中文。
  - `sources.py` 从网易云（QQ 兜底）抓 `lrc` 原文 + `tlyric` 译文（共享时间轴）。
  - `align.py` 时间感知 DP 对齐：文本相似度为主，时间一致性约束（防副歌重复行错位），
    支持 AM 一行↔源两行的双向分合，自动剔除 intro/outro 版权行。

若 catalog TTML **本身已带翻译**，直接跳过不覆盖。

## 前置条件（本机已满足）

- SIP 关闭：`csrutil disable`
- `nvram boot-args="amfi_get_out_of_my_way=1 -v"`（关闭库验证，允许注入平台二进制）
- Apple Music 建议使用**日区**账号（日语歌目录最全）。

## 安装

```bash
cd /Users/rick/TransMusic
./scripts/install.sh      # 编译 dylib + 注册 sidecar 开机自启(LaunchAgent)
```

## 使用

```bash
./scripts/run.sh          # 退出并以注入方式重新启动 Music
```

之后正常播放即可，歌词视图会自动显示中文翻译。日志：
- `/tmp/transmusic_music.log`（dylib）
- `~/Library/Application Support/TransMusic/transmusicd.log`（sidecar）
- `~/Library/Application Support/TransMusic/debug/*.txt`（每首歌“原文 | 译文”对照，便于核对对齐）

## 目录

```
src/hook.mm                 注入 dylib（生产）
sidecar/langdetect.py       语言判定（JiBA 正则）
sidecar/sources.py          网易云 / QQ 歌词抓取
sidecar/align.py            时间感知对齐算法
sidecar/transmusicd.py      本地 HTTP 守护进程
scripts/                    install / run / sidecar / LaunchAgent
refs/                       TransLyric、163MusicLyrics、JiBA 资源(分析用)
```

## 已知限制

- Music 必须经 `run.sh` 启动才会注入（Dock 直接打开不会）。
- 个别网易云条目质量差（乱码/结构错位）会导致该首部分行缺译，可后续加 QQ 兜底或人工源。
- 地区切换（英→美区 / 中→国区，JiBA 的 storefront 写入）尚未实现，当前只做译文叠加。
