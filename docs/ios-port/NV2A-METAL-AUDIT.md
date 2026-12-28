# DukeX-15：NV2A 单帧与原生 Metal 后端审计

## 1. 结论先行

**必须替换执行 Vulkan 命令的那一层，不必重写整个 PGRAPH。** 若只要求末段不用 Vulkan，理论上可另接输出；若要求整帧原生 GPU 执行、无 Vulkan → MoltenVK → Metal 中转，保留 Vulkan draw、只换 present 不成立。原生 Metal `PGRAPHRenderer` 是建议的最小隔离边界，不是唯一代码组织方式：共享前端加直接发 Metal 命令的执行层也可满足目标。现有接口已分离 draw、surface、报告、显示和生命周期；iOS 构建规则跳过 GL，Vulkan 子目录按依赖启用。见 `pgraph.h:108`、`pgraph.h:127`、`meson.build:15`、`vk/meson.build:1`、`vk/renderer.c:335`、`vk/draw.c:2379`、`vk/display.c:2236`。

**下一步只做同机基线和末段归因，先不写后端。** 成功呈现时先画到独立 RGBA8 图，再画或 blit 到交换链；不是固定两次拷贝。先分开测两段 GPU 工作与 CPU 等待，再决定是否值得做末段实验。去中转本身不保证少拷贝或提高 FPS。不要先融合 pass、删同步、迁全量 shader、改默认后端或重写 Swift presenter（`vk/display.c:2873`、`vk/display.c:2877`、`vk/display.c:2906`、`vk/display.c:2209`、`vk/display.c:2110`、`docs/ios-port/RENDERER.md:8`）。

**范围与读法。** 委托指定 `iOS15Ports/DukeX-15`，`ios15` @ `9f09a37103ad8717cbfdcb1d548558164f994742`，iOS 15.x、包 MinOS 15.2；版本及包值是约束，快照未独立验证。只用给定材料。下文 `pgraph.c`、`pgraph.h`、`meson.build`、`vk/…` 相对 `hw/xbox/nv2a/pgraph/`；`Presenter/…`、`Runtime/…` 相对 `ios/DukeX/DukeX/`；其余为仓库路径。`docs/ios-port/RENDERER.md` 对应单列的 `input/RENDERER.md`（`input/tree.txt:866`）。行号从 1 起；树清单只证文件存在。**未知/未验证**包括所有未观测的运行结果；第 4–7 节的 Metal 方案、门槛、人时均为建议，不是实测或平台保证。

## 2. 单帧路径追踪

**取样单位：** 假设 Vulkan 已选、iOS Vulkan presenter 已启用、命中有效颜色面、未跳帧、acquire 成功，追踪一次调用 `vkQueuePresentKHR` 的工作。不是断言一个 guest flip 对应一次提交或一次上屏。iOS 可优先选已注册 Vulkan，但实际先按配置初始化、失败可回退（`pgraph.c:279`、`pgraph.c:335`、`pgraph.c:356`）；Swift 依 bundle ID 前缀设置 swapchain 和 native presenter 请求，不等于核心已启用（`Runtime/Core/EmulatorCoreRuntime.swift:559`、`Runtime/Core/EmulatorCoreRuntime.swift:576`、`vk/instance.c:836`）。

```text
guest → PFIFO …→ pgraph_method → Kelvin BEGIN / 数据 / END → renderer.ops
   → 顶点、纹理、shader、PSO → draw → color / zeta（可回读、可作纹理）
   → [按需 finish：aux → 主批次 → CPU 等 fence]
PCRTC_START + VGA line_offset → 查 color → sync_pending → 再查 / 可跳过
   → 等旧呈现命令 → [按需 finish、上传、PVIDEO] → acquire + CPU 等 fence
   → A: color [+ PVIDEO] ─draw→ display.image (RGBA8)
   → B: display.image ─draw 或 blit→ swapchain[i] → PRESENT_SRC_KHR
   → submit → vkQueuePresentKHR → MoltenVK …→ CAMetalLayer drawable
```

`…` 是缺失实现。下表最后一列指交给 MoltenVK 的 **Vulkan 语义**，不是观测到的 Metal encoder、物理传输或一对一调用；后者均未知/未验证。CPU 模拟不归 MoltenVK 翻译。链路依据 `docs/ios-port/RENDERER.md:3`、`docs/ios-port/RENDERER.md:12`、`docs/ios-port/BUILDING.md:53`。复制数仅计可见的显式数据传输，绘制另列；条件项按第 3 节展开。

