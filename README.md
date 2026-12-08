# 证件照工坊（HarmonyOS 原生应用）

一个纯端侧证件照制作 App：从相册选图 → 自动人像抠图换背景 → 按标准尺寸裁剪缩放 → 压缩到指定文件大小 → 另存到相册。**不上传任何照片，不需要服务器。**

## 功能

| 功能 | 实现 |
|------|------|
| 读取本地图片 | `photoAccessHelper.PhotoViewPicker` 系统选择器，免存储权限 |
| 自动换背景 | `@kit.CoreVisionKit` 的 `subjectSegmentation` 端侧主体分割，用 `mattingList` 软掩码做 alpha 合成 |
| 常见证件照尺寸 | 一寸、小一寸、大一寸、二寸、小二寸、大二寸、护照、美签，按 300dpi 换算像素 |
| 自定义尺寸 | 选择「自定义」后输入宽、高，可切换毫米（按 300dpi 换算，10~200mm）或像素（直接输出，20~3000px） |
| 背景颜色 | 原图（默认，不换背景）、白、红、蓝、浅蓝（#99CCFF）、浅灰，可扩展 `Constants.ets` |
| 指定文件大小 | 二分搜索 JPEG quality，输出不超过目标 KB 的最大质量 |
| 另存本机 | `SaveButton` 安全控件 + `createAsset`，免 `WRITE_IMAGEVIDEO` 受限权限 |
| 自定义裁剪 | 选图后拖动白框 + 滑块缩放，框选比例锁定为证件照尺寸，所见即所得 |
| 自动构图兜底 | 未调整裁剪时，依据人像内切框，头顶留白 10%、人像占画面高度约 78% |

## 工程结构

```
IdPhotoMaker/
├── AppScope/
│   ├── app.json5                        # bundleName / 版本 / 图标
│   └── resources/base/
│       ├── element/string.json
│       └── media/app_icon.png
├── entry/src/main/
│   ├── module.json5                     # requestPermissions 为空
│   ├── ets/
│   │   ├── entryability/EntryAbility.ets
│   │   ├── pages/Index.ets              # 主界面与保存交互
│   │   ├── common/Constants.ets         # 尺寸/背景色/错误码
│   │   └── utils/IdPhotoProcessor.ets   # 核心处理流水线
│   └── resources/base/
│       ├── element/{string,color}.json
│       ├── media/startIcon.png
│       └── profile/main_pages.json
├── build-profile.json5                  # compatibleSdkVersion 5.0.1(13) / targetSdkVersion 6.0.1(21)
├── oh-package.json5
└── hvigorfile.ts
```

## 构建与运行（本机已实测通过）

本机环境：DevEco Studio **6.0.1.260**，内置 SDK **HarmonyOS 6.0.1 / API 21**。已用命令行完成一次完整编译：

```
BUILD SUCCESSFUL in 11 s 838 ms
产物：entry/build/default/outputs/default/entry-default-unsigned.hap（93KB，未签名）
```

### 在 DevEco Studio 中打开并运行

1. 启动 DevEco Studio → `File > Open` → 选中 `IdPhotoMaker` 目录（注意选工程根目录，不是 entry）。
2. 首次打开会提示工程配置升级/依赖安装，**确认即可**（配置已按 DevEco 6.0 格式调整，无需手动改）。
3. 等待 `ohpm install` 完成（需联网；离线时可从有网机器同步 `oh_modules`）。
4. 用 USB 连接**真机**（主体分割不支持模拟器），在开发者选项中开启 USB 调试。
5. 工具栏选择设备 → 点 `Run`（▶）。首次运行需在真机上安装 HAP。
6. 真机要求：HarmonyOS NEXT 5.0.1（API 13）及以上，设备地区为中国大陆。

### 命令行编译（可选，已验证）

```bash
cd D:/WorkBuddy/2026-12-04-13-54-19/IdPhotoMaker
export DEVECO_SDK_HOME="D:/Program Files/Huawei/DevEco Studio/sdk"
export JAVA_HOME="D:/Program Files/Huawei/DevEco Studio/jbr"
export PATH="$JAVA_HOME/bin:$PATH"
"D:/Program Files/Huawei/DevEco Studio/tools/hvigor/bin/hvigorw.bat" \
  assembleHap --mode module -p product=default -p module=entry@default --no-daemon
```

### 编译警告说明（无需处理）

