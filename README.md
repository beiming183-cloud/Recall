<div align="center">
<img src="Web/icon.png" width="92" alt="">
<h1>Recall · 拾忆</h1>
<p><b>从 AI 笔记，到主动回忆。</b><br>Turn AI-generated notes into active recall.</p>
<p>macOS 15+　 ·　 Swift & WebKit　 ·　 HTML / PDF / DOCX　 ·　 MIT</p>
<a href="README.en.md">English</a>　 ·　 <a href="examples/orbits.html">示例讲义</a>　 ·　 <a href="#从源码构建">从源码构建</a>
</div>

<br>

![拾忆背诵模式：第一题已揭晓，后两题仍然遮挡](docs/reader.png)

**为什么宇航员会失重？** 看着答案，你也许觉得自己懂了。把「自由落体运动」这几个字盖住，再试着讲一遍。

拾忆是一款原生 Mac 阅读器。把 AI 整理的 HTML 讲义、老师发的 PDF 或自己的 Word 笔记放进书架，在原文里画重点、写批注、遮住答案。阅读和复习都在本地完成，无需 AI 密钥。

### 花一分钟试试

1. 导入 [轨道上的失重](examples/orbits.html)。从 GitHub 下载时请选择 **Download raw file**。
2. 点击上方的 **遮挡背诵**。先回答三个问题，再逐个点击色块核对。
3. 点 **全部盖上** 再来一轮。读自己的资料时，可以用指定颜色高亮关键词，其他颜色留作普通重点。

上图为示例讲义在阅读器 Web 界面中的实测截图。示例里的黑色遮挡块可以逐个揭晓，黄色重点始终可见。

### 让 AI 帮你准备下一篇

把下面这段话连同资料交给你常用的 AI。生成后先核对内容，再把文件导入拾忆。

> 请将我提供的材料整理成一份独立的 UTF-8 HTML 讲义。每节先提一个能检验理解的问题，再用原文证据解释。用 &lt;span data-cloze&gt;关键词&lt;/span&gt; 包住可以独立回忆的答案，保留足够的上下文。普通重点使用 &lt;mark&gt;。不引入外部资源或脚本，不补造资料里没有的事实。只输出完整 HTML。

### 选什么格式？

| 资料 | 阅读方式 |
| --- | --- |
| HTML | 随窗口重排，支持预设遮挡、文字标注与查找 |
| PDF | 保留原页布局，可手写、框选截图或在页边添加文本框 |
| DOCX | 导入时在本地转换为 PDF，复杂排版可能与 Word 有差异 |

扫描件需要文字层才能划词。遮挡用于自测，导出或分享文件前请检查原文。

### 从源码构建

需要 macOS 15 或更高版本、Xcode Command Line Tools、Node.js 和 npm。在仓库根目录运行：

```sh
npm ci --ignore-scripts
bash build.sh
open build/Recall.app
```

构建脚本使用本机临时签名。首次启动是空书架，数据保存在 `~/Library/Application Support/RecallReader/`。卸载前请单独备份这个目录。

[使用指南](Guide.md) · [快捷键](Shortcuts.md) · [MIT 许可](LICENSE)

界面图标来自 Lucide，HTML 清理使用 DOMPurify。构建时会将两者的许可一同放入应用资源目录。
