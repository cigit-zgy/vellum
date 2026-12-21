# Vellum 开发日记

> 项目目录：`Vellum`（Swift Package Manager 原生工程）  
> 技术栈：Swift 6 / SwiftUI / AppKit / PDFKit（macOS 14+）  
> 需求来源：Apple Notes《`[dev] PDF 阅读器功能需求与交互规范`》 + Git 提交记录 + 2026-12-18 深度审计与重构

---

## 2026-12-06（Day 1）｜v1.0.0 → v2.6.3：核心阅读器、标注体系与原生窗口架构
- **基础阅读与热重载**（`f40035c`, `28f3446`）：完成 Vellum v1.0.0 初始化，实现单窗口管理、`onOpenURL` 外部路由、滚动位置持久化与热重载基础能力。
- **v2.0.0 标注与视觉升级**（`e32d684`）：上线 PDF 标注工具、Liquid Glass 质感、Pure Full Screen 纯净全屏、偏好设置面板、中英文切换、明暗主题与多标签页。
- **v2.1.0–v2.4.0 页面管理与流畅度**（`67128aa`, `0b38980`, `7e79a7f`, `09b0ac6`）：新增 Contact Sheet 缩图网格、分屏对比（Split View）、3 栏侧边栏、滚动页码 HUD、自动解包目录树、120Hz 滚动优化与可重排标签页。
- **v2.5.0–v2.6.3 对齐 macOS Preview**（`acc35e8`, `3b2c41e`, `d0aeceb`, `14c1853`, `46a6db8`）：复刻 Preview 左上角侧边栏下拉菜单、修复 22 项首轮审计 Bug、演进标题栏标签页与窗口结构。

---

## 2026-12-07（Day 2）｜打印能力与分屏配对标签
- **打印与紧凑外观**（`9dd420f`, `e3534af`）：补齐原生 PDF 打印管线（`⌘P`），压缩顶部与侧边栏视觉冗余，引入分屏配对标签页（Pair Comparison Tabs）。

---

## 2026-12-08（Day 3）｜v2.8.0 → v2.9.0：规范定稿、稳定签名与侧边栏多选
- **交互规范定稿（Notes 基准）**：在备忘录确立《PDF 阅读器功能需求与交互规范》，明确五大模块标准：
  1. **基础 UI 与导航**：Tab 拖拽重排动画仿缩略图、选中态继承系统配色无边框、左上角菜单去图标并锁定顺序（Hide Sidebar / Thumbnails / Table of Contents / Highlights and Notes / Bookmarks）、Tab 右键菜单锁定 7 项顺序。
  2. **缩略图、目录与 Contact Sheet**：缩略图拖拽重排与满宽选中态、去除显眼分隔柱、目录点击与滚动联动、Contact Sheet 复刻 Preview 动画、右下角页码去边框、搜索增加 Exact Match。
  3. **设置与默认配色**：锁定热重载开启（0.15s 防抖）与目标编辑器自动检测；默认标注 4 色 HEX 锁定为 `#73FDFF`、`#FFFC79`、`#04E472`、`#FF8AD8` 并开放自定义。
  4. **标注交互（对齐 PDF Expert）**：点击标注弹出工具气泡支持一键复制、扩大/缩小标注采用韦恩图式融合、高亮贴合文字圆润边缘、区域框选改为虚线边框。
  5. **待修 Bug 与性能**：缩略图/Contact Sheet 拖拽、Tab 切换跳动、Dock 右键打开历史文件失败、Contact Sheet 复制粘贴卡顿、目录未随滚动联动。
- **工程交付**（`f91b535`, `21d1435`）：修复审计 Bug、实现稳定代码签名（保留 TCC 目录权限）、回形针分屏配对图标、Preview 风格导出与侧边栏缩略图多选。

---

## 2026-12-09（Day 4）｜v2.10.0 → v2.11.0：Preview 系统配色、精确搜索与书签栏
- **视觉与菜单规范化**（`ea82c35`）：全面切换 macOS Preview 系统配色，移除下拉菜单图标，新增 Bookmarks 侧边栏，完成标签页与缩略图拖拽重排。
- **核心交互补齐**（`ce8ed6c`）：落地 Exact Match 精确匹配搜索、PDF Expert 风格拖拽重排、Contact Sheet 缩放动效、侧边栏满宽选中高亮与无边框页码 HUD。

---