- `packToData is supported since SDK version 13`：已把 `compatibleSdkVersion` 提到 5.0.1(13) 消除风险；增量编译可能仍显示旧缓存提示，DevEco 全新打开会自动刷新。
- `showToast has been deprecated`：API 21 中的兼容性提示，运行不受影响。
- `To use this API, you need to apply for the permissions: ohos.permission.WRITE_IMAGEVIDEO`：这是静态检查器对 `createAsset` 的通用提示。本应用通过 `SaveButton` 安全控件获得临时授权，**不要**因此去申请该受限权限，否则上架审核大概率被拒。

### 关于「生成的照片模糊」

先说结论：**100KB 对一寸照（295×413）不是模糊原因**。实测这张照片缩到一寸尺寸后：

| JPEG 质量 | 文件大小 |
|-----------|---------|
| 100 | 98.3 KB |
| 95 | 39.1 KB |
| 90 | 26.1 KB |
| 70 | 13.9 KB |

程序用二分法在 100KB 目标下会把质量推到接近 100，压缩几乎没有损失。真正影响观感的是**人像在画面中的占比**——原实现用自动构图把整个人（含大量背景）框进去，人像缩小后再缩到 295×413，细节自然少。

**解决办法**：新增自定义裁剪框，把白框拖到只框住头肩，人像占满画面后再输出，清晰度明显提升。裁剪框比例锁定证件照尺寸，不会拉伸变形。

注意：裁剪框不要缩得太小（低于原图 25% 宽），否则是从小区域放大，反而更糊。UI 已做下限保护。若追求更高像素，可在 `Constants.ets` 的 `ID_PHOTO_SPECS` 里把 `widthPx/heightPx` 调大（如按 600dpi 换算），但那会超出标准证件照规格，一般不建议。

### 已修复：真机生成时闪退（THREAD_BLOCK_6S）

- **现象**：Mate 70 Pro 真机点「生成证件照」后闪退，FaultLog 显示 `Reason:THREAD_BLOCK_6S`，进程内存 412MB。
- **根因**：原实现在 `4000×3000`（1200 万像素）原图上逐像素做 RGBA 混合，每个像素 3 次 `Math.round`（共 3600 万次函数调用），同步阻塞主线程超过 6 秒，被系统 watchdog 强杀。
- **修复**：
  1. 抠图前先 `scale` 到工作尺寸（长边 ≤ `ID_WORK_MAX_SIDE = 1600px`，约 192 万像素），像素量降为原来的 1/6。证件照输出仅 295~600px，1600px 输入对分割精度和画质都足够。
  2. 逐像素混合改为整数运算：`(src*a + bg*(255-a) + 127) / 255`，去掉浮点和 `Math.round`。
- **验证**：命令行编译 `BUILD SUCCESSFUL`；真机效果待用户复测。

### 已修复：选图后裁剪预览区消失、无法拖拽

- 现象：选图后第 1 步卡片塌成 0 高，只看到「2. 选择尺寸」，裁剪框和滑块全不见。
- 根因：`selectImage()` 先设置 `selectedUri` 触发 UI 重建，此时 `sourceW/sourceH` 仍为 0，Stack 高度 `previewBoxW * sourceH / sourceW` 变成 `NaN`；`onAreaChange` 收到异常布局回调把 `previewBoxW` 清零，此后高度恒为 0。
- 修复：Stack 高度改用 `.aspectRatio(sourceW / sourceH)`，不再让 `previewBoxW` 参与高度计算；`onAreaChange` 只在宽度 > 0 且有限时更新；`sourceW/sourceH` 未就绪时显示占位卡片。
- 后续：预览区恢复后仍卡在「正在读取图片尺寸…」。原因是界面把 Picker 返回的 `content://` URI 直接传给 `image.createImageSource()`，部分真机读不到；改为 `fileIo.open(uri, READ_ONLY)` 取 fd 再 `createImageSource(fd)`，与处理器路径一致。同时占位卡片直接显示具体错误，避免被后续状态文字覆盖。

### 已修复：ohpm install 报 hamock 找不到

若在 DevEco 的 Build 面板看到 `ohpm ERROR: NOTFOUND package '@ohos/hamock@1.0.1-rc2'`：

- **原因**：工程模板带了该版本引用，但 ohpm 仓库实际只有 `1.0.0-rc` 与 `1.0.0`，且本工程没有任何单元测试代码，用不到 mock 框架。
- **处理**：已从 `oh-package.json5` 的 `devDependencies` 中删除 `@ohos/hamock`，仅保留 `@ohos/hypium`（1.0.18）。命令行 `ohpm install --all` 已验证成功，重新编译 `BUILD SUCCESSFUL`。
- DevEco 中如遇此报错，点一次 `File > Sync and Refresh Project`（或重新打开工程）即可刷新。

