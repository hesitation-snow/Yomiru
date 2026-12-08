<div align="center">

<a href="https://github.com/hesitation-snow/Yomiru/releases/latest" title="Yomiru — 轻之国度第三方阅读客户端">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero.svg">
    <img src="assets/readme/hero.svg" alt="Yomiru — 轻之国度第三方阅读客户端" width="100%">
  </picture>
</a>

<br>

[![GitHub Stars](https://img.shields.io/github/stars/hesitation-snow/Yomiru?style=for-the-badge&logo=github&labelColor=231938&color=8b6eff)](https://github.com/hesitation-snow/Yomiru/stargazers)
[![GitHub Release](https://img.shields.io/github/v/release/hesitation-snow/Yomiru?style=for-the-badge&logo=githubactions&labelColor=231938&color=e05895)](https://github.com/hesitation-snow/Yomiru/releases/latest)
[![License](https://img.shields.io/github/license/hesitation-snow/Yomiru?style=for-the-badge&labelColor=231938&color=7c8cf8)](./LICENSE)
[![Platforms](https://img.shields.io/badge/Android%20%7C%20iOS-Flutter%203-6d72f6?style=for-the-badge&logo=flutter&logoColor=white&labelColor=231938)](https://github.com/hesitation-snow/Yomiru/releases/latest)
[![Telegram](https://img.shields.io/badge/Telegram-群组-4ea8de?style=for-the-badge&logo=telegram&logoColor=white&labelColor=231938)](https://t.me/FurippuFurappazu)

</div>

> [!NOTE]
> Yomiru 是非官方第三方客户端，仅用于学习与测试。作品与社区数据均来自轻之国度服务；不提供任何绕过访问控制、付费机制或站点限制的功能。

## ✦ 主要功能

<table>
<tr>
<td width="50%" valign="top">
<p><b>📖 阅读体验</b></p>
<p>支持滚动与翻页双模式阅读，提供简繁体切换、排版调节、插画混排与多种阅读配色。</p>
</td>
<td width="50%" valign="top">
<p><b>👤 个人中心</b></p>
<p>统一管理书架、阅读历史、消息通知、任务中心与勋章展示，常用功能一目了然。</p>
</td>
</tr>
<tr>
<td width="50%" valign="top">
<p><b>🎧 有声听书</b></p>
<p>支持 Android 与 iOS 双端朗读、在线神经网络语音及自定义 TTS，随时用声音陪伴阅读。</p>
</td>
<td width="50%" valign="top">
<p><b>💬 社区与互动</b></p>
<p>浏览推荐频道、榜单与动态话题，支持查看书评、访问用户主页及参与社区互动。</p>
</td>
</tr>
</table>

## ✦ 下载

前往 [GitHub Releases](https://github.com/hesitation-snow/Yomiru/releases/latest) 获取最新版本的 Android（`.apk`）与 iOS（`.ipa`）安装包。

<details>
<summary><b>从源码构建（Flutter 3 / Dart &gt;=3.12）</b></summary>

```bash
git clone https://github.com/hesitation-snow/Yomiru.git
cd Yomiru
flutter pub get
flutter build apk --release
# iOS（仅 macOS）: flutter build ios --release --no-codesign
```

</details>

## ✦ 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