|阶段与归属|资源、格式、寿命|操作、同步与复制|交给 MoltenVK 的语义|
|---|---|---|---|
|0 宿主接线（非每帧）：`Presenter/Metal/NativeMetalPresenterView.swift:5`、`Presenter/Metal/NativeMetalPresenterView.swift:41`、`Presenter/NativeMetalPresenterHost.swift:248`、`Runtime/Core/EmulatorCoreRuntime.swift:283`、`Runtime/Core/EmulatorCoreRuntime.swift:696`、`Runtime/Core/EmulatorCoreRuntime.swift:722`|View 的 backing layer 已是 `CAMetalLayer`，初设 `.bgra8Unorm`、`framebufferOnly=false`；Host 借出未 retain 指针，退出清空 setter、停 Host。|可选符号或 Host 缺失有 SDL 回退提示；具体 setter→getter 桥未知/未验证。传指针不搬像素。`Runtime/Core/EmulatorCoreRuntime.swift:710`、`ios/xemu-ios-core.c:3`|Swift 部分无；核心取 layer，用 `vkCreateMetalSurfaceEXT` 建 `display.surface`，随 instance 清理。`vk/instance.c:794`、`vk/instance.c:814`、`vk/instance.c:893`|
|1 guest 提交：`hw/xbox/nv2a/nv2a.c:118`、`hw/xbox/nv2a/nv2a.c:235`、`pgraph.c:659`、`pgraph.c:811`、`input/tree.txt:3130`|NV2A 初始化 PGRAPH 和 PFIFO 线程；可见入口收 subchannel、method、参数字，Kelvin 查表分发。|PFIFO 取包、调用边、锁序及此前复制数未知/未验证，未提供 `pfifo.c` 正文。此处无图像格式。|无；不能把 guest method 当 Vulkan 命令。|
|2 组批与分派：`pgraph.c:821`、`pgraph.c:2537`、`pgraph.c:2724`、`pgraph.c:2749`、`pgraph.c:2794`、`vk/renderer.c:344`|`pg` 暂存 primitive、ranges、elements、inline；BEGIN/END 重置临时数据，可合并连续范围。|BEGIN 根据写掩码、深度/模板更新绑定，END 可跳过或 flush；无绑定则返回。无固定图像复制，面同步另计。`vk/draw.c:51`、`vk/draw.c:1800`、`vk/draw.c:2319`|分派本身无；面更新可能触发下述资源命令。|
|3 顶点/索引：`vk/draw.c:2344`、`vk/draw.c:2361`、`vk/draw.c:2434`、`vk/draw.c:2484`、`vk/draw.c:2565`|`PGRAPHVkState` 持有 RAM、inline、index 及 staging，初始化映射、结束释放；属性按类型和分量选格式，示例重写索引 `UINT32`。`vk/buffer.c:110`、`vk/buffer.c:166`、`vk/buffer.c:178`、`vk/vertex.c:161`、`vk/draw.c:2376`|同步 VRAM、重排未对齐属性，按需改索引；已上传页再写先 finish。CPU 拷贝和批次上传数未知/未验证。`vk/vertex.c:45`、`vk/draw.c:2267`|buffer、属性布局、绑定及 indexed/non-indexed draw；非 CPU 重排。`vk/draw.c:2114`、`vk/draw.c:2379`、`vk/draw.c:2386`|
|4 纹理与 shader：`vk/draw.c:959`、`vk/shaders.c:702`、`vk/texture.c:1577`、`vk/draw.c:1648`|renderer 缓存 image/view/sampler、shader 模块及 pipeline；纹理格式由映射和 component map 决定，失效释放。`vk/texture.c:1371`、`vk/texture.c:1420`、`vk/texture.c:1624`、`vk/shaders.c:563`、`vk/draw.c:154`|先纹理后 shader；脏检查、哈希和 `draw_time` 决定复用/上传/快照，次数未知/未验证。更新两组 UBO 与采样描述符，容量不足可 finish。`vk/texture.c:1316`、`vk/texture.c:1347`、`vk/shaders.c:140`、`vk/shaders.c:169`、`vk/shaders.c:210`|模块、PSO、descriptor、push constants 和采样；非 guest GLSL 生成。`vk/draw.c:1007`、`vk/draw.c:1254`、`vk/draw.c:1307`、`vk/draw.c:1319`|
|5 写 RT：`vk/surface.c:1438`、`vk/surface.c:1640`、`vk/surface.c:1753`、`vk/draw.c:532`、`vk/draw.c:1455`、`vk/draw.c:1733`|按 VRAM 地址和形状管理 `SurfaceBinding`，主图和 scratch 分配或复用，跨帧可过期；颜色 `host_fmt`、可选 zeta 见第 4 节。`vk/surface.c:890`、`vk/surface.c:1019`、`vk/surface.c:1544`|单采样附件 LOAD/STORE；draw 后按写使能更新 `draw_time`、`draw_dirty`，不等于已写回 VRAM。普通 draw 本身 0 条 copy。`vk/draw.c:552`、`vk/draw.c:1828`、`vk/draw.c:2132`|render pass、光栅化、深度/模板和混合；清除另可 draw 或 clear attachments。`vk/draw.c:1107`、`vk/draw.c:1144`、`vk/draw.c:2026`、`vk/draw.c:2052`|
|6 批次完成（可多次或后移）：`pgraph.c:920`、`pgraph.c:939`、`vk/renderer.c:212`、`vk/draw.c:1481`|`FLIP_INCREMENT_WRITE` 推进 `frame_time`；`FLIP_STALL` 更新面、finish、置等待标记，不是直接 present。主/辅助命令归 renderer。|有主批次才封 pass/query；辅助批次 0–3 条 staging copy，信号 semaphore；主批次在 `ALL_COMMANDS` 等。一次 `vkQueueSubmit` 含两项，CPU 等 fence 后复用描述符、销毁 framebuffer。`vk/draw.c:1499`、`vk/draw.c:1510`、`vk/draw.c:1543`、`vk/draw.c:1567`|buffer 传输、屏障、批次顺序、完成通知；不是每 draw 提交。|
|7 扫描源与握手：`hw/xbox/nv2a/pcrtc.c:83`、`pgraph.c:395`、`pgraph.c:412`、`vk/renderer.c:247`、`vk/surface.c:824`|读屏入口用 renderer 锁和 `framebuffer_in_use`；在 PFIFO 锁内找覆盖 `pcrtc.start + VGA.line_offset` 的颜色面，不是取最后一次 draw。调用者/频率未知/未验证。|未命中返回 0；命中置 `sync_pending`、kick、解锁、等事件，也返回 0。pending 处理换锁、调用 render_display，返回后发事件；不是 GPU 已上屏。查找 0 copy。`vk/renderer.c:268`、`vk/renderer.c:292`、`pgraph.c:3216`、`vk/renderer.c:175`、`vk/renderer.c:193`|查找和事件无。未走该分支时另有外部纹理或等待下载路径，不叠加到主线。`vk/renderer.c:303`、`vk/renderer.c:327`|
|8 显示准备：`vk/display.c:3027`、`vk/display.c:3042`、`vk/display.c:3052`、`vk/display.c:2248`、`vk/display.c:2296`|再次查面，拒绝无效/零尺寸；按 VGA 分辨率、隔行倍高和缩放创建或重建持久 `display.image`，`R8G8B8A8_UNORM`，结束释放。`vk/display.c:3016`|未重建、时间戳相同且无 PVIDEO 时可直接返回；否则等旧呈现 fence，若面涉及当前批次则 finish；调用上传（非 TCG 强制），按需上传视频。次数未知/未验证。`vk/display.c:3060`、`vk/display.c:2748`、`vk/display.c:2757`、`vk/display.c:2775`、`vk/display.c:2782`|图像分配、必要传输与同步；跳过判断无。|
|9 取交换链图：`vk/display.c:1806`、`vk/display.c:1832`、`vk/display.c:1862`、`vk/display.c:1880`、`vk/display.c:2001`|交换链供图，display 保存句柄、逐图 view/layout、acquire fence；重建时销毁 view 和链。要求 `TRANSFER_DST`，支持才加颜色附件。`vk/display.c:1649`|`vkAcquireNextImageKHR` 无 semaphore，给 fence，CPU 等并 reset；超期销毁，非 ready 不录 B、不 present，A 仍可执行。取索引 0 显式复制。`vk/display.c:2023`、`vk/display.c:2036`、`vk/display.c:2822`、`vk/display.c:2906`、`vk/display.c:2938`|WSI 可用性与图像使用权；实际 drawable 取得时点未知/未验证。|
|10 A 合成：`vk/display.c:2419`、`vk/display.c:2707`、`vk/display.c:728`、`vk/display.c:2831`、`vk/display.c:2873`|读颜色面和可选 PVIDEO，按 pitch/行偏移、Y 坐标、覆盖区和色键采样；写 display RGBA8，单采样 STORE。`vk/display.c:865`|源 `COLOR_ATTACHMENT→SHADER_READ→COLOR_ATTACHMENT`，中间图 `UNDEFINED→COLOR_ATTACHMENT→SHADER_READ`；1 次三顶点 draw，0 copy。`vk/display.c:2895`|采样、合成、附件存储与 image barrier；不是直接复制。|
|11 B 二选一：`vk/display.c:1389`、`vk/display.c:2906`、`vk/display.c:2127`、`vk/display.c:2149`、`vk/display.c:2049`|读同一中间图，写取得的 `swapchain[i]`。格式策略见下。`XEMU_IOS_XENIOS_PRESENTER` 未设或不等于 `0` 走绘制，否则 blit。|旧 `UNDEFINED/PRESENT_SRC` → 颜色附件（清黑、适配矩形、1 draw）或 `TRANSFER_DST`（非满幅清黑、1 blit，源临时 `TRANSFER_SRC` 后恢复）→ `PRESENT_SRC_KHR`。`vk/display.c:1501`、`vk/display.c:2167`、`vk/display.c:2209`、`vk/display.c:2062`、`vk/display.c:2110`、`vk/display.c:2116`|采样绘制或缩放/翻转传输，显式按写入类型设 barrier；未证明 blit 在 Metal 用哪种 encoder。`vk/display.c:1922`、`vk/display.c:1940`|
|12 提交与上屏边界：`vk/display.c:1700`、`vk/display.c:2810`、`vk/display.c:2918`、`vk/display.c:2938`|A/B 共用一个 cmd。专用 cmd、fence、semaphore 随 display 建销；`native_present_command` 仍是 Vulkan。`vk/display.c:1727`、`vk/display.c:2822`|专用 submit 发 `present_complete_semaphore` 并挂 `present_command_fence`；present 等前者。否则单次提交等队列空闲，present 不带等待信号量。此处无显式像素复制。`vk/display.c:1774`、`vk/command.c:89`、`vk/display.c:2231`|`vkQueuePresentKHR` 按链和索引交给 MoltenVK → 原 layer 的 drawable；超期/次优销毁链。内部纹理别名、复制、提交到扫描时刻未知/未验证。`vk/display.c:2227`、`vk/display.c:2236`、`docs/ios-port/RENDERER.md:9`|