## 2026-12-10（Day 5）｜v2.12.0 → v2.13.3：零跳动标签切换与无边距阅读
- **零跳动多标签架构**（`36edf0d`, `19fccba`, `f32e25a`, `84849f1`, `4e25e80`）：改为持久化挂载全部 Tab（`mountedTabs`），彻底消除切换 Tab 时的 PDF 跳动与闪屏；移除侧边栏分隔柱与常驻滚动条；上线自动隐藏 Liquid Glass 顶栏与实时流式偏好设置反馈。
- **分屏拖拽与细节打磨**（`ac87307`, `5ac9210`, `ccba287`）：实现向下拖拽标签页拆分为分屏、点击回形针解绑配对、组内互换，以及零水平边距 PDF 页面渲染。

---

## 2026-12-18（Day 6）｜全局架构重构（`VellumCore`）、Bug 清零与数量级性能优化
### 1. 架构重构（单一真相源 SSOT）
- 将纯领域逻辑从 `Sources/Vellum` 抽离为独立库目标 **`Sources/VellumCore/`**，供主应用与回归测试共同复用：
  - `VellumFileSafety.swift`：Fail-Closed 路径校验（拦截 `..` 路径穿越、非 `.pdf` 扩展名、符号链接逃逸）与原子暂存替换写入（先校验 `%PDF-` 头及 `PDFDocument` 可解析性，再同目录暂存校验字节数，最后 `replaceItemAt` 原子交换）。
  - `AnnotationGeometry.swift`：纯函数韦恩图式标注融合引擎（不动点归并，满足幂等性、交换律、正向几何与包含单调性）。
  - `OutlineSyncResolver.swift`：$O(\log N)$ 目录滚动联动索引（单调目录走二分查找，非单调 PDF 自动降级为精确线性最深匹配）。
  - `AnnotationPaletteSpec.swift`：4 色标注调色板规则表与严格 HEX 编解码器。
  - `PageStructuralOps.swift`：零序列化内存页克隆与结构化撤销原语。

### 2. 已修复 Bug 与规范对齐
- **Dock 右键打开历史/外部文件失败**：在 `VellumAppDelegate` 补齐 `@objc application(_:openFile:)` 与 `application(_:openFiles:)`，将 `.handlesExternalEvents(matching:)` 修正为 `[]`，并统一接入 `VellumFileSafety.validatePDFURL` 校验。
- **Contact Sheet 复制粘贴与撤销严重卡顿**：彻底移除 `PDFPageClipboard` 中同步 `dataRepresentation()` + `PDFDocument(data:)` 往返序列化；将插入、旋转、粘贴的撤销由整本 PDF 序列化快照改为轻量结构化撤销（`.insertedPages` / `.rotatedPages`）。
- **右侧滚动时左侧目录（TOC）未联动**：将目录视图从默认折叠子节点的 `List(..., children:)` 重构为 `ScrollView + LazyVStack + ScrollViewReader`，基于 `OutlineSyncIndex`（含 `ancestorIDs(for:)`）监听 `currentPageIndex` 变化，自动展开目标章节的所有祖先节点、高亮并居中滚动跟随，选中背景对齐缩略图满宽圆角风格。
- **标注交互对齐 PDF Expert**：
  - 文本标注实现韦恩图式融合（重叠或 2pt 内相接的同类标注合并为单条并保留备注，支持整组原子撤销）。
  - 标注气泡新增一键复制标注文字按钮（`doc.on.doc`）。
  - 区域框选标注边框改为虚线（`.dashed`, `[5, 4]`），默认色对齐主色调。
- **设置项与默认 4 色规范化**：移除 `Reload & Sync` 页签（锁定自动无感刷新、防抖 `0.15s`、编辑器自动检测），并将 `Appearance`（主题、液态玻璃、护眼纸张）全部合并至 `General` 页签，偏好设置精简为 **General** 与 **Annotations** 两栏；默认标注色升级为 `#73FDFF`、`#FFFC79`、`#04E472`、`#FF8AD8` 并提供 `ColorPicker` 自定义与一键重置。
- **Contact Sheet 窄窗工具栏换行修复**：为工具栏按钮锁定 `.lineLimit(1)` 与 `.fixedSize(horizontal: true, vertical: false)`，防止窄窗下文字竖排折行。

### 3. 实测性能与回归验证（Release 模式，零警告零错误）
- **Contact Sheet 复制/粘贴（10 页 × 20 轮）**：旧实现 `13.78 ms` → 新实现 `0.117 ms`，提速 **117.9×**。
- **页面编辑撤销捕获（60 页 PDF × 20 轮）**：旧实现 `65.39 ms` → 新实现 `0.067 ms`，提速 **976.0×**。
- **属性与边界测试（`VellumTestRunner`）**：7/7 全绿通过（涵盖 200 组随机韦恩图融合、100 棵随机目录树及 `ancestorIDs` 展开链、调色板 HEX 边界、路径穿越/符号链接逃逸/损坏 PDF 原子保护、结构化撤销与性能断言）。