### 自定义尺寸与背景色

- 尺寸网格最后一项是「自定义」，点击后展开宽、高输入框，并可切换「毫米 / 像素」两种单位。
- 毫米模式换算公式：`像素 = 毫米 ÷ 25.4 × 300`（四舍五入），例如 25×35mm → 295×413px；范围 10~200mm。
- 像素模式直接输出输入值，不再换算；范围 20~3000px。注意抠图工作图长边上限是 1600px（见下方闪退修复），超过 1600px 属于插值放大，不会增加真实细节。
- 切换单位时自动把当前规格换算后回填输入框，无需重新输入。
- 输入为空或越界时回退到一寸默认值（25×35mm / 295×413px），不会崩溃。
- 修改尺寸值或切换规格都会按新比例重置裁剪框，避免框选比例与输出比例不一致导致拉伸。
- 浅蓝背景为 `#99CCFF`（RGB 153,204,255）。新增颜色只需在 `Constants.ets` 的 `ID_BG_OPTIONS` 加一行；色块区已改为 `Flex + FlexWrap.Wrap`，继续增加也不会挤出屏幕。
- 第一项「原图」是默认选中项，`keepOriginal: true`。此时 `IdPhotoProcessor.process()` 收到 `bgRgb = undefined`，**跳过逐像素合成**，直接裁剪缩放源图，保留原本的背景。手动框选 + 原图背景时会完全跳过分割模型初始化，速度最快。

### 已修复：生成图噪点偏多、看起来糊（画质劣化）

- 现象：人像已占满画面、质量 q≈99，但头发/眼镜框有明显颗粒，观感糊。
- 诊断：拿真机生成图与「原图直接缩放」对比高频能量（拉普拉斯 >50 占比），生成图 10.54% vs 原图 4.81%。用 PIL 模拟各种缩放算法后定位：**NEAREST 最近邻插值 = 11.20%**，与实测吻合；BILINEAR 仅 2.89%。结论是 `PixelMap.scale()` 在大幅缩小时退化成最近邻采样，锯齿噪点被误认为"模糊"。锐度指标虚高 3.5 倍也是这些噪点贡献的。
- **第一版修复失败**：曾尝试两条捷径——(a) 原图模式用 `createPixelMap({ desiredRegion, desiredSize })` 解码阶段一步到位，真机上直接生成失败；(b) 换背景模式用 `scaleDownSmoothly()` 分级缩放，真机仍有明显颗粒。根因分别是：同时指定 `desiredRegion` + `desiredSize` 时的正确行为依赖 API 18 的 `cropAndScaleStrategy`（我们是 API 13），而 `scale()` 的最近邻退化与缩放幅度无关，分级也绕不开。
- **第二版修复仍不够**：改用自写双线性插值后，噪点从 10.46% 降到 7.88%（有改善但仍偏柔）。诊断发现双线性只采样 2×2 邻域，而目标 295px 对应工作图约 4~5px——**缩小超过 2 倍时采样不足会产生混叠**，实测朴素双线性 8.42% 与最近邻 8.83% 接近。
- **最终修复（当前实现）**：彻底不用 `PixelMap.scale()`，改三步走：
  1. 用 `imageSource.createPixelMap({ desiredSize })` 让**解码器一次性**把原图缩到工作尺寸（长边 ≤1600px），走解码器高质量重采样，同时避免主线程对 4000×3000 全图做逐像素循环。
  2. 新增 `resampleAndComposite()`：**自己实现面积平均（box filter）**，把「裁剪 + 缩放到目标尺寸 + matting 背景合成」合并成一个循环。对每个目标像素覆盖的整个源区域按面积加权求和，才是正确的抗锯齿下采样。背景合成在源像素级先做（先 alpha 混合再平均），边缘过渡更自然。目标图仅约 12 万像素，主线程开销可控。
  3. 压缩一次命中：先以 quality=100 编码一次，满足目标 KB 就直接返回。
