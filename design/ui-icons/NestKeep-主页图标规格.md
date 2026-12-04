# 巢记 · 主页图标规格（v1）

> 对象：原生端 `nestkeep`（SwiftUI，iOS 15+）主页 =「详情」Tab（`TransactionsView`）+ 底部导航（`MainTabView`）
> 生成器：`design/ui-icons/gen_icons.py`（几何参数化，改一个数字即可重出全套）
> 状态：**v1 已落地（2026-12-04）** —— 三处语义修正与 E1-a 方案已确认并执行，资源已装入 `Assets.xcassets/HomeIcons/`，代码见 §7.5「实际改动记录」。

---

## 0 结论（先看这五条）

1. **15 枚全部自绘矢量**，24×24pt 画布、统一 2.0pt 线宽、圆头端点 / 圆角接头，覆盖原来 14 处 SF Symbols 引用点。
2. **一源多尺寸**：单张 PDF + `preserves-vector-representation`，22 / 18 / 16pt 任意缩放不糊，不需要 1x/2x/3x 三套位图。
3. **落地零工程改造**：`Assets.xcassets` 是整目录引用，新增 imageset **不需要重跑 `gen_pbxproj.py`**。
4. **云同步只自绘 3 态**，「同步中」保留系统 `arrow.triangle.2.circlepath` —— 理由见 §4 例外 E1，这是有依据的取舍，不是偷懒。
5. **墨量已配平**：四个轮廓密集的（钱包 / 齿轮 / 相机 / 日历）按光学尺寸各收 6%，避免底栏出现「重-轻-重」的节奏断裂。

---

## 1 硬规格

| 项 | 值 | 依据 |
|---|---|---|
| 画布 | 24×24 pt | iOS Tab Bar 图标基准框；22/18/16 三档都能整除缩放 |
| 描边外沿 | 2.0 – 22.0 pt | 四边各留 ≥2pt 空白，圆头端点不会越界（路径本身落在 3–21） |
| 线宽 | **2.0 pt**（加号 2.6 pt） | 见下方推导 |
| 端点 | 圆头 `round cap` | 与 iOS 视觉语言一致；避免细线在 14pt 下出现方角断点 |
| 接头 | 圆角 `round join` | 同上 |
| 最小内孔 | ≥ 3.0 pt 直径 | 低于此值在 18pt 显示时会糊成实心（齿轮中心孔取 5.7pt） |
| 最小线间距 | ≥ 2.4 pt | = 1.2× 线宽；低于此值两条线在模糊后并成一条 |
| 颜色 | 纯黑描边、透明底 | 资源按 Template 渲染，实际颜色由 `foregroundColor` 决定 |
| 墨量占比 | 15 – 29% | 线性图标的可接受区间，见 §5 |

### 为什么线宽是 2.0 而不是 1.5

线宽在缩放后视觉值会变，唯一能同时覆盖两档显示尺寸的解是 2.0：

| 显示尺寸 | 缩放比 | 视觉线宽 | 落入区间 |
|---|---|---|---|
| 22pt（底栏） | 0.917 | 1.83 pt | 1.5–2.0 ✅ |
| 18pt（入口 / 顶栏） | 0.750 | 1.50 pt | 1.5–1.8 ✅ |
| 14pt（下限） | 0.583 | 1.17 pt | 已偏细，不推荐再小 ⚠️ |

- 定 1.5 → 22pt 显示只有 1.38pt，底栏会显虚；
- 定 2.4 → 18pt 显示 1.80pt，云和放大镜会糊成一团黑。
- 2.0 是唯一让两档都落在舒适区间的取值，因此**不需要为两个尺寸各出一套 optical size 源文件**。

### 为什么加号单独 2.6

加号压在 42pt 渐变实心圆钮上，底色会「吃掉」线条的视觉重量（同时对比度最低）。2.6 在 24pt 画布下显示到 26pt 时视觉 2.82pt，才能在白与主色之间撑住。其余 11 枚一律 2.0，不参与这条例外。

---

## 2 图标清单与尺寸映射

### A 组 · 底部 Tab 栏（5 枚，显示 22pt）

