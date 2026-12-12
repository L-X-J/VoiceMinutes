# 声笺 · VoiceMinutes

<img src="../assets/branding/icon-rounded.png" width="112" alt="声笺图标"> <img src="../assets/branding/mark.svg" width="104" alt="声笺单色标志">

五条声波落在一张向左微倾 9° 的便笺上。右下方的折角标记了值得回听的位置。图标不带文字，小尺寸下仍能辨认。

## 图标文件

| 用途 | 源文件 | 导出文件 |
|---|---|---|
| 商店和系统裁切 | [方形 SVG](../assets/branding/icon.svg) | [1024 × 1024 PNG](../assets/branding/icon.png) |
| 介绍页和文档 | [圆角 SVG](../assets/branding/icon-rounded.svg) | [1024 × 1024 PNG](../assets/branding/icon-rounded.png) |
| 单色背景和通知 | [单色 SVG](../assets/branding/mark.svg) | 由系统指定颜色 |

Android 自适应图标分为底色与图形两层，主图形位于 108 dp 画布中央的 66 dp 安全区域内。Android 13 起提供系统主题单色图层。旧式图标的五个密度版本从圆角源文件直接导出。启动画面随系统明暗切换，Android 12 起使用系统启动画面接口。

在仓库根目录可以使用 Inkscape 从源文件重新导出 PNG。

```sh
for name in icon icon-rounded; do
  inkscape "assets/branding/$name.svg" -w 1024 -o "assets/branding/$name.png"
done
for entry in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  inkscape assets/branding/icon-rounded.svg -w "${entry#*:}" \
    -o "android/app/src/main/res/mipmap-${entry%:*}/ic_launcher.png"
done
```

## 视觉基调

界面参考 Screenbench 0.2.7 的 Pure AI Native 风格。以暖灰白区分正文与控件，发言人和引用用精简标识突出。图标独立绘制。

| 用途 | 色值 |
|---|---|
| 浅色启动背景 | `#F6F6F5` |
| 深色启动背景 | `#141615` |
| 声波标志 | `#007E72` |
| 图标底色渐变 | `#13BE9F` → `#008577` → `#005750` |
| 折角渐变 | `#26C6A9` → `#82F8D3` |