### 4. 关于 PSD / SVG 的排查结论
- 经全仓检索，第一阶段 Vellum 代码库为纯 `PDFKit` PDF 阅读器，未注册 `.psd` 或 `.svg` 文档类型；已在第二阶段正式补齐多格式科研素材引擎。

---

## 2026-12-19（Day 7）｜Phase 2：8 项科研核心功能上线（#1 / #3 / #4 / #5 / #6 / #7 / #9 / #10）
### 1. `VellumCore` 单一真相源（SSOT）新增 6 大纯逻辑引擎
- `VellumFileSafety.swift`（扩展）：新增 `VellumDocumentKind`（`.pdf` / `.psd` / `.svg` / `.rasterImage`）与 `validateDocumentURL`，Fail-Closed 拦截路径穿越（`..`）、符号链接逃逸与白名单外后缀。
- `HoverPeekGeometry.swift`（#1）：纯几何裁剪计算器，将任意 `PDFDestination` 锚点映射为严格包含于 `pageBounds` 内的预览裁剪框（自动防 `NaN`/`Inf`/`kPDFDestinationUnspecifiedValue` 越界）。
- `VisualDiffEngine.swift`（#4）：降采样 RGBA 像素对比引擎（新增墨迹标绿、删减标红、色调变化标琥珀），支持对称像素差异率计算与实时交互叠加。
- `ScientificAssetInspector.swift`（#6）：基于 `ImageIO (CGImageSource)` 提取 PSD / TIFF / PNG / JPEG / WebP 的像素尺寸、DPI、色彩空间（RGB/CMYK/Gray）、位深与 Alpha 通道，并对 SVG 执行严格离线净化（剥离 `<script>`、`<foreignObject>`、`on*=` 事件与 `javascript:` URI，注入 `default-src 'none'` CSP）。
- `ForwardSyncRouter.swift`（#7）：Fail-Closed `vellum://sync` 与 `vellum://open` 深链路由器，强制校验协议、动作白名单、路径安全与 1-based 正整数页码/行号。
- `PDFPreflightEngine.swift`（#9）：纯函数投稿前预检引擎（页数、大小、A4/US Letter 混排检测、未展平批注/表单统计、Author/Creator/Title 等双盲身份元数据审计）+ 一键展平并剥离元数据导出（经 `VellumFileSafety.atomicWriteValidatedPDF` 原子落盘）。
- `NavigationHistoryStack.swift`（#10）：有界 $O(1)$ 后退/前进视口历史栈（`maxDepth = 100`，连续近似重复自动折叠，跳转后清空 Forward 栈）+ 确定性 `CommandPaletteMatcher`（支持中英文关键词、模糊匹配与 `p42` 直达页码）。

### 2. UI 与系统集成（`Sources/Vellum` + `scripts/build_app.sh`）
- **#1 交叉引用悬停预览**：`InteractivePDFView` 通过 `NSTrackingArea` 追踪内部 `Link` 批注，悬停即在光标旁弹出 Liquid Glass 裁剪预览卡（含目标页码与焦点高亮条）。
- **#3 同文档分屏对照**：支持 `⌘\` 快捷分屏与左侧页码锁定按钮（固定图表/公式页，右侧自由滚动正文）。
- **#4 分屏视觉 Diff 对比（`⌥⌘D`）**：左右分屏联动翻页，右侧叠加半透明差异高亮图层并显示实时差异百分比徽章（`Diff X.XX%`）。
- **#5 区域框选公式/图表导出**：`.rectangle` 区域框选气泡新增 **复制 300 DPI 高清 PNG**（适配 Keynote/PPT）与 **复制矢量 PDF 切片**（适配 Illustrator/LaTeX），导出时自动隐藏虚线框本身。
- **#6 多格式科研素材预览 + 期刊预检胶囊**：新增 `ScientificAssetView.swift`，支持 PSD / TIFF / PNG / JPEG / WebP 缩放预览，以及基于离线禁 JS `WKWebView` 的高清矢量 SVG 预览，右下角配备可折叠期刊印刷预检胶囊（300 DPI 达标状态、CMYK/RGB、位深与大小）。
- **#7 LaTeX 正向同步（`vellum://sync`）**：`Info.plist` 注册 `vellum://` URL Scheme，跳转后顶部触发 `ForwardSyncPulseBanner` 动画脉冲提示。
- **#9 投稿前预检与匿名展平导出（`⇧⌘I`）**：新增 `PreflightSheetView.swift`，一键展平交互批注并剥离全部作者/创建器元数据。
- **#10 导航历史栈（`⌘[` / `⌘]`）+ `⌘K` 快捷命令面板**：点击目录、内部链接、搜索命中与跳页自动压栈；新增 `CommandPaletteView.swift` 支持键盘 `↑`/`↓`/`↵`/`Esc` 瞬时跳转页码、目录章节与核心命令。

