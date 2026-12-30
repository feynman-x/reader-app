# 页间

用 Flutter 开发的离线 EPUB 阅读器。首版面向 Android 平板。仓库保留 iOS 工程，尚未验证 iOS 构建和 Apple Pencil 输入。

## 阅读与手写

首次启动会打开示例书《山水之间》。点左上角的「书架」，再点「导入 EPUB」，即可选择本地文件。

- 用手写笔直接书写。工具栏可选钢笔、荧光笔、橡皮擦、颜色和粗细。橡皮擦按整笔擦除。撤销和重做只保留在当前章节的本次阅读中。
- 竖屏显示单页。横屏默认并排显示两页，共用一套手写工具。点「Aa」可关闭「横屏双页」。应用按书保存这个设置。
- 用手指左右滑动或轻点屏幕两侧翻页。双页模式每次翻两页。章末只剩一页时，正文留在左页，右页留白。空白页不计入页数，可用手指翻页，不能手写。轻点中间切换专注阅读。
- 左右页可以分别批注。每一笔都留在落笔的那一页。书写或悬停时，两页都会暂时忽略手指触摸。
- 点「Aa」调整字号、行距和纸张颜色。点「批注」返回对应的原文。点眼睛图标可隐藏批注并暂停书写。
- Flutter 通过 [PointerDeviceKind](https://api.flutter.dev/flutter/dart-ui/PointerDeviceKind.html) 区分手指和笔。设备必须上报 stylus 或 invertedStylus。只上报触摸的被动电容笔无法书写。

## 保存与导出

页间保留原始 EPUB，在应用私有目录中维护一份带批注的副本。每次落笔结束后先保存本章笔迹。停笔 3 秒、退出阅读、应用进入后台或导出时，页间会把批注写入副本中的 `Yejian/annotations.json`，校验通过后再替换旧副本。打开旧版书籍时，页间会自动读取原来的笔迹文件并迁移批注。

点「批注」→「导出带批注的 EPUB」，选择保存位置。导出的文件包含整本书和全部手写批注，包含当前隐藏的批注。阅读进度和排版偏好只保存在本机。批注没有加密。卸载应用前请先导出需要保留的书籍。

在另一台设备上用页间导入这份 EPUB，即可继续编辑笔迹。同一本书重复导入时，页间保留本地笔迹，合并副本中不同的笔迹。旧副本中的笔迹可能因此重新出现。第三方阅读器通常无法显示这些批注，转换格式时也可能丢失批注。

## 批注定位

正文使用统一排版。应用根据章节、段落和段内 UTF-16 偏移定位笔迹。横向划线和单行圈画绑定文字范围。重新分页后，每行分别显示与该行相交的部分。相邻的手写笔画尽量共用一个字符作为定位点，笔迹尺寸随字号缩放。插图上的笔迹按图片尺寸缩放。

完全写在左右页边的笔迹会跟随对应文字所在行。页边变窄时，应用会缩小过宽的旁注。复杂跨段图形只能绑定到附近的文字，大幅重排后可能遮住其他文字。

当前支持常见未加密的流式 EPUB 2 和 3，按阅读顺序中的文档分节。支持标题、段落和常见位图。暂不还原原书的 CSS、固定版式、竖排和脚本。解压后单个文件上限 48 MiB，整书上限 256 MiB。

## 构建与验证

本机使用 Flutter 3.44.9 和 Dart 3.12.2。

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

APK 位于 `build/app/outputs/flutter-apk/app-release.apk`。本地构建沿用 Flutter 模板的调试签名，仅供安装试用。

## 示例资源

- 正文字体为 [Noto Serif SC Regular](https://github.com/notofonts/noto-cjk/tree/main/Serif/SubsetOTF/SC)。字体文件位于 `assets/NotoSerifSC-Regular.otf`，授权文件位于 `assets/OFL.txt`。
- 示例书位于 `assets/river.epub`。首章插图保存在 EPUB 内的 `Book/river.png`，由内置 imagegen 工具生成。

<details>
<summary>插图生成提示词</summary>

A single ultra-wide horizontal 3:1 panorama for a Chinese literary book chapter frontispiece. Traditional lyrical Chinese ink wash on pure white paper. A tiny solitary wooden fishing boat with one standing boatman on a tranquil river in the lower center-right, a few finely brushed ripples beneath, distant layered misty mountains in muted jade and blue grey, dark delicately detailed wispy pine trees on rocky island on the left, light hills to the right, three tiny flying birds, and a small vermilion orange sun in the open sky right of center. Beautifully restrained brushwork, exquisitely nuanced granulation, air and light, sophisticated fine art. Let the painted scene dissolve into pure white empty paper at all four edges, no border. No words, no letters, no calligraphy, no seals, no watermark, no book mockup. Very wide and shallow composition.

</details>
