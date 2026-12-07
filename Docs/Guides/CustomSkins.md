# 自定义皮肤

主 App → 定制，支持创建、编辑、使用、删除、导入和导出。当前皮肤卡片、自定义皮肤菜单和内置外观都有分享按钮，通过系统分享面板发送带键盘预览图的 `.vimeskin` 文件；内置外观还可以「以此新建」。在「文件」或其他 App 中打开 `.vimeskin` 会先显示预览，可选「添加并使用」或「仅添加」，取消则不保存；再次导入同一皮肤时可选择替换或保留两者。重新打开键盘后应用变更。

编辑器支持七种颜色、系统 / 圆体 / 手写字体、菱格图案、键帽透明度、圆角、阴影、照片背景以及功能键和逐字母贴图；贴图按键可选字母位置（下方、角落或隐藏）、空格是否显示文字、回车是否显示为图标。照片缩小到最长边 1,024 像素；透明 PNG 适合按键装饰。装饰不改变按键命中或 ownership，操作文字仍应可读。在「定制 → 字体」中选择的字体优先于皮肤的字体样式，皮肤文件本身不变。

跨 App 读取自定义皮肤需要键盘完全访问以使用共享容器。皮肤不可读取时回退默认外观。

## 文件格式

`.vimeskin` 是 UTF-8 JSON，format 为 `vime.skin.v1`。PNG / JPEG 以 base64 嵌入 `images`，不使用远程 URL、脚本或 ZIP。通过 App 导出可得到完整模板；无图片的最小示例：

```json
{
  "format": "vime.skin.v1",
  "id": "5E528BC6-6E22-4A15-B9D6-24C322CA80A4",
  "name": "奶油菱格",
  "author": "",
  "palette": {
    "background": "#F3EBDF",
    "pattern": "#E9DFD2",
    "key": "#FFFAF5",
    "utility": "#E9DFD2",
    "text": "#51370B",
    "accent": "#2474F5",
    "pressed": "#DCCABA"
  },
  "style": {
    "font": "handwritten",
    "pattern": "diamonds",
    "keyOpacity": 0,
    "cornerRadius": 8,
    "shadowOpacity": 0,
    "captionPosition": "below",
    "spaceCaption": true,
    "returnIcon": false
  },
  "images": {},
  "keyImages": {}
}
```

`style` 中的 `captionPosition`、`spaceCaption`、`returnIcon` 可省略，旧文件按示例中的默认值读取。

`palette.text` 也派生出工具栏图标、提示等次要文字（60% 不透明）、按下时的文字（30%）和分隔线（20%）；它的亮度还决定键盘里的开关、分段控件等系统控件用深色还是浅色外观（文字偏亮即深色），所以浅色文字配深色背景时控件也跟着变深。

`backgroundImage` 可选，指向 `images` 中的图片 ID。`keyImages` 将语义按键映射到图片 ID，支持 `letter.a`…`letter.z`、通用 `letter`、`shift`、`backspace`、`space`、`return`、`emoji`、`numbers`、`language`、`comma`、`symbols`、`prolonged` 和左上角设置标志 `brand`。单字母图片优先于通用字母图片，未指定按键保留正常文字 / 图标；回车语义随宿主变化。

## 校验与存储

| 项目 | 限制 |
| --- | --- |
| 文件 | 不超过 8 MiB，合法 UUID，名称 1–60 字符，作者不超过 100 字符 |
| 图片数量 / 映射 | 最多 40 张 / 64 个映射 |
| 单张图片 | 单帧 PNG / JPEG，不超过 2 MiB，宽高不超过 2,048 |
| 总图片像素 | 不超过 500 万 |
| 样式 | font 为 system / rounded / handwritten，pattern 为 none / diamonds，captionPosition 为 below / corner / hidden |
| 数值 | 透明度 0…1，圆角 0…24，阴影透明度 0…0.5 |
| 本地皮肤数量 | 最多 30 个 |

导入生成新的 UUID，避免覆盖已有文件。皮肤保存在共享容器的 `Vime/Skins`；图片在皮肤变更时解码和缓存，不在每个按键重新读取。个人素材和皮肤包不属于 App 内置资源。

实现及格式校验见 [KeyboardSkin.swift](../../Shared/Preferences/KeyboardSkin.swift)。