### 3. Release 回归测试与性能验证（零错误零警告）
- `swift build -c release --product Vellum`：`18.82s`，**0 errors, 0 warnings**，已更新本地 `tmp/build/Vellum.app/Contents/MacOS/Vellum`。
- `VellumTestRunner`（Release）：**13 passed, 0 failed**（含 150 组悬停裁剪几何随机测试、VisualDiff 对称性与加速基准、SVG XSS 净化与 CSP 校验、ForwardSync Fail-Closed 注入拦截、Preflight 匿名展平往返验证、历史栈与命令面板排序测试）。
- **实测基准（Release）**：
  - `VisualDiff (1 page)`：全分辨率 `2600px` `8.40 ms` → 降采样 `640px` `0.74 ms`（**11.4× 提速**，亚毫秒级交互响应）
  - `Copy/Paste (10 pages × 20)`：`21.85 ms` → `0.132 ms`（**165.6×**）
  - `Undo Snapshot (60-page PDF × 20)`：`57.01 ms` → `0.065 ms`（**877.5×**）

## 2026-12-19 — Phase 3: 科研深度索引与投稿无损装订器（性能优先）
- **#P3-1 全篇图表与公式自动索引** (`ResearchDocumentIndexer.swift` + `ResearchIndexView.swift`)：单遍正则提取 `Figure / Fig. / Table / Eq. / 图 / 表 / 式`，支持按类型筛选与一键定位高亮。
- **#P3-2 学术缩略语与符号自动词典**：自动抽取首次定义（支持正反向格式与含句点缩写如 `No. 3`），过滤常见停用词，点击直达首次定义页。
- **#P3-3 参考文献双向反查**：$O(1)$ 哈希桶聚合正文数字引用（含 `[1, 3-5]` 区间展开）与作者-年份引用，与文末文献表关联，展开即可查看全部引用页及上下文片段并一键双向跳转。
- **#P3-4 投稿材料无损装订器 (`⇧⌘M`)** (`PDFBinderEngine.swift` + `PDFBinderSheetView.swift`)：后台线程内存级无损合并（支持每文件独立页码区间与可选矢量 `1 / N` 统一页码，零栅格化）与按区间拆分，原子写入并严格 fail-closed 校验非法页码区间与路径穿越。
- **性能与验证**：
  - 打开 PDF 零额外开销（0 ms）：索引仅在打开「科研索引 (`⌥⌘7`)」侧边栏时按需后台单遍触发，按 `(documentGeneration, pageMutationToken)` 缓存并支持代际取消。
  - Release 实测（15/15 测试通过，0 errors / 0 warnings）：**100 页合成论文单遍全量索引（270 图表公式 + 10 缩略语 + 100 文献反查）仅耗时 33.51 ms**；Copy/Paste `135.9×`，Undo `956.1×`，VisualDiff `11.3×`。

## 2026-12-19 — Phase 4 (v2.14.0): MinerU `DocLayout-YOLO` 原生 CoreML 单包内嵌与零延迟整图整表悬停预览
### 1. 架构决策与单 `.app` 自包含封装（零外部依赖）
- **问题根源**：纯 PDFKit 文本行与像素扫描启发式在复杂双栏期刊（Elsevier `cmidrule` 多层表头、AGU 灰蓝底色表、PostScript 符号字体乱码 `ð19Þ` 多行公式、`A/B/C/D` 四宫格分栏子图）上易受排版变体干扰，出现局部腰斩或跨栏粘连。
- **模型裁剪与量化内嵌**：提取 MinerU 底层版面检测模型 `DocLayout-YOLO (DocStructBench, 1024×1024, 10 类版面语义)`，剥离仅训练使用的 `one2many` 分支，保留无 NMS 的 YOLOv10 `one2one` 推理头转换为 macOS 14+ `mlprogram` 原生 CoreML 模型，验证与官方 PyTorch 输出 1:1 坐标对齐；经对称 INT8 权重量化（保留 FP16 激活精度）将编译产物 `DocLayoutYOLO.mlmodelc` 压缩至 **`19 MB`**，由 `scripts/build_app.sh` 直接封入 `Vellum.app/Contents/Resources/DocLayoutYOLO.mlmodelc` 并随主包统一代码签名，用户下载单一 `.app` 即拥有完整离线能力，无需 Python、CLI 或联网下载。