- 效果验证（PIL 模拟同参数流程，高频噪点 >50 占比）：

  | 算法 | 高频噪点 |
  |------|---------|
  | `PixelMap.scale()` 最近邻（初版） | 10.54%（真机） |
  | 朴素双线性（第二版） | 8.42%（真机 7.88%~8.88%） |
  | **面积平均（当前）** | **4.36%**（真机 4.63%~5.18%） |
  | 原图本身 | 3.25% |
  | 理论最优（PIL LANCZOS 先裁剪后缩放） | 2.51% |

  真机实测已贴近面积平均的理论值，继续换插值算法收益很小；再提升需靠更高输出分辨率或改善原始照片。

- 副产品：`calcCropRegion()` 中一处比例笔误（`cropW = cropH / targetRatio`）已修正为乘号。

### 关键 API 等级

| API | 起始版本 | 说明 |
|-----|---------|------|
| `subjectSegmentation` | API 12 | `@kit.CoreVisionKit`，端侧运行 |
| `SaveButton` | API 10 | 安全控件，免权限写相册 |
| `PhotoViewPicker` | API 10 | 系统图库选择器 |
| `imagePacker.packToData` | API 13 | JPEG 编码压缩（Promise 重载从 13 起） |
| `image.createPixelMap` | API 8；`srcPixelFormat` 参数 API 12 | 指定 `srcPixelFormat`/`pixelFormat` |

## 已核对的平台约束

- 主体分割输入图：宽高 20–9000px，宽高比 ≤ 3:1，主体面积 ≥ 原图 0.5%，建议 720p 以上。
- 服务区域：**仅中国境内**，香港特别行政区、澳门特别行政区、中国台湾除外。
- 不支持模拟器，必须用真机。
- 同一特性不支持同一用户并发调用；界面用 `isProcessing` 做了串行保护。
- 目标 SDK 为 API 21，最低兼容 5.0.1(13)。`SaveButton.onClick` 在 API 21 下仍兼容 `(event, result)` 回调签名（编译已通过）。

## 上架 AppGallery 实操步骤（DevEco 6.0.1 / 26.x，云签名路径）

本机 DevEco 版本 6.0.1.260 属于华为文档中的「26.0.0 及以上」——**上架时由 DevEco 自动云签名，不需要手动申请 .cer/.p7b 证书**。当前工程里的 debug 自动签名只用于真机调试，不参与上架。

### 第 0 步：准备材料（先做完再动手）

| 材料 | 说明 | 状态 |
|------|------|------|
| 华为开发者账号 + 实名认证 | 个人用身份证，企业用营业执照；实名是发布硬门槛 | 需你确认 |
| 隐私政策链接 | **硬性要求**，必须是公网可访问的 URL | 需准备 |
| 应用截图 | 至少 3 张，真机截取选图→裁剪→生成→保存界面 | 需准备 |
| 应用图标 | 已生成 `AppScope/resources/base/media/app_icon.png` | 已有 |
| APP 备案号 | **本应用纯单机、不联网，按华为审核指南属"单机应用"无需备案**；若日后加联网功能则必须补 | 免 |

隐私政策正文要点（本应用实际情况）：照片仅在设备本地处理，不上传服务器、不留存、不共享给第三方；使用系统端侧人像分割能力；不使用其他权限；可写成静态网页托管在任意可用的公开 URL。

### 第 1 步：注册与实名

1. 打开 https://developer.huawei.com → 注册华为账号 → 进入开发者联盟完成实名认证（个人：身份证 + 人脸识别；企业：营业执照）。
2. 实名审核通常 1~2 个工作日。

### 第 2 步：AGC 创建应用

1. 打开 https://developer.huawei.com/consumer/cn/appgallery-connect/ → 登录 → 「我的应用」→「新建」。
2. 应用类型选 **HarmonyOS 应用**，填写应用名称「证件照工坊」。
3. **包名必须填 `com.lulu.idphoto.studio`**，与 `AppScope/app.json5` 完全一致。若提示已被占用，改包名需同步修改 `app.json5` 的 `bundleName` 后重新编译。
4. 分类建议选「摄影/图片处理」或「工具」；分级问卷按实际内容填写。
5. 在应用信息里填隐私政策 URL、上传截图和图标。

### 第 3 步：DevEco 构建 Release APP 包

1. 打开工程 `D:\WorkBuddy\2026-12-04-13-54-19\IdPhotoMaker`。
2. 上传前在 DevEco 顶部工具栏的**小靶心/设置图标**（`entry` 左边）弹出的浮层里，把 `Build Mode` 明确设为 `release`。右上角不显示文字，藏在这个图标里；`entry` 是模块选择，设备名下拉不是 Build Mode。`Upload Product` 会校验 IDE 当前 Build Mode，debug/默认模式会报 `The build configuration of the current Build Mode cannot be uploaded`。
3. 菜单栏 `Build > Build Hap(s)/APP(s) > Build APP(s)`。
   - **不要选 Build HAP(s)**——上架需要 `.app`（APP Pack），不是 `.hap`。
   - Build APP(s) 构建出来默认是 Release 类型。
