# 页间

页间是一款面向 Android 平板的离线 EPUB 阅读器。用手写笔在书页上写下想法，旋转屏幕或调整字号后，整组笔迹仍会跟随你标记的文字。

## 停笔自动锚定，整组移动时锚点不变

在「山」字下方写下「上山」，停笔 **2 秒**。页间会框出整组笔迹，沿着连线点亮原文中的「山」。这个字就是批注的**锚点**。把「上山」拖到页边，两个字的间距不变，批注仍跟随原来的「山」。

![逐笔写下「上山」，停笔 2 秒，绿色连线指向原文的「山」。整组笔迹移到左下方，锚点仍在「山」字上。](docs/anchor-note.png)

*动图以 1.5 倍速播放，应用内仍在停笔 2 秒后自动锚定。画面由应用的 Flutter 阅读和手写组件渲染，正文取自示例书《山水之间》。底部步骤说明仅用于演示。*

用钢笔连续书写，字与字之间可以留空。每次抬笔后，2 秒内再次落笔，新的笔画就会加入同一组。页间会选择起笔处附近的原文字作为锚点。笔迹紧贴或遮住这个字时，提示会放大显示它。

用手指双击组内任意一笔即可选中整组。也可以先点工具栏的「锚点」，再用手指单击笔迹。绿色选框和圆点分别控制批注的位置和它跟随的文字。

| 用手指拖动 | 效果 |
| --- | --- |
| **绿色选框内的笔迹或空隙** | 整组笔迹跟着手指移动，锚点留在原字上。 |
| **锚点中间的空心圆点** | 拖到同一页的另一个字上，查看放大预览。松手后绑定到新字，笔迹留在原处。 |
| **文字两端的实心圆点** | 用手指拖动任一端，选择同页的关键词或短语。可以跨行或跨段，也可以缩回单字。 |

双页阅读时，可以用手指把选中的笔记拖到对页。松手时，笔记中心在哪一页，整组就放在哪一页。连线仍指向原文。切换到单页或末尾只有一页时，笔记显示在锚点所在页。恢复双页后，笔记会回到对页。

松手即保存，一次撤销可还原整组位置。导出带批注的 EPUB 后，在另一台设备上用页间打开，仍可编辑分组和锚点。

## 阅读与手写

首次启动会打开示例书《山水之间》。点左上角的「书架」，再点「导入 EPUB」，即可选择本地文件。

在书架长按封面，点「删除书籍」，再点「删除」。本地副本、阅读进度和手写批注会永久删除。原始 EPUB 和已导出的文件会保留。如需保留批注，请先导出。