### 2. `DocLayoutCoreMLEngine` 整图整表语义配对与混合回退（`Sources/VellumCore/`）
- **悬停范围收敛**：`HoverPeekTargetKind.isHoverPeekEnabled` 严格限定仅对 `.figure`、`.table`、`.equation` 触发悬浮预览，彻底屏蔽 `.reference` 与 `.generic` 弹窗干扰。
- **10 类版面语义组装与边界排斥**：
  - **Figure 整图不拆分**：将子面板引用（如 `Fig. 1a`、`Figs. 5e and 6d`）统一归一至整图编号，自动合并相邻多段图例/图注（`coalesceAdjacentCaptions`）及多子图 `A/B/C/D` 面板框，禁止无图体的纯图注框单独输出。
  - **Table 整表零截断**：将 `table_caption` + `table` 主体 + 紧邻 `table_footnote` 完整合并，同时校验标准表下结构以排除上方独立 `List of symbols` 符号表干扰，杜绝在 `cmidrule` / `midrule` 处截断。
  - **Equation 多行公式与双栏严格隔离**：将 `isolate_formula` 与同栏右对齐 `formula_caption` / `(N)` 标签配对，支持多公式连排切分与左/右栏中线硬隔离，并以 `plain_text`、`title`、`abandon`（页眉页脚、下载水印）作为 `3pt` 排斥边界；若遇 90° 旋转横排页或合成测试位图则无缝回退至 `HoverPeekGeometry` v5.8 几何引擎。

### 3. 零阻塞后台预索引与 15 篇真实学术论文实测
- **零感知预热（`ReaderState+Researcher.swift`）**：打开或热重载 PDF 主线程耗时维持 **`0 ms`**；延迟 `200 ms` 后在 `.utility` 后台队列仅提取文内交叉引用实际指向的目标页，以 `40 ms` 页间节流预建语义缓存。
- **15 篇跨出版商真实论文实测（Elsevier / Nature / Nature Communications / AGU / Wiley / ACS ES&T）**：
  - 覆盖 47 组独立图表/公式目标与 1,558 条被精准抑制的文献/普通链接，**原生 CoreML 直接语义命中率 `95.7%`（混合回退后完整覆盖率 `100%`）**。
  - **预索引命中悬停响应延迟**：**`0.062 ms – 0.112 ms`**（中位 `~0.073 ms`，亚毫秒瞬时弹出）。
  - `VellumTestRunner`（Release）：**17 passed, 0 failed**，Swift 6 Release 全量编译 **0 errors, 0 warnings**。

## 2026-12-19 — Phase 5 (v2.15.0): 10 项弹窗裁剪契约定稿、页眉硬剔除与墨迹白谷公式切分引擎、移除 PDF Binder 与一键 DMG 工具链
### 1. 两项实测裁剪缺陷的根因定位与架构升级
- **Bug 1（页顶表格误包入期刊页眉，如 `Table 2 · Page 10` 混入 `Water Research` 页眉）**：
  - **根因**：旧版在合并 `table_caption + table` 后对重叠比偏小的页眉区域留有豁免余量，且外扩白边时缺乏顶部硬天花板拦截。
  - **修复（`[Q1]` 绝对硬剔除 + `[Q2]` 表注完整保留）**：在 `DocLayoutCoreMLEngine` 建立 `buildHardNoiseExclusions` 与 `hardClipAgainstNoise`，对 `.abandon` 框、竖版页顶页眉（`y >= upMaxY - 58pt`）、页底页码/页脚、外侧竖排下载水印以及审稿稿件连续 `>= 4` 行边缘行号列执行零豁免硬减法，同时完整保留底部 `table_footnote` 与矢量表注（`1 From...` / `Note:` / `*`），排除上方无表题的独立 `List of symbols`。