4. 等待构建完成，产物在 `build/outputs/default/` 下，形如 `IdPhotoMaker-default-release.app`。

### 第 4 步：上传并由 DevEco 自动签名

1. 菜单栏 `Build > Upload Product`，若未登录先点 `Sign in` 登录同一个华为开发者账号。
2. 确认用户名称和团队信息 → 从已构建的 App 包列表选中刚才的包 → 点 `Distribute App`。
3. 上传类型选 **AppGallery Connect**（使用云管理证书重新签名，上传用于测试和发布，同时上传符号表）。
4. 若应用尚未在 AGC 注册，弹窗里可直接在 DevEco 中创建/关联：Project 选团队项目，App type 从包里读，填 App name、package name、分类、设备类型。
5. 签名方式选 **Automatically manage signing**（云管理证书，推荐；DevEco 会自动重新签名）。
6. 上传成功后，DevEco 会显示跳转到 AGC 查看上传记录和检测结果——**务必看一眼检测是否通过**。
7. 地域限制：此上传功能仅支持中国境内（港澳台除外）。

### 第 5 步：AGC 提交审核

1. 回到 AGC →「我的应用」→ 刚创建的应用 →「版本信息」/「软件包管理」→ 确认上传的包。
2. 建议先点「启动自检」（云测试）：自动检测兼容性、稳定性、性能、隐私，能提前发现多数驳回项。
3. 确认应用信息：名称、图标、截图、简介、隐私政策 URL、分级问卷一致。
4. 点「提交审核」。正式版本审核一般 1~3 个工作日，多数 24 小时内出结果。

### 常见上传报错：Invalid profile

`Upload Product` 里出现红字 `Invalid profile.`，说明当前包里的 `.p7b`（Profile）不能用于发布：可能仍是真机调试时自动生成的 debug Profile、属于别的应用、已删除/过期，或与证书不匹配。本工程 `build-profile.json5` 里目前保存的是 `Automatically generate signature` 生成的 `debugKey`，**只能真机调试，不能上架**。

处理顺序：

1. 先取消上传。进入 `File > Project Structure > Project > Signing Configs > default`。
2. DevEco 6（26.x）优先用云签名：确认登录的是同一个华为开发者账号，关联到 AGC 里已创建的 `com.lulu.idphoto.studio`；如果上传/签名弹窗出现 `Automatically manage signing`，选它（云管理证书），不要选 debug 自动签名。
3. 若当前 DevEco 的上传窗口没有云签名选项（老式 Upload Product 弹窗），改走手动发布签名：在 AGC 为 `com.lulu.idphoto.studio` 申请**发布证书 + 发布 Profile**，在 `Signing Configs` 里取消 `Automatically generate signature`/`Associate with registered application`，填入发布用 `.p12`、`.cer`、`.p7b`、`keyAlias` 与密码，`Sign Alg` 固定 `SHA256withECDSA`。
4. 保存后重新 `Build APP(s)`，再 `Build > Upload Product`。

不要把 debug Profile、别人应用的 Profile 或过期的 Profile 打进上架包；也不要用 debugKey 签出来的包直接上传。

### 常见构建报错：11014003 / init keystore failed

` keystore password was incorrect ` 表示 `Signing Configs` 里的 **Store File 与密码/别名不是同一套**。典型情况是只换了新的发布证书和 Profile，但 `Store File` 还指向 `C:\Users\admin\.ohos\config` 下老的自动签名 `.p12`。

处理：在 `File > Project Structure > Project > Signing Configs > default` 里，`Store File` 必须选 `Build > Generate Key and CSR` 生成的那个 `.p12`（本项目为 `signing/idphoto-release.p12`），然后填入**明文** Store Password、Key Alias、Key Password；不要在界面里粘贴 `build-profile.json5` 中 `00000019...` 开头的加密串。改完重新 `Build APP(s)`。

### 上架特别注意事项（本项目专属）

