# TransLyric

![](icon.png)

TransLyric 是用于 Apple Music 的歌词翻译插件。插件直接查询网易云音乐和 QQ 音乐，在设备上将译文匹配到 Apple Music 的歌词时间轴。Apple Music 的 TTML 不会发送给歌词来源。

支持的系统版本为 **iOS 13.0 至 17.3.1**。请选用与设备越狱环境对应的构建。

在越狱包管理器中添加 [rick's repo](https://repo.xpwn.cn/) 以安装或更新 TransLyric。提交推送到 `main` 后，GitHub Actions 会构建并更新 rootful、rootless 和 RootHide 软件包。

## 演示

| iPhone 6s · iOS 15.8.8 | iPhone 14 · iOS 16.0 | iPhone 15 Pro · iOS 17.3.1 |
| :---: | :---: | :---: |
| <img src="demo/iPhone_6s_iOS_15_8_8.PNG" width="220" alt="iPhone 6s 上的 Apple Music 歌词和译文"> | <img src="demo/iPhone_14_iOS_16_0.PNG" width="220" alt="iPhone 14 上的 Apple Music 歌词和译文"> | <img src="demo/iPhone_15_Pro_iOS_17_3_1.PNG" width="220" alt="iPhone 15 Pro 上的 Apple Music 歌词和译文"> |

## 设置

前往 **设置 → TransLyric → 翻译来源顺序**，拖动「网易云音乐」和「QQ 音乐」调整匹配度相同时的来源优先顺序。译文显示在原文下方。重新打开 Apple Music 歌词后即可应用设置。

在 iOS 16.2 以前的同步歌词视图中，插件会为背景人声和译文分别添加静态小字行。

插件根据歌词语言查询相应的 Apple Music 商店，以取得较适合搜索的歌名、艺人和专辑。若地区限定版本使用不同的曲目 ID，插件会用艺人目录查找时长相近的版本。如无法按曲名匹配，还会查找专辑中的歌曲。插件比较两个来源的原文匹配度，以匹配度较高的版本为主，补齐可以确认的歌词。原文分行不同的歌曲会按连续语句匹配，单独的语气词和紧邻的回声会跳过。旧版 iOS 若收到 Apple 提供的译文，插件会将它加入显示。

歌词的可用性取决于 Apple Music 曲目版本及歌词来源所收录的译文。

## 构建

需要 Xcode、iPhoneOS 16.5 SDK、Theos 和 `ldid`。默认用 [RootHide Theos](https://github.com/roothide/theos) 打包。Dopamine rootless 设备可通过 `make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1` 打包。

使用 `make package THEOS_PACKAGE_SCHEME= FINALPACKAGE=1` 构建 rootful 软件包。自动发布的 rootful 软件包包含 iOS 13.0 起的 arm64 和 iOS 14.0 起的 arm64e。iOS 13 的 arm64e 设备需使用 [Xcode 11.7 工具链](https://theos.dev/docs/arm64e-deployment) 和对应的 iOS SDK 单独构建，并将部署目标设为 13.0。

歌词来源接口参考 [163MusicLyrics](https://github.com/jitwxs/163MusicLyrics)。