**格式和采样不能从层名推断。** 交换链仅在唯一 `UNDEFINED` 时指定 BGRA8 UNORM + SRGB_NONLINEAR；否则选首个满足该色彩空间的 BGRA8/RGBA8 UNORM，未命中退首项（`vk/display.c:1232`、`vk/display.c:1823`）。中间图转只读传的是 RGB8、PVIDEO 首次转移传 R8，而创建均为 RGBA8；该 helper 用格式判 aspect，不能据此多算格式转换或认定失真（`vk/display.c:2900`、`vk/display.c:685`、`vk/display.c:2296`、`vk/display.c:588`、`vk/image.c:53`、`vk/image.c:223`）。

**两路不能直接当等价 A/B 对照。** A 主面和 B 绘制绑定同一 nearest sampler，PVIDEO 放大 linear、缩小 nearest；B 绘制用顶点 UV 翻转、片元采样和目标 viewport/scissor，B blit 才读取线性过滤开关。Swift 请求线性、X 不翻、Y 翻；改走 blit 可能同时改变像素，不能将差值全归于 API 成本（`vk/display.c:2423`、`vk/display.c:2135`、`vk/display.c:2967`、`vk/display.c:619`、`vk/display.c:759`、`vk/display.c:777`、`vk/display.c:2193`、`vk/display.c:2106`、`Runtime/Core/EmulatorCoreRuntime.swift:585`）。

