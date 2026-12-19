# Vellum 版面推理与悬停预览核心形式化不变量契约

本文档作为 `Sources/VellumCore/HoverPeekGeometry.swift` 与 `Sources/VellumCore/DocLayoutCoreMLEngine.swift` 的单一架构契约，记录坐标系变换、裁剪边界、并发缓存与跨页路由的形式化不变量，并由 `tests/VellumCoreTests/ArchitectureInvariantTests.swift`（`Phase7`）持续自动化验证。

## 1. 坐标系双射与面积守恒（`UprightPageSpace`）

- **定义**：设 PDF 页面原始 `.cropBox` 为 $B = [x_0, x_0 + W] \times [y_0, y_0 + H]$（$W, H > 0$），页面旋转角 $\theta \equiv 90k \pmod{360} \in \{0, 90, 180, 270\}$，直立显示空间画布为 $U_\theta = [0, W_\theta] \times [0, H_\theta]$（与 `PDFPage.draw(with: .cropBox, to:)` 输出画布严格同构）。
- **不变量**：
  1. **包含性**：$\forall R \subseteq B,\ \text{toUpright}(R) \subseteq U_\theta$。
  2. **面积守恒**：$\text{Area}(\text{toUpright}(R)) = \text{Area}(R)$。
  3. **严格对合逆（双射）**：$\text{toRaw}(\text{toUpright}(R)) = R$，$\text{pointToRaw}(\text{pointToUpright}(p)) = p$。
- **已根治反例**：当 $x_0 \neq 0 \lor y_0 \neq 0$ 且 $\theta = 0$ 时，`PDFPage.draw(with: .cropBox)` 已内置 $(-x_0, -y_0)$ 平移；禁止在渲染上下文重复叠加 `translateBy(x: -minX, y: -minY)`。

## 2. 页面沙箱闭合与有限性（`HoverPeekGeometry`）

- **成立条件**：任意合法页面包围盒 $B$（$W, H > 1$）与任意目标点 $p \in \mathbb{R}^2 \cup \{\text{nil}, \text{NaN}, \pm\infty\}$。
- **不变量**：输出 $C = \text{cropRect}$ 恒满足 $C.\text{isFinite} \land C.\text{width} > 0 \land C.\text{height} > 0 \land C \subseteq U_\theta$，`focusRatioFromTop` $\in [0, 1]$，`displayRotationDegrees` $\in \{0, 90, 180, 270\}$。

## 3. 硬噪声隔离与矢量锚点单调包含（`finalizeFloatRect`）

- **不变量**：
  1. 页眉、页脚、独立页码与侧边旋转水印构成的 `hardExclusions` 在核心浮动体外部被严格裁除。
  2. 经硬噪声裁剪后的矢量必含核 `safeMustContain`（图注、表注、表注脚、坐标轴矢量框）满足单调包含 $C \supseteq \text{safeMustContain}$，且在屏障允许范围内向外扩展呼吸留白（图表默认 `12.5 pt`，独立公式默认 `8.0 pt`）。

## 4. 多图表并列网格双射与容量上界（`partitionGridRows`）

- **成立条件**：项数 $N \ge 1$，单行上限 $K \ge 1$（默认 $K = 3$）。
- **不变量**：输出行序列 $R_1, \dots, R_m$ 满足 $\text{concat}(R_1, \dots, R_m) = [0, 1, \dots, N-1]$（严格保序无遗漏无重复），且 $\forall j,\ 1 \le |R_j| \le K$。

## 5. 引用解析幂等性与整图归一（`HoverPeekLinkClassifier`）

- **不变量**：
  1. 子图后缀剥离满足幂等律：`stripSubpanelSuffix(stripSubpanelSuffix(s)) == stripSubpanelSuffix(s)`。
  2. 多引用解析 `classifyMulti` 输出的 `enabledItems` 严格去重、不含四位年份（`19xx`/`20xx`）、不含参考文献或普通链接，且总数不超过 `maxSimultaneousItems`。

## 6. 单飞并发等价性与缓存键完备性（`DocLayoutCoreMLEngine`）

- **不变量**：
  1. 缓存键完整编码 `(documentIdentity, pageIdentity, pageIndex, cropBoxOriginAndSize, characterCount, normalizedRotation)`；页面旋转或结构变更后自动失配旧缓存。
  2. 每页计算锁采用引用计数单飞机制（`InflightLock.waiters` 在 `cacheLock` 保护下增减，仅当 `waiters == 0` 时回收槽位），保证 $N$ 线程并发请求同一未缓存页时只执行一次推理且返回完全一致的几何结果。
  3. 文档级锚点路由（`DocumentAnchorIndex`）以预编译行首图注/表注与右端公式编号规则建立 $O(1)$ 页码映射，跨页解析直接命定义页，跳过正文内联提及页的无谓推理。

## 7. 外置配置契约（`HoverPeekConfig`）

支持通过 `~/.config/vellum/config.json`（或 `$XDG_CONFIG_HOME/vellum/config.json`）及环境变量覆盖，所有非法、越界、`NaN` 或损坏输入均按失败闭合（Fail-Closed）钳制回安全区间：

| 配置字段 | 环境变量 | 默认值 | 合法闭合区间 |
| --- | --- | --- | --- |
| `maxSimultaneousItems` | `VELLUM_HOVER_MAX_ITEMS` | `9` | `1...12` |
| `maxGridColumns` | `VELLUM_HOVER_GRID_COLS` | `3` | `1...6` |
| `floatBreathingMarginPts` | `VELLUM_FLOAT_MARGIN_PTS` | `12.5` | `0.0...36.0` |
| `equationBreathingMarginPts` | `VELLUM_EQ_MARGIN_PTS` | `8.0` | `0.0...24.0` |
| `renderDPI` | `VELLUM_HOVER_DPI` | `300.0` | `144.0...600.0` |
| `maxCachedPages` | `VELLUM_LAYOUT_CACHE_LIMIT` | `256` | `16...2048` |
| `computeUnitsPolicy` | `VELLUM_COREML_UNITS` | `auto` | `auto` / `all` / `cpuAndGPU` / `cpuOnly` |