- **Bug 2（分式分子腰斩与多行连排公式 `Eq. (2)` / `Eq. (19)–(21)` 错位切分）**：
  - **根因**：并非 `DocLayout-YOLO` 神经网络骨干失效，而是后处理组装层存在两处几何盲区——① `PDFSelection.selectionsByLine()` 将分式分子、分数线、分母拆为独立文本行，且旧版误将跨宽分数线当作浮动体分隔细线清零；② Elsevier 等期刊在长公式折行时会将右对齐编号 `(19)` 单独折至公式末行右下方，旧版按锚点对称窗口截取导致漏掉上方公式主体并向下侵入 `Eq. (20)`。
  - **修复（`[Q5]`–`[Q8]` 墨迹连通带 + 纯白谷切分引擎 `assembleEquationsUsingInkBands`）**：在 `1024×1024` 灰度图（`0.3 ms` 内联提取）上构建不可分割水平墨迹带（识别上下 `4.2pt` 内均有墨迹的真实分式横线 `\frac{A}{B}` 并融合 `<= 3.0pt` 分式间隙）；对连排公式组综合评估行间纯白带宽度、右端独立折行编号带（如单独成行的 `(19)` 必为当前公式终止带）与单公式 YOLO 框边界，严格在行间纯白带中点以内切开（零邻行墨迹越界），横向对齐所在栏完整栏宽（双栏跨栏公式与单栏右栏公式基于中缝白带 + 右栏公式体墨迹密度精准分槽并互设跨槽屏障），彻底剔除上方段尾孤行（如 `"Deemer 2012)"`）与下方 `where / with / 式中 / 其中` 参数解释段。

### 2. 其余弹窗确认裁剪契约与功能精简落地
- **`[Q3]` 90° 横排宽表自动摆正直读**：对齐 `PDFPage.draw(with: .cropBox)` 内部自动旋转坐标系，区分横排页旋转边（页眉与页码位于左右外侧 `56pt` 而非上下边，确保宽表底部双行表注零裁切）与竖排页内嵌 LaTeX `sidewaystable`（`ReaderState+Researcher.swift` 自动顺时针旋转摆正）。
- **`[Q4]`、`[Q8]`、`[Q9]`、`[Q10]` 整图长图注、紧凑白边与大尺寸预览卡**：`growFullVectorCaptionRect` 无行数上限捕获完整图注，吸收 Nature 多子图中无独立表题的代码/提示词框子面板并屏蔽图内文本框软排斥；外边距统一收紧为 **`4.5 pt`**；`ContentView.swift` 悬停预览卡上限扩展至阅读窗宽 **`90%`** × 高 **`74%`**。
- **彻底删除 `Manuscript + SI Lossless Binder` 功能**：按指令移除 `Sources/VellumCore/PDFBinderEngine.swift`、`Sources/Vellum/Views/PDFBinderSheetView.swift`，清理 `WorkspaceController`、`VellumApp`（`⇧⌘M` 菜单项）、`CommandPaletteView`（`cmd:pdf-binder`）、`ContentView` sheet 挂载及相关测试，全仓 `PDFBinder / showBinderSheet` 残留符号数为 **`0`**。
- **一键自包含 `.app` 安装与 `.dmg` 打包工具**：新增可执行脚本 `scripts/package_dmg.sh`（支持全量构建或 `--skip-build` 3 秒同步 `/Applications/Vellum.app` 并生成含 `/Applications` 拖拽软链与 SHA256 校验的 UDZO 压缩镜像）。

### 3. 15 篇跨学科真实学术论文目视巡检与回归验证
- 覆盖 **15 篇真实学术 PDF**（`Casagli 2021` 含第 6 页 90° 横排宽表 `Table 3`、`Nordio 2024` 页顶表与连排跨栏/单栏公式、`RWQM1`、`PCLake`、`ASM`、`ADM1`、`Lei 2025` 多面板长图注、`Nature 2025 TextGrad`、`Wang 2026 AutoWWTP`、`Miao 2026 Paper2Agent`、`Henderson 2024`、`Shi 2025` 19 组密集双栏公式、`Holgerson 2022` 底色表含表注、`Biochar DFT`、`Ni-Fe/CaO Pyrolysis`）逐张导出 PNG 并完成目视核验。
- **构建与测试结果**：Swift 6 Release 编译 **`0 errors, 0 warnings`**；`VellumTestRunner` **`17 passed, 0 failed`**（新增 `Phase5/CroppingTenUserRulesHeaderEquationAndLandscape` 自动化回归测试，预索引热命中 `0.043 ms`）；自包含单包 `tmp/build/Vellum.app`（**`26 MB`**，内含 `7.5 MB` 原生可执行文件 + `19 MB` `DocLayoutYOLO.mlmodelc`）通过 `codesign --verify --deep --strict` 严格校验。

---

## 2026-12-19 — Phase 6 (v2.16.0): MinerU 矢量流几何吸附双核、300 DPI 超清渲染、多图/多表/混合九宫格并列预览与 GitHub 远端同步修复
### 1. MinerU 内核体积评估与双核融合架构（`DocLayoutCoreMLEngine.swift`）
- **MinerU 三代内核量化对比**：
  1. `MinerU Classic / 2.0`：`DocLayout-YOLO (DocStructBench)` INT8 CoreML（`19 MB`）+ `magic-pdf`/`docvortex` PDF 矢量与文本块几何吸附后处理内核（`< 0.2 MB` 原生代码）→ 整包 `Vellum.app` 仅 **`~26 MB`**（DMG/ZIP **`17 MB`**）；
  2. `PP-DocLayout-L (RT-DETR)`：INT8 CoreML 约 `34 MB` → 整包约 `45 MB`；
  3. `MinerU 2.5 (1.2B VLM)`：Q8/BF16 权重达 `777 MB – 2.33 GB`，不适合塞入轻量原生阅读器单包。