| 资源名 | 语义 | 画布占用 | 墨量 | 替换的 SF Symbol |
|---|---|---|---|---|
| `tab-detail` | 账单明细（圆点 + 三行） | 18.0 × 13.2 | 15.8% | `list.bullet` |
| `tab-accounts` | 钱包（主体 + 扣袋 + 扣） | 19.7 × 14.6 | 25.3% | `creditcard` |
| `tab-add` | 记一笔（等长十字，2.6 线宽） | 18.3 × 18.3 | 14.8% | `plus` |
| `tab-statistics` | 统计（三柱 + 基线） | 18.1 × 17.1 | 17.1% | `chart.pie` |
| `tab-settings` | 设置（8 齿齿轮） | 17.5 × 17.3 | 25.8% | `gearshape` |

两处语义修正，请重点确认：

- **`creditcard` → 钱包**：账户里除银行卡还有现金、余额、投资，「卡」把语义收窄了。
- **`chart.pie` → 柱状**：饼图在 22pt 下扇区边界会糊，柱子在任何尺寸都能读出「统计」；同时也更符合账单页「按月对比」的实际用途。
- **`gearshape` → 8 齿齿轮（非 6 齿）**：先试过 6 齿，22pt 下读作「花瓣」；8 齿 / 齿顶半角 9.5° 是仍能读出齿轮的下限。

### B 组 · 首页功能入口与顶栏（6 枚，显示 18pt）

| 资源名 | 语义 | 画布占用 | 墨量 | 替换的 SF Symbol |
|---|---|---|---|---|
| `fn-ai-scan` | AI 识图（相机） | 19.7 × 16.5 | 28.0% | `camera.fill` |
| `fn-voice` | 语音记账（麦克风） | 12.7 × 17.5 | 18.2% | `mic.fill` |
| `fn-calendar` | 日历 | 18.8 × 18.2 | 28.9% | `calendar` |
| `sync-cloud` | 未同步（裸云） | 19.2 × 12.4 | 15.2% | `icloud` |
| `sync-cloud-check` | 同步成功 | 19.2 × 12.4 | 18.5% | `checkmark.icloud` |
| `sync-cloud-alert` | 同步失败 | 19.2 × 12.4 | 17.1% | `exclamationmark.icloud` |

### C 组 · 工具与汇总卡控件（4 枚，显示 17–20pt）

| 资源名 | 语义 | 画布占用 | 墨量 | 替换的 SF Symbol |
|---|---|---|---|---|
| `fn-search` | 搜索（放大镜） | 16.8 × 16.7 | 14.9% | `magnifyingglass`（首页 17pt / 列表页 20pt） |
| `fn-photo` | 换背景图（相框 + 山 + 太阳） | 20.3 × 15.2 | 28.5% | `photo.on.rectangle`（19pt） |
| `card-eye` | 显示金额（杏形眼睑 + 实心瞳孔） | 19.8 × 14.3 | 18.8% | `eye.fill`（18pt） |
| `card-eye-off` | 隐藏金额（眼睑在斜线处断开） | 19.7 × 16.8 | 21.8% | `eye.slash.fill`（18pt） |

`card-eye-off` 的做法值得记一笔：模板图是**单色 alpha**，没法像矢量编辑那样「用背景色描边遮住斜线」，所以眼睑是在斜线穿过处**真断开**的 —— 用 `split_at_cut()` 按「点到斜线距离 < 2.1pt」切掉一段。keepout 实测 2.0 会黏、2.4 以上眼形散架，2.1 是临界点。

### 尺寸映射总表

| 位置 | 显示尺寸 | 视觉线宽 | 代码位置 |
|---|---|---|---|
| 底栏图标 | 22 × 22 | 1.83 | `MainTabView.swift` L288 |
| 中央加号 | 26 × 26 | 2.82 | `MainTabView.swift` L308 |
| AI / 语音入口 | 18 × 18 | 1.50 | `TransactionsView.swift` L1482 |
| 顶栏日历 | 18 × 18 | 1.50 | `TransactionsView.swift` L1383 |
| 云同步状态 | 18 × 18 | 1.50 | `TransactionsView.swift` L1408 |
| 首页搜索入口 | 17 × 17 | 1.42 | `TransactionsView.swift` L1085 |
| 列表页搜索框 | 20 × 20 | 1.67 | `TransactionsView.swift` L1911 |
| 金额显隐眼睛 | 18 × 18 | 1.50 | `TransactionsView.swift` L1539 |
| 换背景图 | 19 × 19 | 1.58 | `TransactionsView.swift` L1615 |

> 若觉得底栏偏大，**统一降到 20pt 即可**（墨迹 15.9，等效原 SF 18pt），矢量源不用重出。

---

## 3 家族同源规则

以下五项是这套图标的「宪法」，新增图标必须遵守，否则一眼看出是外来的：