## 3. 拷贝与同步清单

**口径：** 一次成功 A+B，绘制路为 **2 draw、0 显式图像 copy/blit**，传输路为 **1 draw、1 blit**，不含准备工作。A 的 `vkCmdCopyImage` 在 `#if 0` 中（`vk/display.c:2873`、`vk/display.c:2877`、`vk/display.c:2893`、`vk/display.c:2906`、`vk/display.c:2209`、`vk/display.c:2110`）。下表按触发一次计 API 命令，不把 region、CPU 行拷贝、compute、clear、barrier 或句柄复制混算。整帧触发次数、物理读写量均未知/未验证。“须保”指可观察结果，不强制沿用原搬运方式。

|触发与证据|源 → 目的、格式与次数|原生路径判断（待验证）|
|---|---|---|
|顶点同步与未对齐重排 `vk/draw.c:1925`、`vk/vertex.c:45`、`vk/draw.c:2274`、`vk/draw.c:2298`|VRAM → mapped vertex RAM；需重排时按属性/顶点另拷到 inline staging。原属性字节，CPU 次数随范围变。|须保快照、对齐与脏页顺序；共享缓冲/着色器解包或可省重排。|
|索引、inline、常量 `vk/vertex.c:28`、`vk/vertex.c:36`、`vk/shaders.c:178`、`vk/buffer.c:203`、`vk/draw.c:1364`、`vk/draw.c:1499`|CPU 数据 → 各自 mapped staging → index/inline/uniform buffer；每个非空源每次 finish 1 条 `CopyBuffer`，合计 0–3；无图像格式。|候选共享分段缓冲，先证明 GPU 完成前不覆盖、布局不变。|
|纹理 miss 或内容变 `vk/texture.c:323`、`vk/texture.c:368`、`vk/texture.c:405`、`vk/texture.c:459`、`vk/texture.c:483`、`vk/texture.c:643`、`vk/texture.c:692`、`vk/texture.c:1354`、`vk/texture.c:1546`|VRAM/调色板 → 行整理、解 swizzle/解码 → 各层各 mip 复制到 staging → 纹理，1 条多 region `CopyBufferToImage`。DXT1/3/5 等，最终映射未知/未验证（`vk/texture.c:190`、`vk/texture.c:1386`）。|须保原解码结果；可试直接解到目标布局，禁止有损重压。|
|兼容颜色 RT 作纹理 `vk/texture.c:926`、`vk/texture.c:943`、`vk/texture.c:968`、`vk/texture.c:978`、`vk/texture.c:1350`|主面 → 独立采样图，1 条 `CopyImage`；如 guest R5G6B5 配对，非任意等宽格式（`vk/texture.c:1018`、`vk/texture.c:1055`）。|只读、无重叠写、视图等价时或可省；需要旧值时须保快照。|
|zeta 作纹理 `vk/texture.c:723`、`vk/texture.c:764`、`vk/texture.c:791`、`vk/texture.c:832`、`vk/texture.c:863`、`vk/texture.c:878`、`vk/texture.c:897`|深度面 → compute_dst → 采样图，1 次 image→buffer、1 次 buffer→image；D24S8/D32FS8 另 pack 到 compute_src，模板可独立 region。|须保位表示和采样语义；能否合并未知/未验证。|
|面上传 `vk/surface.c:1067`、`vk/surface.c:1102`、`vk/surface.c:1134`、`vk/surface.c:1192`、`vk/surface.c:1247`、`vk/surface.c:1301`、`vk/surface.c:1335`、`vk/surface.c:1374`|pending/force：VRAM → 可选 unswizzle → staging；Z24S8 另 1 条 buffer copy + compute unpack/缩放。再 1 条 buffer→scratch；非 compute 放大时 1 blit（颜色 linear、深度 nearest），否则按 aspect 各 1 copy 到主图。`vk/surface.c:1162`、`vk/surface.c:1277`、`vk/surface.c:1355`|须保 guest 写入；同尺寸直传或可省 scratch 往返中的最后一跳，不能省精度转换。|
|面下载 `vk/surface.c:259`、`vk/surface.c:321`、`vk/surface.c:351`、`vk/surface.c:391`、`vk/surface.c:410`、`vk/surface.c:461`、`vk/surface.c:512`、`vk/surface.c:547`、`vk/surface.c:587`|颜色/D16 需缩小时先 1 blit 到 scratch；1 条 image→staging 或 compute_dst。D24S8/D32FS8 另 pack 为 Z24S8，1 条 compute_src→staging。invalidate 后逐行拷回 VRAM，按需重 swizzle。|guest 可见读须保；纯 GPU 消费或可避免下回再上。|
|下载触发，不重复计数 `vk/surface.c:670`、`vk/surface.c:780`、`vk/surface.c:1029`、`vk/surface.c:1635`、`vk/surface.c:1685`、`vk/vertex.c:50`、`vk/texture.c:1304`、`vk/renderer.c:311`|CPU 访问脏面、重叠/过期/不兼容、非 TCG 脏面更新、顶点或不兼容纹理覆盖脏区、非主线显示下载；可能接普通纹理重传。|先区分 guest 依赖和实现回退，再判可省性。|
|guest 2D blit `pgraph.c:799`、`vk/blit.c:29`、`vk/blit.c:88`、`vk/blit.c:124`、`vk/blit.c:161`、`vk/blit.c:176`、`vk/blit.c:223`|VRAM 源 → 目标，CPU 逐行 `memmove` 或 `BLEND_AND`；Y8、565、A/X8R8G8B8 等。按需下载源/部分覆盖目标，标记后续上传；不是 present blit。|须保重叠、混合及 CPU 可见性；迁 GPU 收益未知/未验证。|
|PVIDEO 启用 `vk/display.c:636`、`vk/display.c:653`、`vk/display.c:681`、`vk/display.c:700`、`vk/display.c:588`、`vk/display.c:2783`|VRAM `CR8YB8CB8YA8` → CPU 转至 mapped staging → RGBA8 UNORM 视频图，1 条 buffer→image，随后 A 采样。|须保颜色、位置和色键；可测精确融合，不跳视频帧。|
|A、B 与 resolve `vk/display.c:728`、`vk/display.c:2873`、`vk/display.c:2110`、`vk/display.c:2209`、`vk/draw.c:536`、`vk/draw.c:554`、`vk/surface.c:904`|主面 → RGBA8 → 协商交换链格式，次数见本节首。所示主附件单采样，未见显式 resolve；不能把缩放 blit 当 resolve。|B 写最终目标须保；中间存储可否省取决于两级采样、量化和覆层是否逐像素等价。|
|排除项 `vk/texture.c:1076`、`vk/texture.c:1149`、`vk/texture.c:1178`、`vk/texture.c:1723`、`vk/surface.c:949`、`vk/display.c:1877`|初始化 dummy：填 `0xff` → R8 UNORM，1 条 buffer→image，不固定摊入每帧；面迁移、交换链数组复制的是句柄。|须保未启用槽的绑定行为；不计作逐帧图像传输。|