- 用手指长按文字，拖动两端的圆形手柄调整选区。可跨行、跨段或在当前双页内选择。点「高亮」使用当前荧光笔颜色，点「复制」复制原文，点「取消」或轻点选区外退出。
- 用手指或手写笔拖动工具栏左侧的六点手柄。每本书会记住工具栏位置。轻点最右侧的向下箭头可立即收起工具栏。连续 2.5 秒没有书写或操作手写工具栏后，工具栏收为圆形按钮。手指翻页不会重新计时。拖动圆钮可移动它，轻点可展开。选中文字时，工具栏会暂时隐藏。
- 用手写笔直接书写。笔尖连续点按会逐笔记录。选中批注时，用手指点选框旁的按钮切换背景，点空白处取消选择。手写笔在书页落笔时自动退出选择。手指和手写笔都能在工具栏选择钢笔、荧光笔、橡皮擦、颜色和粗细。橡皮擦按整笔擦除。撤销和重做只保留在当前章节的本次阅读中。
- 竖屏显示单页。横屏默认并排显示两页，共用一套手写工具。点「Aa」可关闭「横屏双页」。应用按书保存这个设置。
- 单页和双页都将整个阅读区从左到右三等分。用手指轻点左侧翻到上一页，轻点中间显示或隐藏工具栏，轻点右侧翻到下一页。也可左右滑动翻页。
- 顶部栏、手写工具栏和底部进度条悬浮在书页上方。显示或隐藏这些控件时，正文和笔迹位置保持不变。顶部栏和底部进度条显示 2.5 秒后自动淡出。轻点中间可再次显示，手写工具栏单独计时。
- 双页模式每次翻两页。章末只剩一页时，正文留在左页，右页留白。空白页不计入页数，可用手指翻页，不能手写。
- 左右页可以分别批注。每一笔都留在落笔的那一页。书写或悬停时，两页都会暂时忽略手指触摸。
- 点「Aa」调整字号、行距和纸张颜色。点「批注」返回对应的原文。点眼睛图标可隐藏批注并暂停书写。
- Flutter 通过 [PointerDeviceKind](https://api.flutter.dev/flutter/dart-ui/PointerDeviceKind.html) 区分手指和笔。设备必须上报 stylus 或 invertedStylus。只上报触摸的被动电容笔无法书写。

## 保存与导出

页间保留原始 EPUB，在应用私有目录中维护一份带批注的副本。每次落笔结束后先保存本章笔迹。停笔 3 秒、退出阅读、应用进入后台或导出时，页间会把批注写入副本中的 `Yejian/annotations.json`，校验通过后再替换旧副本。打开旧版书籍时，页间会自动读取原来的笔迹文件并迁移批注。

点「批注」→「导出带批注的 EPUB」，选择保存位置。导出的文件包含整本书和全部手写批注，包含当前隐藏的批注。阅读进度和排版偏好只保存在本机。批注没有加密。卸载应用前请先导出需要保留的书籍。

在另一台设备上用页间导入这份 EPUB，即可继续编辑笔迹。同一本书重复导入时，页间保留本地笔迹，合并副本中不同的笔迹。旧副本中的笔迹可能因此重新出现。第三方阅读器通常无法显示这些批注，转换格式时也可能丢失批注。

## 批注分组与定位

- 停笔提示出现后再落笔，提示会立即收起，新笔迹另成一组。换页、换工具或隐藏批注也会结束当前组。横屏双页的左右页分别处理。
- 在「锚点」模式下选中一组后，用手指点某一笔可将它加入选区或从选区移除。点空白处取消选择。再点「锚点」可返回钢笔工具。
- 在「锚点」模式下，拖动完整的手写组，靠近同页或对页的另一组。两组笔迹边缘相距 24dp 以内时，选框会融合。看到选框融合后松手，两组将共用目标组的文字锚点。移开可取消融合。同时靠近多个组时，优先合并最近的一组。若已重叠，优先合并重叠面积最大的一组。点一次「撤销」可恢复原来的两组。
- 书写时逐笔保存，也可逐笔撤销。已有批注保留原分组，仍可编辑。

应用根据章节、段落和段内 UTF-16 偏移定位笔迹。调整字号时，手写字随字号缩放。调整行距或重新分页时，整组笔迹跟随锚点的首字移动。若重排后文字范围跨页，笔迹只显示在首字所在页，完整范围仍会保存。

荧光笔、按文字范围定位的划线和圈画、插图笔迹不参与锚点编辑。横向划线和单行圈画绑定文字范围。重新分页后，每行分别显示与该行相交的部分。插图上的笔迹按图片尺寸缩放。

完全写在左右页边的笔迹会跟随对应文字所在行。页边变窄时，应用会缩小过宽的旁注。复杂跨段图形只能绑定到附近的文字，大幅重排后可能遮住其他文字。

当前支持常见未加密的流式 EPUB 2 和 3，按阅读顺序中的文档分节。支持标题、段落和常见位图。暂不还原原书的 CSS、固定版式、竖排和脚本。解压后单个文件上限 48 MiB，整书上限 256 MiB。

## 构建与验证

页间使用 Flutter 开发。本机使用 Flutter 3.44.9 和 Dart 3.12.2。仓库保留 iOS 工程，尚未验证 iOS 构建和 Apple Pencil 输入。

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

APK 位于 `build/app/outputs/flutter-apk/app-release.apk`。本地构建沿用 Flutter 模板的调试签名，仅供安装试用。

Android Release 构建使用固定的虚拟路径注册 Flutter 插件。Gradle 在复制 APK 前检查包内文件。如果检测到用户主目录或插件注册文件的本机路径，构建会失败。请勿发布失败构建留下的 APK。

## 示例资源

- 正文字体为 [Noto Serif SC Regular](https://github.com/notofonts/noto-cjk/tree/main/Serif/SubsetOTF/SC)。字体文件位于 `assets/NotoSerifSC-Regular.otf`，授权文件位于 `assets/OFL.txt`。
- 示例书位于 `assets/river.epub`。首章插图保存在 EPUB 内的 `Book/river.png`，由内置 imagegen 工具生成。

<details>
<summary>插图生成提示词</summary>

A single ultra-wide horizontal 3:1 panorama for a Chinese literary book chapter frontispiece. Traditional lyrical Chinese ink wash on pure white paper. A tiny solitary wooden fishing boat with one standing boatman on a tranquil river in the lower center-right, a few finely brushed ripples beneath, distant layered misty mountains in muted jade and blue grey, dark delicately detailed wispy pine trees on rocky island on the left, light hills to the right, three tiny flying birds, and a small vermilion orange sun in the open sky right of center. Beautifully restrained brushwork, exquisitely nuanced granulation, air and light, sophisticated fine art. Let the painted scene dissolve into pure white empty paper at all four edges, no border. No words, no letters, no calligraphy, no seals, no watermark, no book mockup. Very wide and shallow composition.

</details>