- **原生移植 MinerU 矢量流与分栏文本行吸附内核**：
  - **双栏中缝 `PDFSelection` 硬切分与同行拼接**（`extractPDFTextLines`）：解决 PDFKit 将左栏图注（如 `Fig. 2. Total COD...`）与右栏同高正文合并为跨页宽行后被宽度过滤丢弃、导致图注左右边缘被裁切的根因。
  - **漏检图注矢量补全与段落折行伪图注守卫**（`synthesizeMissingVectorCaptions` + `isMidParagraphWrappedReference`）：即使神经网络将图注误判为 `plain_text` 亦能从矢量文本流完整恢复满栏多行图注并剥离 `softExclusions` 阻挡；同时精准拦截正文段落内恰好折到行首的交叉引用（如 `...reported in\nFig. 2. The selected days...`）。
  - **`CGPDFScanner` 原生内容流图元吸附与 `12.5 pt` 呼吸留白**：直接扫描 PDF 页面 `Do`（`Image` / `Form` XObject）与矢量绘图路径（`m/l/c/re + S/f/B`）及邻近坐标轴刻度文本，以矢量必含框锚定像素修边，为图表赋予 **`12.5 pt`** 舒适呼吸留白（公式 `8.0 pt` 白谷中点限幅），同时加固内存页面缓存键防止回收指针碰撞。

### 2. 300 DPI 超清渲染、多图/多表/混合九宫格并列（一行最多 3 个）与点击跳转修复
- **印刷级 300 DPI 采样（`ReaderState+Researcher.swift`）**：解除旧版 `1120 px`（`~134 DPI`）像素封顶，提升至 **`300 DPI`（`4.17×`，单卡长边上限 `3400 px`、多图子卡上限 `2400 px`）**，启用高质量插值与亚像素字体平滑。
- **多图 / 多表 / 混合多引用解析与跨页自适应多行网格（`HoverPeekGeometry.swift` + `VellumPDFView.swift` + `ContentView.swift`）**：
  - `internalLinkHit` 扩展为左右双向 `±88 pt` 采样 + 跨行首尾拼接 + 同短语兄弟 `PDFAnnotation` 目标页收集。
  - `HoverPeekLinkClassifier.classifyMulti` 支持 `Figs. 2–4`、`Fig. 2 and 4`、`Tables 1–3`、`Tables I–III`、`Equations (2) and (3)`、`Fig. 2 and Table 1`、`图 2–4 和表 1` 等区间、列表与跨类混合语法（词边界负向前瞻防吞首字母，同图子面板如 `Fig. 2a–c` 自动去重为 1 张整图，有正文词隔开的独立分句绝不误合并）。
  - `HoverPeekOverlayCard` 按 `partitionGridRows(maxPerRow: 3)` 严格执行**一行最多排 3 个、4 项及以上自动上下多行匀称排布**（`1×2`、`1×3`、`2×2`、`3+2`、`3+3`、`3×3`），彻底移除右上角 `Click to jump` 文字。
- **100% 可靠正文链接点击跳转**：`InteractivePDFView.mouseUp` 检测原生 `PDFView` 未发生跳页/滚动（如 `-3.5 pt` 边缘容差点击、`/XYZ null` `Inf/NaN` 目标点或重叠高亮拦截）时，自动净化坐标并调用 `go(to:)` 直达目标页。
- **GitHub 远端历史冲突修复与三语文档同步**：`scripts/publish_github_release.sh` 升级 `--force` 同步 `cigit-zgy/vellum` 的 `main` 分支与 `v2.16.0` 标签；英文默认 `README.md`、简体中文 `docs/README.zh-CN.md`、日文 `docs/README.ja.md` 及 `docs/RELEASE_NOTES_v2.16.0.md` 全量对齐 `v2.16.0`；`VellumTestRunner` **`18 / 18` 全部通过**，Release 编译 **`0 errors, 0 warnings`**。

## 2026-12-20 — `skill-zgy` 目录治理收敛（v1 契约验收）