- **隐私政策必填且与功能一致**：写明照片本地处理、不上传、不留存；提及使用系统端侧人像分割能力。
- **不要申请 `WRITE_IMAGEVIDEO`**：本应用 `requestPermissions` 为空，保存用 `SaveButton` 安全控件。审核器对 `createAsset` 的静态提示不要当真，申请该受限权限反而容易被拒。
- **功能唯一性**：审核指南明确「已有较多类似应用」的类别（计算器、计时器等）易被拒。证件照类相对正常，但简介要突出"自定义裁剪 + 指定文件大小 + 端侧抠图"这些具体差异点，别写成泛泛的"照片美化工具"。
- **地域**：主体分割能力仅中国境内可用。上架地区不要勾选港澳台；若必须覆盖，需换掉该能力。
- **包名唯一性**：`com.lulu.idphoto.studio` 含个人标识，但仍需 AGC 实际校验；占用则换名。
- **截图与功能一致**：截图里展示的功能必须真实存在（自定义尺寸、毫米/像素切换、背景色、保存相册），不要用不存在的功能做宣传。
- 上架审核以华为最终意见为准；被驳回时按具体驳回理由改，常见是应用信息描述与实际功能不符、隐私政策不全。

## 上架自检「待优化」处理（分层图标 + 边界动效）

AGC 上传后「软件包管理 → 上架自检」出现两项待优化，均为**警告级、不阻断审核**，但华为审核常较真图标，建议修掉后重新上传：

1. **应用图标未通过：图标需分层、1024×1024**
   - 根因：原先是单层 216×216 图标，且 `module.json5` 的 abilities 里配了 `icon: $media:startIcon`，其优先级高于 `app.json5`，自检扫到的是这张单层图。
   - 修复：
     - 在 `AppScope/resources/base/media/` 新增 `foreground.png` 与 `background.png`（各 1024×1024，背景实色无透明无圆角、前景透明底人像居中，圆角由系统蒙版生成、不自行裁切、不加内边距）。
     - 同目录新增 `app_layered_image.json`：
       ```json
       { "layered-image": { "background": "$media:background", "foreground": "$media:foreground" } }
       ```
     - `AppScope/app.json5` 的 `icon` 改为 `$media:app_layered_image`。
     - 删除 `entry/src/main/module.json5` abilities 里的 `icon` 字段（避免覆盖 app.json5 的分层图标）；`startWindowIcon` 保留单层即可，不受此项影响。
   - 已用脚本 `generate_layered_icon.py` 生成资源，`assembleHap` 编译打包通过。

2. **滑动特效警示：滑动到边界应有反馈动效**
   - 根因：主 `Scroll()` 未显式声明边缘效果。
   - 修复：`Scroll()` 容器属性链末尾加 `.edgeEffect(EdgeEffect.Spring)`（默认即 Spring，但静态自检要求显式声明）。

注意：`app_icon_for_agc.png`（AGC 应用信息里上传的商店展示图标）与包内桌面图标是两回事，前者仍保持 216×216；自检指的是包内资源。

## 验证状态

- **已完成**：
  - ArkTS 静态审查（API 签名对照 SDK 声明文件、状态管理 V1、ForEach key、命名保留字、kit 导入路径）；工程配置适配 DevEco 6.0。
  - 命令行完整编译成功，`BUILD SUCCESSFUL`，HAP 产物结构校验通过。
  - **真机验证通过**：Mate 70 Pro（HarmonyOS NEXT）上选图、自定义裁剪、抠图换背景（原图/浅蓝）、指定 KB 生成、保存相册全链路可用；画质经多轮迭代，高频噪点从 10.54% 降至 4.63%（贴近面积平均理论值 4.36%）。
- **未完成**：release 签名与 AppGallery 提交（需开发者账号实名 + 隐私政策链接，见上方上架步骤）。


---

## GitHub 源码使用说明

本仓库为脱敏后的源码快照，不包含发布签名材料（`.p12` / `.cer` / `.p7b`）、构建产物和依赖目录。

用 DevEco Studio 6.0.1 打开本目录后：

1. 执行 `File > Project Structure > Project > Signing Configs`，使用你自己的华为账号自动生成调试签名。
2. 执行 `Build > Build Hap(s)/APP(s) > Build APP(s)` 构建安装包。
3. 真机调试需在 `File > Project Structure > Project > Signing Configs` 中勾选自动签名，并在开发者模式下开启 USB 调试。
4. 上架 AGC 需自行申请发布证书与发布 Profile，详见上文「上架流程」章节。

`build-profile.json5` 中的 `signingConfigs` 已清空，DevEco 会在配置签名时自动回填。
