# TransLyric

![](icon.png)

TransLyric 是用于 Apple Music 的歌词翻译插件。插件直接查询网易云音乐和 QQ 音乐，在设备上将译文匹配到 Apple Music 的歌词时间轴。Apple Music 的 TTML 不会发送给歌词来源。

## 设置

前往 **设置 → TransLyric**，选择歌词来源顺序、原文与译文的显示顺序，以及背景人声或双行显示方式。背景人声模式将译文作为独立的静态字幕显示，保留原有的背景人声和歌词时间。选择「译文在前」时使用双行显示。重新打开 Apple Music 歌词后即可应用设置。

在 iOS 16.2 以前的同步歌词视图中，插件会为背景人声和译文分别添加静态小字行。

插件根据歌词语言查询相应的 Apple Music 商店，以取得较适合搜索的歌名、艺人和专辑。若地区限定版本使用不同的曲目 ID，插件会用艺人目录查找时长相近的版本。如无法按曲名匹配，还会查找专辑中的歌曲。插件比较两个来源的原文匹配度，以匹配度较高的版本为主，补齐可以确认的歌词。原文分行不同的歌曲会按连续语句匹配，单独的语气词和紧邻的回声会跳过。旧版 iOS 若收到 Apple 提供的译文，插件会将它加入显示。

歌词的可用性取决于 Apple Music 曲目版本及歌词来源所收录的译文。

## 构建

需要 Xcode、iPhoneOS 16.5 SDK、Theos 和 `ldid`。默认用 [RootHide Theos](https://github.com/roothide/theos) 打包。Dopamine rootless 设备可通过 `make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1` 打包。

歌词来源接口参考 [163MusicLyrics](https://github.com/jitwxs/163MusicLyrics)。