| 要素 | 规定 |
|---|---|
| 线宽 | 2.0pt（唯一例外：加号 2.6） |
| 端点 / 接头 | 一律圆头、圆角 |
| 圆角半径 | 矩形类元素 r = 2.2 – 3.4pt（随尺寸递增）；不使用直角 |
| 留白率 | 图形占画布 70 – 82%，四边 ≥2pt |
| 光源 / 立体感 | 无。纯平面单色，不加渐变、不加阴影、不加高光 |
| 透视 | 正视，无等距、无投影 |

**可辨识性下限**：把图标缩到目标尺寸的 75% 并涂黑看剪影。本套的验收结果是 14pt 时 12 枚仍全部可辨（见 `preview/sheet-*.png` 第 3 块）。

**光学尺寸补偿**（这条最容易漏）：轮廓密集的图标（周长/面积比高）在同一画布下会显重。本套对钱包、齿轮、相机、日历四枚各收 6%，用「画得小一点」换「看起来一样重」。墨量数据见 §5。

---

## 4 状态矩阵

### 底栏

| 状态 | 表现 | 说明 |
|---|---|---|
| 未选中 | 次级灰 `Color.secondary` | 不换形，只换色，避免点击时图形跳动 |
| 选中 | 主色 `Theme.brand` | 跟随 6 套主题（松石/深海/暮紫/落日/薄荷/石墨） |
| 按下 | 系统 `.plain` 无反馈 | 保持现状；如需反馈建议整块 0.92 缩放而非改色 |
| 加号 | 白 + 主色渐变底 42×42 | 长按弹快捷菜单的交互不变 |

### 云同步（4 态）

| 态 | 图标 | 颜色 |
|---|---|---|
| 未同步过 | `sync-cloud` | `HomePalette.ink` |
| 同步成功 | `sync-cloud-check` | `HomePalette.ink` |
| 同步失败 | `sync-cloud-alert` | 橙 `#FF9500` |
| 同步中 | **`arrow.triangle.2.circlepath`（系统）** | `Theme.brand` + 旋转 |

**例外 E1 —— 为什么「同步中」不自绘：**

旋转态要求图形**旋转对称**，云形不满足：任何「云 + 角标」构型整体旋转后，云会歪着转，视觉上像卡住了。而循环箭头本身就是旋转对称的，旋转动作即是语义，这是全平台最强的「进行中」信号。硬做自绘反而更差。

若一定要统一，替代方案（二选一，我按你的选择出）：

- **E1-a（推荐）**：保留系统循环箭头，只把颜色统一为主色 —— 即当前方案；
- **E1-b**：自绘「云 + 3/4 弧箭头」，**取消整体旋转**，改为整钮 opacity 0.65↔1.0 的 1.2s 脉冲。代价：失去「转动」这一最强的进行中隐喻。

---

## 5 墨量数据（配平依据）

墨量 = 描边覆盖面积 / 画布面积。线性图标的合理区间是 15–30%，超过 32% 会显「实心」，低于 13% 会显「虚」。

| 图标 | 墨量 | 备注 |
|---|---|---|
| `tab-detail` | 15.8% | 偏轻，但三行横向铺满，视觉上被宽度补回 |
| `tab-add` | 14.8% | 轻是设计意图（十字本身细），靠 2.6 线宽补 |
| `tab-statistics` | 17.1% | — |
| `tab-settings` | 25.8% | 齿轮形状决定，已是 8 齿方案的收益后值 |
| `tab-accounts` | 25.3% | 已收 6% |
| `fn-search` | 14.9% | — |
| `fn-voice` | 18.2% | 已从 12.1pt 加宽到 12.7pt 外廓 |
| `fn-ai-scan` | 28.0% | 已收 6% |
| `fn-calendar` | 28.9% | 全家最密（外框+表头+挂钩+三点），已收 6% |
| `sync-cloud` / `-check` / `-alert` | 15.2 / 18.5 / 17.1% | 云形天然轻，属正常 |
| `card-eye` / `card-eye-off` | 18.8 / 21.8% | 断开后的眼睑周长变短，比闭合版低 3% |
| `fn-photo` | 28.5% | 相框 + 山 + 太阳，与日历同属密集轮廓 |

极差 14.9–28.9。这个跨度对线性图标是正常的（周长决定墨量，齿轮和云的周长本就差一倍），已用光学尺寸补偿而非改线宽 —— **改线宽会造成粗细不一致，比墨量不均更明显**。

---

## 6 资源与命名

### 命名规范