### CPU 等待与 GPU 依赖分账

资源复用边界不同：`pg->vk_renderer_state` 随后端初始化/释放；一次 finish 回收批次 framebuffer，并不释放仍在活跃表的面；专用呈现命令只有一份，重录前检查前次完成。提议缩短等待时，先逐项列出最后读者、下一写者和资源可回收的完成信号（`vk/renderer.c:95`、`vk/renderer.c:141`、`vk/renderer.c:152`、`vk/draw.c:1576`、`vk/surface.c:807`、`vk/surface.c:1024`、`vk/display.c:1705`、`vk/display.c:1754`）。

|等待位置|条件、边界与验收时的计法|
|---|---|
|模拟线程/调用线程|`sync_complete` 包住 pending 工作，不再与内部耗时相加；脏面访问或显示下载可等 `downloads_complete`。改缩放、存档、切 renderer 另记为事件，不算稳态。`vk/renderer.c:294`、`vk/renderer.c:178`、`vk/surface.c:604`、`vk/surface.c:684`、`vk/surface.c:150`、`vk/surface.c:159`、`vk/renderer.c:226`、`pgraph.c:3210`、`pgraph.c:3243`|
|主批次 fence|有命令才 reset、提交、`vkWaitForFences(UINT64_MAX)`；按 flip、present、顶点覆盖、空间不足、面上下传分因统计。guest `WAIT_FOR_IDLE` 本身只调 surface_update。`vk/draw.c:1488`、`vk/draw.c:1543`、`vk/draw.c:1567`、`vk/renderer.c:214`、`vk/display.c:2763`、`vk/vertex.c:60`、`vk/draw.c:2153`、`vk/surface.c:274`、`vk/surface.c:1077`、`pgraph.c:897`|
|单次命令队列空闲|`end_single_time_commands` 提交后 `vkQueueWaitIdle`：如建面初始转移、上下传、普通纹理、视频、显示后备路径。主批次借用 begin 后自行提交；RT 快照走 nondraw 结束 pass/query，不因此单独等 idle。`vk/command.c:95`、`vk/surface.c:945`、`vk/surface.c:1389`、`vk/surface.c:547`、`vk/texture.c:703`、`vk/display.c:708`、`vk/display.c:2932`、`vk/draw.c:1506`、`vk/draw.c:1627`|
|呈现 fence / acquire|上一专用提交在途才等并 reset；入口和重录前均检查，不能固定算两次等待。acquire 自身无限超时，成功/次优后再等 acquire fence。分别计调用和等待。`vk/display.c:1689`、`vk/display.c:1754`、`vk/display.c:2750`、`vk/display.c:2023`、`vk/display.c:2036`|
|重建或销毁|有交换链或 acquire fence 时 `vkDeviceWaitIdle`，尺寸变化、acquire 超期、present 超期/次优均可能触发；单列长尾。`vk/display.c:1654`、`vk/display.c:2012`、`vk/display.c:2027`、`vk/display.c:2237`|
|非 CPU 显式等待|主批次 semaphore、present 等待 semaphore、host/transfer/采样 barrier 表达顺序；不可按条数折算 CPU 时间。`vk/draw.c:1515`、`vk/display.c:1778`、`vk/display.c:2231`、`vk/draw.c:1401`、`vk/draw.c:1426`、`vk/image.c:223`|

