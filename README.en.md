# Recall · 拾忆

[简体中文](README.md) · [Sample lesson](examples/orbits.html)

A native macOS reader for active recall. Import AI-generated HTML, PDFs and Word documents. Highlight key phrases, write in the margins and quiz yourself in context. The interface is in Simplified Chinese. Reading requires no AI account.

![One answer revealed, two still hidden in the HTML reader](docs/reader.png)

## Try it

Import the sample lesson and select **遮挡背诵**. Click a hidden phrase to reveal it, or choose **全部盖上** to reset. To prepare a lesson in any language, ask your AI tool to produce a self-contained HTML file with inline answers like this:

```html
<p>An astronaut in orbit feels weightless because both astronaut and spacecraft are in <span data-cloze>free fall</span>.</p>
```

Use ordinary highlights for context and the selected recall color for answers. DOCX files are converted locally to PDF and may reflow. Scans need a text layer for text selection.

## Build

Install Xcode Command Line Tools and Node.js with npm on macOS 15 or later.

```sh
npm ci --ignore-scripts
bash build.sh
open build/Recall.app
```

The local build is ad hoc signed. Back up `~/Library/Application Support/RecallReader/` to preserve the library and progress. The app bundles license notices for Lucide and DOMPurify.

[MIT License](LICENSE)