- **标准七目录对齐**：引入 `AGENTS.md`（`<!-- skill-zgy-layout: v1 -->`），登记 `Package.swift`、`Sources`、`LICENSE`、`.build`、`.swiftpm` 五项根目录授权例外；`Tests/` 统一为小写 `tests/`，`DEV_DIARY.md` 归入 `docs/DEV_DIARY.md`，`docs/assets/*.svg` 归入 `assets/branding/`，构建输出统一收拢至 `tmp/build/`，补齐 `00_archive/` 与 `references/`。
- **过程资产无损入库**：将历史 `assets/local-site/worklog/*`（5 张日卡）与 `assets/logs/2612/*`（15 份运行日志）全量迁入 `docs/worklog/` 与 `docs/logs/2612/` 并补齐 `261219`、`261220` 记录，永久纳入版本库追踪。

## 2026-12-20 — Wave 1–3：全仓三轮架构瘦身、直立几何内核与数量级加速（`33 / 33` 形式化验证）

- **全仓结构性瘦身（`-27.76%`）**：跨三轮独立工作树重构将全仓 `Sources/` 从 `21,860` 行净减 `6,068` 行至 `15,792` 行（零分号压行、`0` 编译警告），完整确立 `VellumCore` 单一真相源内核。
- **核心性能与正确性跃迁**：
  - Wave 1：确立 `UprightPageSpace` 双射坐标系与 `DocLayoutCoreMLEngine` 并发单飞锁、`vImage` 灰度加速与 $O(1)$ 锚点路由（跨页定位 `9.2×` 提速）。
  - Wave 2：零回溯 UTF-16 `ResearchDocumentIndexer`（百页 `2.64 ms`，`14.5×` 提速）、$O(1)$ 单页跳转（`993×`–`1026×` 提速）、失败闭合原子落盘沙箱与显式阅读器状态流转机。
  - Wave 3：预索引 `OutlineSyncIndex`（`32.5×`）、不可变二分 `PageDragLayoutIndex`（`196.7×`）、零分配 UTF-8 `PreparedCommandPaletteCatalog`（`21.5×`）、直立几何投稿预检/视觉差分与双盲导出原地等长 `/Producer` 指纹抹除。

## 2026-12-21 — Phase 10–11：原生 PSD 复合解码、Finder Quick Look 双扩展与零外部依赖压缩归档引擎（`35 / 35`）

- **纯 Swift 原生 PSD 复合解码器（`PSDCompositeDecoder`）**：严格遵循 Adobe PSD 规范解析有符号 `int16 layerCount`（`layerCount >= 0` 时第 4 通道及后续通道按保存选区蒙版处理，根治 macOS `ImageIO` 误作预乘 Alpha 导致人像主体镂空的系统级缺陷；`layerCount < 0` 按真实透明通道合成），补齐 `8BIM 0x03ED` 印刷级 DPI 提取、sRGB 归一化、Fit-to-Window 视口几何与侧边栏资产缩略图卡片。
- **Finder 原生 Quick Look 预览与缩略图双扩展**：内嵌沙盒化 `VellumQuickLookPreview.appex` 与 `VellumQuickLookThumbnail.appex` 至 `Contents/PlugIns/` 并实施分层独立签名（避免 `--deep` 覆盖 `.appex` 沙盒 entitlements），将 `com.adobe.photoshop-image` 声明于 `public.composite-content` + `public.data` 下，彻底打通 Finder 空格预览与图标缩略图。
- **零外部依赖科研压缩与多格式归档引擎（`VellumCompressionEngine` + `CompressionSheetView`，`⌥⌘C`）**：
  - **PDF 四档瘦身**：无损结构重组、`300 DPI` 投稿级、`150 DPI` 审稿级、`96 DPI` 轻量级（原生 `QuartzFilter` + 单调不膨胀守卫 + 可选元数据擦除）。
  - **PSD / 光栅插图压缩**：纯 Swift 确定性 256 色 RGBA Median-Cut **PNG8** 量化器（保留 `PLTE`/`tRNS` 半透明表、`pHYs` DPI 块与自适应扫描线滤波，多通道 PSD 实测缩减 `98.8%`）、无损 **LZW-TIFF**、32-bit PNG、硬件 **HEIC/JPEG** 与单页物理 DPI 论文插图 PDF。
  - **SVG 矢量无损精简与进程内归档打包**：几何属性坐标精简且严格保护 `<text>` 原文；基于系统 `libcompression` 进程内生成 PKZIP 2.0（`.zip`）与 POSIX `ustar`（`.tar.gz` / `.tar.xz`），内置 Zip-Slip 路径消毒，外部 `/usr/bin/unzip -t` 与 `/usr/bin/tar` 交叉校验及 **`35 / 35`** 形式化测试全部通过。