## 4. Vulkan 语义 → Metal 对照表

右列是 **iOS 15.x / Metal 2.4 时代的候选设计，平台可用性和等价性均未知/未验证**。材料不含 SDK 可用性表；准入前逐项查最低版本和真机能力。凡需要更新 OS 的 API 一律排除，不以升版、降精度、ASTC 或其他有损转码补缺口。风险按出错后影响 guest 状态或像素的程度估计。

|语义 / 风险|当前机制与边界|候选实现与必须证伪的差异|
|---|---|---|
|shader、缓存 / 极高|状态生成 VS/可选 GS/PS GLSL → 模块；GLSL→SPIR-V、反射有声明、字段和依赖，编译器内部及 MoltenVK 转码细节未知/未验证。`vk/shaders.c:435`、`vk/shaders.c:539`、`vk/shaders.c:557`、`vk/renderer.h:152`、`vk/renderer.h:501`、`vk/meson.build:3`、`input/tree.txt:3194`|首场景按捕获状态直接生成 MSL VS/FS；扩展时提取共享语义表示 → MSL → library/PSO，不发 Vk 命令。校验常量偏移、纹理槽、插值、舍入和坐标；按状态、附件格式、生成器版本隔离缓存，完成后再释放。基准键与回收见 `vk/shaders.c:470`、`vk/shaders.c:506`、`vk/draw.c:982`。|
|顶点与图元 / 高|属性类型、未对齐重排、flat/末顶点、loop/fan/quad/polygon、索引重写；iOS GS 为可选，请求但不可用时有 host depth 分支。`vk/vertex.c:161`、`vk/draw.c:76`、`vk/draw.c:102`、`vk/draw.c:134`、`vk/draw.c:2350`、`vk/instance.c:660`、`vk/shaders.c:442`|优先顶点描述符或显式加载、CPU 索引展开；逐例比闭环、绕序、共享边、provoking vertex、线宽及 HUD。不依赖 GS 或更新 OS 的几何路径；重写实现未给（`input/tree.txt:3168`）。|
|纹理、swizzle、S3TC / 高|线性/矩形/体纹理、cube/mip、调色板、DXT 解码、view 分量映射与 sampler 分开。`vk/texture.c:190`、`vk/texture.c:350`、`vk/texture.c:404`、`vk/texture.c:459`、`vk/texture.c:483`、`vk/texture.c:1420`、`vk/texture.c:1514`|以现有解码输出为金样，原位宽无损存储；区分地址解交织和通道重排，必要时 MSL 重排。验证边界色、alpha、signed/整数采样、mip 和 cube 边缘，不假定设备直接支持源压缩。|
|颜色面、深度/模板 / 极高|颜色查表；Z16 选 `zeta_d16`，Z24S8 优先 D24_UNORM_S8_UINT，退 D32_SFLOAT_S8_UINT；计算打包、模板操作和 host depth 插值另有分支。`vk/surface.c:1440`、`vk/surface.c:1824`、`vk/surface-compute.c:121`、`vk/draw.c:1115`、`vk/shaders.c:485`|按实测选可渲染颜色纹理、Depth16Unorm 或 Depth32Float_Stencil8 候选及 depth/stencil state；不假设原生 D24。显式重现 Z24 量化、模板字节、比较、偏移和插值；只在回读时量化可能不等价。|
|RT ↔ texture / 极高|同址、尺寸、线性 pitch、单级非 cube；颜色还查字节宽与允许配对，严格模式影响 X/A 互认，Swift 设置为关。未命中走范围写回。`vk/texture.c:1006`、`vk/texture.c:1040`、`vk/texture.c:1287`、`vk/texture.c:1308`、`Runtime/Core/EmulatorCoreRuntime.swift:597`|按 VRAM 范围、格式、scale、写入代次维护所有权。先复制保守对齐；只有确认只读且无别名冲突才试共享 `MTLTexture`/view。CPU 读写和失效必须互测。|
|帧缓冲反馈 / 极高|可证的是先结束 pass/query、转移到另一图、恢复附件并按时间戳刷新；原位同时读写或同像素 fetch 未验证。`vk/draw.c:1617`、`vk/texture.c:946`、`vk/texture.c:968`、`vk/texture.c:972`、`vk/texture.c:1350`|先分 encoder、store/load、版本化快照或双图；不能把跨像素、旧帧采样替换为同像素 framebuffer fetch。另测同址连续 draw、部分覆盖及跨帧重用。|
|混合与逻辑操作 / 高|guest 写 logic-op 寄存器，所示图形 PSO 映射掩码、因子、方程、常量，但 `logicOpEnable=false`；是否另有模拟未知/未验证。`pgraph.c:2500`、`vk/draw.c:1144`、`vk/draw.c:1172`、`vk/draw.c:1183`|先匹配现行 attachment blend/write mask。若确需逐位读改写，另证目标读取、顺序、通道位宽；不得以普通 alpha 混合代替，也不在对齐实验中顺手改基准。|
|报告与遮挡 / 极高|要求 precise，按 ZPASS 开关 begin/end query，finish 处理报告；可见 DMA 写 timestamp/result/done，聚合和等待实现缺失。`vk/instance.c:665`、`vk/draw.c:1336`、`vk/draw.c:1706`、`vk/draw.c:1586`、`pgraph.c:2525`、`pgraph.c:3179`、`input/tree.txt:3202`|候选 visibility result buffer 计数模式，按分段累加、完成后依 guest 顺序写回。布尔可见性不作精确计数替代；比对清零、跨 pass、缩放和可读时点。|
|提交、合成与节拍 / 高|优先可用请求模式，否则按 immediate/mailbox/FIFO relaxed/FIFO 选；Swift 可请求 30/FIFO，并尝试设置 layer 属性。`vk/display.c:1359`、`vk/display.c:1371`、`Runtime/Core/EmulatorCoreRuntime.swift:565`、`Presenter/Metal/LayerConfigurators.swift:31`、`Presenter/Metal/LayerConfigurators.swift:51`|复用 layer；原生队列、命令缓冲完成回调和受限在途槽，直接取得并呈现 drawable。保留 A/B 语义、跳帧与节拍，验证超时、旋转、后台恢复；不假设模式一一对应或 fence 可全删。|