`<组前缀>-<语义>[-<状态>]`

- `tab-` 底栏；`fn-` 功能入口与工具；`sync-` 同步状态；`card-` 汇总卡控件
- 全部小写 + 连字符，无数字序号（序号会在增删时错位）
- 状态后缀：`-check` / `-alert` / `-off`（后缀式追加，保持前缀可被整体检索）

### 目录树（已生成，可直接并入）

```
Assets/HomeIcons/
├── Contents.json
├── tab-detail.imageset/
│   ├── Contents.json
│   └── tab-detail.pdf
├── tab-accounts.imageset/  ...
└── （共 15 个 imageset）
```

并入方式：把 `HomeIcons` 整个文件夹拷进 `ios-app/NestKeep/Assets.xcassets/`。
`Assets.xcassets` 在 `gen_pbxproj.py` 里是整目录引用（L46 `ASSET_CATALOG`），**新增 imageset 不需要重跑生成脚本**。

### Contents.json 的两个关键字段

```json
"properties": {
  "preserves-vector-representation": true,
  "template-rendering-intent": "template"
}
```

- `preserves-vector-representation`：不勾选就退化成「按 1x 渲染后拉伸」，放大必糊 —— 这是 PDF 图标最常见的翻车点；
- `template-rendering-intent`：让图片忽略自身颜色、只取 alpha，由 SwiftUI 染色。**没有它，暗色模式下图标会是黑的**。

---

## 7 落地清单（已执行，2026-12-04）

### 7.1 统一取用方法（已加入 `Core/UI.swift` L245–268）

在 `Core/UI.swift` 加一个扩展，避免 12 处各写一遍 `.renderingMode(.template).resizable()...`：

```swift
extension Image {
    /// 自绘图标统一取用：模板染色 + 矢量等比缩放
    static func homeIcon(_ name: String, size: CGFloat) -> some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
    }
}
```

调用：`Image.homeIcon("tab-detail", size: 22).foregroundColor(...)`

### 7.2 逐文件改动（行号为改动前，供回溯；实际执行结果见 7.5）

| 文件 | 行 | 现状 | 改为 |
|---|---|---|---|
| `Views/MainTabView.swift` | 21–30 | `var icon: String` 返回 SF 名 | 返回资源名（`"tab-detail"` 等） |
| `Views/MainTabView.swift` | 285–286 | `Image(systemName: tab.icon).font(.system(size: 20, weight: .medium))` | `Image.homeIcon(tab.icon, size: 22)` |
| `Views/MainTabView.swift` | 303–305 | `Image(systemName: "plus").font(.system(size: 22, weight: .semibold))` | `Image.homeIcon("tab-add", size: 26)` |
| `Views/TransactionsView.swift` | 1382–1385 | `Image(systemName: icon).font(.system(size: 15, weight: .medium))` | `Image.homeIcon(icon, size: 18)` |
| `Views/TransactionsView.swift` | 1403–1404 | `Image(systemName: syncStatusIcon).font(.system(size: 16, weight: .medium))` | `Image(systemName: syncStatusIcon)` 保留给旋转态，其余走 `homeIcon(_, size: 18)` |
| `Views/TransactionsView.swift` | 1423–1429 | `syncStatusIcon` 返回 4 个 SF 名 | 前 3 个改为资源名，同步中仍返回 `arrow.triangle.2.circlepath` |
| `Views/TransactionsView.swift` | 1457 | `entryButton(title: "AI 识图", icon: "camera.fill")` | `icon: "fn-ai-scan"` |
| `Views/TransactionsView.swift` | 1460 | `entryButton(title: "语音记账", icon: "mic.fill")` | `icon: "fn-voice"` |
| `Views/TransactionsView.swift` | 1471–1476 | `Image(systemName: icon).font(.system(size: 15, weight: .semibold))` | `Image.homeIcon(icon, size: 18)` |

### 7.3 布局影响（已处理）

底栏按钮高度 44pt，内容是 `图标 + spacing + 10pt 文字`。原图标为 20pt 字号（字形约 14pt）；改后图标 22pt，总高 22+2+12 = 36 < 44，**不会裁切**。已把 `VStack(spacing: 3)` 改为 `spacing: 2` 抵消图标变大带来的重心上移，栏高不变。

### 7.4 验证步骤（装到真机后逐条过）

1. 亮色 / 暗色各截一张底栏，确认图标被染色（暗色下若是黑块 = `template-rendering-intent` 没生效）；
2. 切 6 套主题（松石/深海/暮紫/落日/薄荷/石墨），确认选中态跟着变、未选中态仍是次级灰；
3. 手动触发一次同步，确认「循环箭头 → 云+对勾」的切换没有整圈回转；
4. 断网触发一次同步失败，确认橙色感叹号云出现；
5. Xcode 里点开任一 PDF，右侧属性检查器应勾选 `Preserve Vector Data`（对应 `preserves-vector-representation`）；
6. 齿轮与日历在 22pt 下的实际观感 —— 这两枚是墨量最高的，若觉得偏重，把 `tab-settings` 降到 20pt 显示即可，矢量源不用重出。

### 7.5 实际改动记录（2026-12-04 已执行）

| 文件 | 当前行 | 改动 |
|---|---|---|
| `Core/UI.swift` | 245–268 | 新增 `extension Image { static func homeIcon(_:size:) }` |
| `Views/MainTabView.swift` | 21–32 | `MainTab.icon` 由 SF 名改为资源名 |
| `Views/MainTabView.swift` | 286–291 | 底栏图标 `Image(systemName:).font(20)` → `Image.homeIcon(_, 22)`，`spacing 3 → 2` |
| `Views/MainTabView.swift` | 305–310 | 加号 `Image(systemName: "plus").font(22)` → `Image.homeIcon("tab-add", 26)` |
| `Views/TransactionsView.swift` | 1357 | 顶栏日历入参 `"calendar"` → `"fn-calendar"` |
| `Views/TransactionsView.swift` | 1382–1384 | `iconBarButton` 图标 → `homeIcon(_, 18)` |
| `Views/TransactionsView.swift` | 1406–1416 | `syncBarButton` 改 `Group`：三态自绘云 / 同步中系统箭头 |
| `Views/TransactionsView.swift` | 1433–1439 | `syncStatusIcon` → `syncStatusAssetName`（返回 `String?`，nil = 同步中） |
| `Views/TransactionsView.swift` | 1467 / 1470 | `camera.fill` / `mic.fill` → `fn-ai-scan` / `fn-voice` |
| `Views/TransactionsView.swift` | 1481–1483 | `entryButton` 图标 → `homeIcon(_, 18)` |
| `Views/TransactionsView.swift` | 1083–1087 | 首页搜索入口 → `homeIcon("fn-search", 17)` |
| `Views/TransactionsView.swift` | 1909–1911 | 列表页搜索框 → `homeIcon("fn-search", 20)` |
| `Views/TransactionsView.swift` | 1537–1541 | 金额显隐 → `homeIcon("card-eye-off"/"card-eye", 18)` |
| `Views/TransactionsView.swift` | 1613–1620 | 换背景图 → `homeIcon("fn-photo", 19)` |

顺带修掉一个既有小问题：原实现的 `.rotationEffect` 挂在整张图上，同步结束时云图标会跟着「回转 360°」——虽然起止角度相同，但 0.2s 内的一次整圈肉眼可见。现把旋转移进「同步中」分支，云不再参与旋转。

未提交、未推送到远端。**推 `native-ios-app` 分支会触发 CI 自动出 Release**，需你明确同意后再动。

---

## 8 未做（不在 v1 范围）

| 项 | 原因 | 建议 |
|---|---|---|
| 筛选 / 排序 `line.3.horizontal.decrease.circle` | 系统级语义清晰，且是圆形描边包点阵，自绘收益低 | 保留 SF |
| 清空 `xmark.circle.fill`、返回 `chevron.*` | 系统级语义，自绘会失去手势联想 | 不动 |
| 分类 / 账户图标（`CategoryIconCatalog`） | 是另一套 80+ 枚的系统 | 单独排期，规则可复用本规格 §3 |

---

## 9 复现与修改

```bash
cd design/ui-icons
python gen_icons.py     # 重出 SVG / PDF / 对照图
python gen_assets.py    # 重出 Assets/HomeIcons 目录树
python zoom.py          # 单枚 5× 体检图
python weight.py        # 同尺寸并排重量校验条
```

- 全局线宽、画布尺寸在 `gen_icons.py` 顶部 `STROKE` / `CANVAS`；
- 单个图标的几何在 `build_icons()` 里，每枚都有注释说明取值理由；
- 本机 Python：`C:/Python314/python.exe`（依赖仅 Pillow）。

---

**版本**：v1 · 2026-12-04
**来源**：全部为原创几何构造，未参考任何受版权保护的 UI 版式或图标集；SF Symbols 仅作语义对照，未做形状模仿。