## 5. 原型准入与验收

**阶段 1 操作单（后续授权后，优先用已有可捕获包）：**

1. 固定一台 iOS 15.x 真机，记录机型、系统构建、包版本/MinOS、核心与 MoltenVK 版本、游戏及存档标识、输入回放、相机、分辨率/倍率、横竖屏、宽屏、节拍/30 锁、深度和缓存冷热。选可重复到同一 guest 帧的短片段，标出起点、输入序号、结束帧及一个有变化的目标帧；先跑两次现行 Vulkan/MoltenVK（A/A），对不齐就停。
2. **确认真实路径。** 留启动日志，核实 setter 可用、layer 指针、Vk surface 创建；捕获一次 `vkQueuePresentKHR`，记录实际 renderer、交换链格式/色域/extent/index、B 分支和 PVIDEO。入口证据 `Runtime/Core/EmulatorCoreRuntime.swift:657`、`Runtime/Core/EmulatorCoreRuntime.swift:703`、`vk/instance.c:822`、`vk/display.c:1909`、`vk/display.c:2236`。不能只看 “native” 字段或 HUD（`vk/display.c:2810`、`docs/ios-port/RENDERER.md:50`）。
3. **先单测 B。** 用可用的真机 GPU 帧捕获/时间线，以 `Display Surface` 标记定位，按附件区分 A 写 `display.image`、B 写所取交换链图；单列 B 的清屏、draw/blit 和边界依赖，另列 A、之前 finish、上传、acquire、submit、present 的 CPU 区间。若工具不能拆 encoder，在另审、默认关闭的测量分支按支持情况在 A/B 边界加 GPU 时间戳；无法分离就报未知/未验证。不能拿整条 cmd 时间或 `present_us` 充当 B 的 GPU 成本（`vk/display.c:2828`、`vk/display.c:2841`、`vk/display.c:2176`、`vk/display.c:2110`、`vk/display.c:2922`、`vk/display.c:2941`）。
4. **诊断开关陷阱。** `XEMU_IOS_VK_SWAPCHAIN_TRACE`、`XEMU_IOS_DISPLAY_PERF_STATS`、`XEMU_IOS_SURFACE_STATS`、`XEMU_IOS_SURFACE_TEXTURE_TRACE`、`XEMU_IOS_VK_SUBMIT_TRACE` 等在 Swift 被覆盖为 `0`，不能假设启动环境生效。优先外部捕获；不足时另审诊断 opt-in，在核心首次读取前生效并冷启动。已有 display 日志是窗口平均和计数，非逐帧 GPU 计时；分项计时受开关控制（`Runtime/Core/EmulatorCoreRuntime.swift:493`、`Runtime/Core/EmulatorCoreRuntime.swift:609`、`Runtime/Core/EmulatorCoreRuntime.swift:625`、`vk/display.c:27`、`vk/display.c:151`、`vk/display.c:285`、`vk/display.c:298`、`vk/display.c:2745`）。
5. **无损金样。** 以回放序号、guest flip/面地址、写入代次、present 序号对齐，分开记录跳过/重复/丢失。保存同一时点的原始颜色面、A 输出、B 后呈现前图像；涉及深度/模板、报告或 VRAM 回读时另存原始值。记录格式、行距、尺寸、方向、色域和 alpha；仅去 padding、按已证通道排列做可逆归一化，不重采样、不调 gamma、不丢 alpha。逐通道逐像素精确比，输出差异数、首差坐标/值、最大差、差分图；不可用截图、相似度阈值或视频替代。若融合后无 A 图，另作诊断回放定位，最终图及 guest 可见状态仍须相同。
6. **独立计时。** 捕获与测速分轮。建议每条件预热后至少 3 轮相同回放，交错基准/候选，另报冷缓存；记录每帧 CPU 关键路径、GPU 起止和各段、显示间隔、等待原因/时长、命令与 region 数、按尺寸/格式推得的逻辑字节、内存峰值，汇总中位数、P95 和长尾。固定亮度、供电、起始热状态及环境，记录热状态变化、降频迹象和可得功耗/能耗；测不到不补数。重叠区间不相加，读取金样新增的复制不混入生产帧。

**放行条件：** 交付配置单、回放、无损金样、逐帧表及带资源对应关系的时间线。先用 A/A 波动确定噪声范围；只有 B 在多轮 GPU 关键路径上占显著且可重复的时间、潜在节省超过噪声，才讨论末段实验。若主因是等图或 `finish`，跳过该实验。**任何未解释的像素差异立即停止扩面**；已解释但仍非零也不通过无损验收。报告/可见顺序不符、丢帧、崩溃、资源泄漏、持续热功耗或帧时回退、依赖更高 OS 均暂停，回到基准复核。不得以关特效、降采样或降分辨率换速度。

## 6. 分阶段计划与人时

以下为粗估人时，非承诺；假设已有可调试真机、基准包和可复现场景，不含补齐外部工具、设备等待或全游戏兼容。各阶段单独审查，可跳过 2，不能跳过 1。后续实验均须独立分支、显式 opt-in、默认关；关闭并重启即回原 Vulkan 路径，不在半帧混用两个后端。

|阶段 / 估算|只证明什么|终止或回退条件|
|---|---|---|
|0 静态审计 / 6–12 人时|圈定分派、数据依赖、A/B 与证据断点；产物为本文。|缺正文不推断实现，转待测清单。|
|1 基线与归因 / 12–28 人时|执行第 5 节；交付可复跑 A/A 和 B 的独立成本区间。|不能确认后端、稳定对帧或无损取样则不进原型；B 成本不明则不进 2。|
|2 可选末段实验 / 16–40 人时|只在已证瓶颈的固定场景，比较原 A+B 与保持两级采样/量化的单次输出试验；可先在现有 Vulkan 分支隔离验证，非去中转成果。|输出不等、需改 Swift、等待转移抵消收益或收益落在噪声内即撤销；不将试验设为默认。|
|3 原生单场景 / 120–260 人时|限定已捕获的状态集合，从 `renderer.ops` 到 MSL、纹理/RT、原 layer drawable 全链路，无 Vulkan 命令；比对完整片段与关闭开关后的基准。|越出白名单立即停止该次运行，重启回基准；任何缺失语义、精度差、隐性回落或系统门槛上升均不扩面。|
|4 多场景对齐 / 400–1000+ 人时|逐项加 HUD/特殊图元、深度模板、混合、RT 反馈、读回、报告、视频、切场和长时运行；每项重跑全套基准及回退。|任一门槛失败，回退该批提交；通过仅说明已测矩阵，不自动切默认或合并。|

## 7. 未知项与待测清单

下列均为 **未知/未验证**；按最便宜的证据优先，不能取得则保留未知。

|问题|最小核验动作|
|---|---|
|提交版本、包 MinOS、真实 renderer、TCG、外部层/SDL、Xenios 或 blit、跳帧比例|先查包元数据与启动日志，再在初始化、`render_display`、B 分支各取一次调用栈和参数；按回放计数。`vk/renderer.c:335`、`vk/display.c:2775`、`vk/display.c:2906`、`vk/display.c:3060`|
|PFIFO 到 method、外层读屏触发、flip 与 present 配对、setter/getter 生命周期|补读同提交缺失正文，在 `pgraph_method`、`nv2a_get_framebuffer_surface`、`xemu_ios_get_metal_layer` 取调用栈，比较启动/退出指针。`input/tree.txt:3130`、`pgraph.c:659`、`pgraph.c:395`、`vk/instance.c:797`|
|真实游戏颜色/纹理/zeta 映射、精度、AA、兼容命中、shader 与报告实现|先补 `constants.h`、`glsl.c`、`reports.c`，抓一帧资源描述、shader 键和报告 DMA；再选覆盖反馈/深度的片段复核。`input/tree.txt:3189`、`input/tree.txt:3194`、`input/tree.txt:3202`、`vk/surface.c:1676`、`pgraph.c:3195`|
|每帧 CPU 搬运、GPU copy/blit/隐式 resolve、实际带宽及内存压力|对齐同帧 API 跟踪和 GPU 捕获，按资源 ID、方向、region、格式、尺寸分别计数；用 surface 统计交叉检查，不把逻辑字节当总线流量。`vk/surface.c:84`、`vk/display.c:306`、`vk/renderer.c:430`|
|CPU/GPU 帧时、B 占比、等待与 MoltenVK 净开销、去中转收益|先按第 5 节做时间线与 CPU 栈采样，再用等价原生场景配对。栈内阻塞不全算翻译，整帧差还包含算法、编译缓存和调度变化；无法隔离则不报翻译百分比。`vk/display.c:302`、`vk/draw.c:1567`、`vk/command.c:104`|
|drawable 是否直连、隐藏副本、设备能力和节拍、热功耗、重建时在途资源安全|核对已装框架版本、SDK availability 与设备能力；跟踪实际纹理身份、完成信号和显示时间，做旋转/后台/退出及长跑。重点检查重建中间图与等待旧命令的先后，不凭静态次序断言故障。`vk/display.c:3054`、`vk/display.c:2253`、`vk/display.c:2750`、`vk/display.c:1659`、`Presenter/Metal/NativeMetalPresenterView.swift:65`|

## 8. 本分支说明

拟由所有者从 `ios15` 建 `experiment/nv2a-metal-audit`，仅提交 `docs/ios-port/NV2A-METAL-AUDIT.md`。本次只写文档，不改代码、行为、开关、依赖、构建配置或部署目标，不构建、不合并；Swift presenter 与 Vulkan/MoltenVK 路径原样保留。后续先分支测试、逐提交审计、所有者复核，未经批准不合并。
