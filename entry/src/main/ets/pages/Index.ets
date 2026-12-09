import { image } from '@kit.ImageKit';
import { promptAction } from '@kit.ArkUI';
import { common, Want } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { IdPhotoProcessor } from '../utils/IdPhotoProcessor';
import {
  ID_PHOTO_SPECS, ID_BG_OPTIONS, IdPhotoSpec, IdBgOption, IdRgb,
  IdPhotoError, IdCropRect, buildIdSpecFromMm,
  buildIdSpecFromPx, specWithDpi, ID_CUSTOM_MM_MIN, ID_CUSTOM_MM_MAX,
  ID_CUSTOM_PX_MIN, ID_CUSTOM_PX_MAX, ID_CUSTOM_SPEC_ID,
  ID_PRIVACY_URL, ID_ABOUT_NAME, ID_ABOUT_EMAIL,
  ID_CUSTOM_BG_ID, rgbToHex, ID_DPI, ID_DPI_MIN, ID_DPI_MAX
} from '../common/Constants';

const DOMAIN: number = 0x0000;
/** 裁剪框最小宽度占图片比例（允许用户精细取景到很小区域；过小会导致输出放大画质下降，由用户自行权衡） */
const CROP_MIN_RATIO: number = 0.02;
/** 预览视图缩放范围：1=适应预览区，可放大到 3 倍、缩小到 0.5 倍（仅影响显示，不改裁剪坐标） */
const VIEW_SCALE_MIN: number = 0.5;
const VIEW_SCALE_MAX: number = 3;
/** 隐私政策同意状态持久化键（PersistentStorage，首次启动只弹一次） */
const ID_PRIVACY_AGREED_KEY: string = 'idPrivacyAgreed';

// 应用启动前持久化隐私同意状态：默认未同意，首次启动弹窗，同意后不再弹出
PersistentStorage.persistProp(ID_PRIVACY_AGREED_KEY, false);

@Entry
@Component
struct Index {
  @State selectedUri: string = '';
  @State selectedSpecIndex: number = 0;
  @State selectedBgIndex: number = 0;
  /** 自定义背景色 RGB 分量（0~255），选中「自定义」时生效 */
  @State customR: number = 255;
  @State customG: number = 255;
  @State customB: number = 255;
  @State targetKbText: string = '100';
  @State customWidthText: string = '25';
  @State customHeightText: string = '35';
  /** 自定义尺寸单位：false=毫米（按当前 dpi 换算），true=直接输入像素 */
  @State customUnitIsPx: boolean = false;
  /** 输出精度 DPI：预设与自定义毫米尺寸按它换算像素；默认 300 */
  @State dpiText: string = '300';
  @State statusText: string = '请选择一张正面照片开始制作';
  @State sourceErrorText: string = '';
  @State isProcessing: boolean = false;
  @State resultPixelMap: image.PixelMap | undefined = undefined;
  @State resultSizeText: string = '';
  /** 是否已同意隐私政策，持久化保存；false 时显示首次启动弹窗 */
  @StorageLink('idPrivacyAgreed') privacyAgreed: boolean = false;

  // 裁剪框：归一化 0~1 坐标，相对原图
  @State cropX: number = 0;
  @State cropY: number = 0;
  @State cropW: number = 1;
  @State cropH: number = 1;
  @State sourceW: number = 0;
  @State sourceH: number = 0;
  @State cropInitialized: boolean = false;
  @State previewBoxW: number = 320; // 预览区宽度(vp)，onAreaChange 更新
  /** 预览缩放倍数：1=适应，>1 放大看清细节 */
  @State viewScale: number = 1;
  /** 预览平移偏移(vp)：放大后可拖动看到图片边角。仅用于显示 */
  @State viewOffsetX: number = 0;
  @State viewOffsetY: number = 0;
  /**
   * 取景框视觉宽度占预览区的比例(0~1)，与视图缩放解耦。
   * 框画在缩放层内部，视觉宽度 = cropW × viewScale；要保持框在屏幕上大小固定，
   * 需 cropW = cropVisualRatio / viewScale。放大视图时框住的原图区域变小=精细取景。
   */
  @State cropVisualRatio: number = 1;

  private resultData: ArrayBuffer = new ArrayBuffer(0);
  private dragStartX: number = 0;
  private dragStartY: number = 0;
  private pinchBaseScale: number = 1; // 捏合/平移手势开始时的缩放基数
  private panBaseX: number = 0;       // 手势开始时的平移基数
  private panBaseY: number = 0;

  aboutToDisappear(): void {
    if (this.resultPixelMap !== undefined) {
      this.resultPixelMap.release();
      this.resultPixelMap = undefined;
    }
  }

  /** 系统图库选择器，免 READ_IMAGEVIDEO 权限 */
  private async selectImage(): Promise<void> {
    try {
      const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
      if (result.photoUris.length > 0) {
        this.selectedUri = result.photoUris[0];
        this.clearResult();
        this.sourceErrorText = '';
        this.sourceW = 0;
        this.sourceH = 0;
        await this.initCropFromSource();
        if (this.sourceW > 0 && this.sourceH > 0) {
          this.statusText = '照片已选择，请调整裁剪框框住头肩，再点「生成证件照」';
        } else if (this.sourceErrorText.length === 0) {
          this.sourceErrorText = '读取图片尺寸失败：未获取到有效尺寸';
          this.statusText = this.sourceErrorText;
        }
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      this.statusText = `选图失败：${e.message ?? '未知错误'}`;
    }
  }

  private clearResult(): void {
    if (this.resultPixelMap !== undefined) {
      this.resultPixelMap.release();
      this.resultPixelMap = undefined;
    }
    this.resultData = new ArrayBuffer(0);
    this.resultSizeText = '';
  }

  /** 用系统浏览器打开隐私政策网页（隐式 Want，无需配置 App Linking 域名校验） */
  private openPrivacyPolicy(): void {
    try {
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: ID_PRIVACY_URL
      };
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.startAbility(want).catch((err: BusinessError) => {
        promptAction.showToast({ message: `打开隐私政策失败：${err.message ?? '未知错误'}` });
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      promptAction.showToast({ message: `打开隐私政策失败：${e.message ?? '未知错误'}` });
    }
  }

  /** 用户不同意隐私政策时退出应用 */
  private declinePrivacy(): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.terminateSelf().catch((err: BusinessError) => {
        promptAction.showToast({ message: `退出失败：${err.message ?? '未知错误'}` });
      });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      promptAction.showToast({ message: `退出失败：${e.message ?? '未知错误'}` });
    }
  }

  /**
   * 当前生效的背景 RGB：
   * - 原图 → undefined（处理器跳过换背景）
   * - 自定义 → RGB 滑块当前值
   * - 其余预设 → 选项内置 rgb
   */
  private currentBgRgb(): IdRgb | undefined {
    const bg: IdBgOption = ID_BG_OPTIONS[this.selectedBgIndex];
    if (bg.keepOriginal === true) {
      return undefined;
    }
    if (bg.id === ID_CUSTOM_BG_ID) {
      return { r: this.customR, g: this.customG, b: this.customB };
    }
    return bg.rgb;
  }

  /** 背景色块显示用 hex：自定义项实时反映滑块颜色 */
  private bgOptionHex(bg: IdBgOption): string {
    if (bg.id === ID_CUSTOM_BG_ID) {
      return rgbToHex({ r: this.customR, g: this.customG, b: this.customB });
    }
    return bg.hex;
  }

  /** 按 id 查原列表索引：分两排后 filter 得到的 index 与原数组不一致，用它定位选中态 */
  private bgIndexById(id: string): number {
    return ID_BG_OPTIONS.findIndex((bg: IdBgOption): boolean => bg.id === id);
  }

  /** 当前生效 DPI：输入非法或越界回退 300 */
  private currentDpi(): number {
    const d: number = Number(this.dpiText);
    return (Number.isFinite(d) && d >= ID_DPI_MIN && d <= ID_DPI_MAX) ? Math.round(d) : ID_DPI;
  }

  /** 当前生效规格：选中自定义时按输入值和单位实时构造；预设按当前 dpi 重算像素 */
  private currentSpec(): IdPhotoSpec {
    const preset: IdPhotoSpec = ID_PHOTO_SPECS[this.selectedSpecIndex];
    if (preset.id === ID_CUSTOM_SPEC_ID) {
      return this.buildCustomSpec();
    }
    return specWithDpi(preset, this.currentDpi());
  }

  /** 自定义规格：毫米按当前 dpi 换算，像素直接使用；越界回退一寸默认值 */
  private buildCustomSpec(): IdPhotoSpec {
    const w: number = Number(this.customWidthText);
    const h: number = Number(this.customHeightText);
    const dpi: number = this.currentDpi();
    if (this.customUnitIsPx) {
      const pxW: number = (Number.isFinite(w) && w >= ID_CUSTOM_PX_MIN && w <= ID_CUSTOM_PX_MAX)
        ? Math.round(w) : 295;
      const pxH: number = (Number.isFinite(h) && h >= ID_CUSTOM_PX_MIN && h <= ID_CUSTOM_PX_MAX)
        ? Math.round(h) : 413;
      // 直接输像素时输出像素不变，dpi 只用于反算显示的毫米值
      return buildIdSpecFromPx(pxW, pxH, dpi);
    }
    const mmW: number = (Number.isFinite(w) && w >= ID_CUSTOM_MM_MIN && w <= ID_CUSTOM_MM_MAX)
      ? w : 25;
    const mmH: number = (Number.isFinite(h) && h >= ID_CUSTOM_MM_MIN && h <= ID_CUSTOM_MM_MAX)
      ? h : 35;
    return buildIdSpecFromMm(mmW, mmH, dpi);
  }

  /** DPI 变化后按新比例重算裁剪框（保留取景中心与视图缩放） */
  private onDpiChange(): void {
    if (this.cropInitialized) {
      this.applyVisualRatio(this.cropVisualRatio);
    }
  }

  /** 自定义值变化后，按新比例重算裁剪框（保留取景中心与视图缩放） */
  private onCustomValueChange(): void {
    const preset: IdPhotoSpec = ID_PHOTO_SPECS[this.selectedSpecIndex];
    if (preset.id !== ID_CUSTOM_SPEC_ID) {
      return;
    }
    const w: number = Number(this.customWidthText);
    const h: number = Number(this.customHeightText);
    const min: number = this.customUnitIsPx ? ID_CUSTOM_PX_MIN : ID_CUSTOM_MM_MIN;
    const max: number = this.customUnitIsPx ? ID_CUSTOM_PX_MAX : ID_CUSTOM_MM_MAX;
    const valid: boolean = Number.isFinite(w) && Number.isFinite(h) &&
      w >= min && w <= max && h >= min && h <= max;
    if (valid) {
      this.applyVisualRatio(this.cropVisualRatio);
    }
  }

  /** 切换单位时把当前规格换算后回填输入框，用户无需重输 */
  private switchCustomUnit(toPx: boolean): void {
    if (this.customUnitIsPx === toPx) {
      return;
    }
    const spec: IdPhotoSpec = this.currentSpec(); // 必须先按旧单位取值
    this.customUnitIsPx = toPx;
    if (toPx) {
      this.customWidthText = `${spec.widthPx}`;
      this.customHeightText = `${spec.heightPx}`;
    } else {
      this.customWidthText = `${spec.widthMm}`;
      this.customHeightText = `${spec.heightMm}`;
    }
    this.onCustomValueChange();
  }

  /**
   * 读取原图尺寸，并把裁剪框初始化为最大内接证件照比例。
   * 必须用 fileIo.open 拿 fd 再 createImageSource：Picker 返回的 content:// URI
   * 直接传给 createImageSource 在部分真机上读不到，而 fd 方式与处理器一致、已验证可用。
   */
  private async initCropFromSource(): Promise<void> {
    let srcFile: fileIo.File | undefined = undefined;
    let source: image.ImageSource | undefined = undefined;
    try {
      srcFile = await fileIo.open(this.selectedUri, fileIo.OpenMode.READ_ONLY);
      source = image.createImageSource(srcFile.fd);
      const info: image.ImageInfo = await source.getImageInfo();
      this.sourceW = info.size.width;
      this.sourceH = info.size.height;
      this.resetCropToDefault();
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      this.sourceErrorText = `读取图片尺寸失败：${e.message ?? '未知错误'}`;
      this.statusText = this.sourceErrorText;
    } finally {
      if (source !== undefined) {
        source.release();
      }
      if (srcFile !== undefined) {
        await fileIo.close(srcFile.fd);
      }
    }
  }

  /** 裁剪框重置：按当前证件照比例取原图最大内接矩形 */
  private resetCropToDefault(): void {
    if (this.sourceW <= 0 || this.sourceH <= 0) {
      return;
    }
    const spec: IdPhotoSpec = this.currentSpec();
    const targetRatio: number = spec.widthPx / spec.heightPx;
    const imgRatio: number = this.sourceW / this.sourceH;

    let w: number;
    let h: number;
    if (imgRatio > targetRatio) {
      // 图更宽：高度占满，宽度按比例
      h = 1;
      w = targetRatio * this.sourceH / this.sourceW;
    } else {
      // 图更高：宽度占满，高度按比例
      w = 1;
      h = this.sourceW / (targetRatio * this.sourceH);
    }
    this.cropW = w;
    this.cropH = h;
    this.cropX = (1 - w) / 2;
    this.cropY = (1 - h) / 2;
    this.cropInitialized = true;
    this.viewScale = 1;  // 重设裁剪框时回到适应视图
    this.viewOffsetX = 0;
    this.viewOffsetY = 0;
    // 适配视图下，框视觉占比 = 原图占比
    this.cropVisualRatio = w;
  }

  /**
   * 当前视图下裁剪框能达到的最大视觉宽度占比（原图最大内接框 × 视图缩放）。
   * 框宽高比被证件照比例锁死，最大框由"高度先占满"或"宽度先占满"决定：
   * - 图更宽(imgRatio>targetRatio)：高度占满，框宽度 wMax=targetRatio×sourceH/sourceW(<1)
   * - 图更高：宽度占满，wMax=1
   * 视图放大后视觉宽度会同步放大，且不截断到 1——放大本就是看局部，框可以超出视口，
   * 用户靠双指平移去看框的边。用它把滑块 0~100 映射到真实视觉占比，滑块全程有效。
   */
  private maxVisualRatio(): number {
    if (this.sourceW <= 0 || this.sourceH <= 0) {
      return 1;
    }
    const spec: IdPhotoSpec = this.currentSpec();
    const targetRatio: number = spec.widthPx / spec.heightPx;
    const imgRatio: number = this.sourceW / this.sourceH;
    let wMax: number = 1;
    if (imgRatio > targetRatio) {
      wMax = targetRatio * this.sourceH / this.sourceW;
    }
    return wMax * this.viewScale;
  }

  /**
   * 按"视觉占比"重设裁剪框：cropVisualRatio 是框相对预览区宽度的占比，与视图缩放无关。
   * 因为框画在缩放层内部，视觉宽度 = cropW × viewScale，所以原图宽度 cropW = 视觉占比 / viewScale。
   * 这样视图放大 v 倍时，同样的滑块位置框住的仍是屏幕上同样大小的区域（原图区域自动变小=精细取景），
   * 不会再出现"取景跟着视图被放大、调不小"的问题。
   * 注意 ratio 是"真实视觉占比"，由滑块调用方用 maxVisualRatio() 换算后再传入。
   */
  private applyVisualRatio(ratio: number): void {
    if (!this.cropInitialized) {
      return;
    }
    const spec: IdPhotoSpec = this.currentSpec();
    const targetRatio: number = spec.widthPx / spec.heightPx;
    const cx: number = this.cropX + this.cropW / 2;
    const cy: number = this.cropY + this.cropH / 2;

    // 视觉占比 → 原图归一化宽度（除以当前缩放）
    let w: number = ratio / this.viewScale;
    w = Math.max(CROP_MIN_RATIO, Math.min(w, 1));
    let h: number = w * this.sourceW / (targetRatio * this.sourceH);

    // 高度越界则反向约束宽度
    if (h > 1) {
      h = 1;
      w = targetRatio * this.sourceH / this.sourceW;
    }
    this.cropW = w;
    this.cropH = h;
    this.cropX = Math.max(0, Math.min(cx - w / 2, 1 - w));
    this.cropY = Math.max(0, Math.min(cy - h / 2, 1 - h));
    // 记录实际视觉占比（高度约束可能反向压缩 w），缩放时用真实值才能保持框屏幕大小不跳变
    this.cropVisualRatio = w * this.viewScale;
  }

  /** 拖拽裁剪框，限制在图内 */
  private moveCrop(dxNorm: number, dyNorm: number): void {
    this.cropX = Math.max(0, Math.min(this.cropX + dxNorm, 1 - this.cropW));
    this.cropY = Math.max(0, Math.min(this.cropY + dyNorm, 1 - this.cropH));
  }

  /**
   * 把视图平移量夹在合法范围内：放大 S 倍后，图片比视口多出的部分为 (S-1)*视口尺寸，
   * 因缩放以中心为轴，向单侧最多可平移 (S-1)/2*视口尺寸，超出会露出黑边。
   */
  private clampViewOffset(x: number, y: number): void {
    // 缩小到 1 倍以下时图片比视口小，居中显示即可，不允许平移（否则边界为负数会错乱）
    if (this.viewScale <= 1) {
      this.viewOffsetX = 0;
      this.viewOffsetY = 0;
      return;
    }
    const previewH: number = this.previewBoxW * this.sourceH / this.sourceW;
    const maxX: number = this.previewBoxW * (this.viewScale - 1) / 2;
    const maxY: number = previewH * (this.viewScale - 1) / 2;
    this.viewOffsetX = Math.max(-maxX, Math.min(x, maxX));
    this.viewOffsetY = Math.max(-maxY, Math.min(y, maxY));
  }

  private buildCropRect(): IdCropRect {
    return { x: this.cropX, y: this.cropY, width: this.cropW, height: this.cropH };
  }

  private async generate(): Promise<void> {
    if (this.selectedUri.length === 0) {
      promptAction.showToast({ message: '请先选择一张照片' });
      return;
    }
    if (this.isProcessing) {
      return;
    }
    const targetKb: number = Number(this.targetKbText);
    if (!Number.isFinite(targetKb) || targetKb <= 0) {
      promptAction.showToast({ message: '请输入有效的目标大小（KB）' });
      return;
    }

    this.isProcessing = true;
    this.statusText = '正在抠图并合成背景，请稍候…';
    try {
      const spec: IdPhotoSpec = this.currentSpec();
      const bgRgb: IdRgb | undefined = this.currentBgRgb();
      const cropRect: IdCropRect | undefined = this.cropInitialized
        ? this.buildCropRect()
        : undefined;
      const result = await IdPhotoProcessor.process(
        this.selectedUri, spec,
        bgRgb,
        targetKb * 1024, cropRect
      );

      this.clearResult();
      this.resultData = result.data;
      const source: image.ImageSource = image.createImageSource(result.data);
      this.resultPixelMap = await source.createPixelMap();
      source.release();

      this.resultSizeText =
        `${result.widthPx}×${result.heightPx}px（${spec.widthMm}×${spec.heightMm}mm @${this.currentDpi()}dpi） · `
        + `${(result.fileBytes / 1024).toFixed(1)}KB · 质量${result.quality}`;
      this.statusText = '生成完成，可保存到相册';
    } catch (err) {
      // 保留系统错误码，避免被吞成「生成失败」无法诊断。
      const e: BusinessError = err as BusinessError;
      const base: string = (e && e.message) ? e.message : '生成失败，请重试';
      const codeText: string = (e && e.code !== undefined) ? ` [${e.code}]` : '';
      const message: string = base + codeText;
      this.statusText = message;
      promptAction.showToast({ message: message });
    } finally {
      this.isProcessing = false;
    }
  }

  /** SaveButton 安全控件：用户点击后系统临时授权，无需申请 WRITE_IMAGEVIDEO */
  private async saveToAlbum(): Promise<void> {
    if (this.resultData.byteLength === 0) {
      promptAction.showToast({ message: '请先生成证件照' });
      return;
    }
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(context);
      const uri: string = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, 'jpg');
      const file: fileIo.File = await fileIo.open(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      await fileIo.write(file.fd, this.resultData);
      await fileIo.close(file.fd);
      this.statusText = '已保存到相册';
      promptAction.showToast({ message: '已保存到相册' });
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      const message: string = `保存失败：${e.message ?? '未知错误'}`;
      this.statusText = message;
      promptAction.showToast({ message: message });
    }
  }

  build() {
    Stack() {
      Column() {
        Scroll() {
          Column({ space: 16 }) {
            Text('证件照工坊')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor('#1A1A1A')
            .margin({ top: 12, bottom: 4 })

          Text('本地抠图换底 · 自定义尺寸与文件大小')
            .fontSize(13)
            .fontColor('#666666')

          // 1. 选择尺寸
          Column({ space: 10 }) {
            Text('1. 选择尺寸').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            Grid() {
              ForEach(ID_PHOTO_SPECS, (spec: IdPhotoSpec, index: number) => {
                GridItem() {
                  Column({ space: 2 }) {
                    Text(spec.name)
                      .fontSize(14)
                      .fontColor(this.selectedSpecIndex === index ? '#FFFFFF' : '#333333')
                    Text(`${spec.widthMm}×${spec.heightMm}mm`)
                      .fontSize(10)
                      .fontColor(this.selectedSpecIndex === index ? '#FFFFFF' : '#888888')
                  }
                  .width('100%')
                  .height(58)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(this.selectedSpecIndex === index ? '#438EDB' : '#F2F2F2')
                  .borderRadius(8)
                  .onClick(() => {
                    this.selectedSpecIndex = index;
                    // 尺寸前置后，选照片前 cropInitialized=false，不会进来；
                    // 选完照片再改尺寸时保留已调好的取景中心与视图缩放，只按新比例重算框宽高。
                    if (this.cropInitialized) {
                      this.applyVisualRatio(this.cropVisualRatio);
                    }
                  })
                }
              }, (spec: IdPhotoSpec): string => spec.id)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .rowsGap(8)
            .columnsGap(8)
            .height(190)

            // 输出精度 DPI：预设与自定义毫米尺寸按它换算像素（默认 300）
            Row({ space: 8 }) {
              Text('输出精度').fontSize(12).fontColor('#666666')
              Blank()
              TextInput({ text: $$this.dpiText, placeholder: '300' })
                .type(InputType.Number)
                .width(70)
                .height(36)
                .onChange((_value: string) => {
                  this.onDpiChange();
                })
              Text('dpi').fontSize(12).fontColor('#999999')
            }
            .width('100%')

            Text(`按 ${ID_DPI_MIN}~${ID_DPI_MAX} dpi 换算输出像素；直接输入像素尺寸时不受影响`)
              .fontSize(11).fontColor('#999999')

            if (ID_PHOTO_SPECS[this.selectedSpecIndex].id === ID_CUSTOM_SPEC_ID) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text('自定义尺寸').fontSize(12).fontColor('#666666')
                  Blank()
                  Button('毫米')
                    .fontSize(12)
                    .height(28)
                    .margin(0)
                    .padding({ left: 12, right: 12 })
                    .backgroundColor(this.customUnitIsPx ? '#FFFFFF' : '#438EDB')
                    .fontColor(this.customUnitIsPx ? '#333333' : '#FFFFFF')
                    .onClick(() => {
                      this.switchCustomUnit(false);
                    })
                  Button('像素')
                    .fontSize(12)
                    .height(28)
                    .margin(0)
                    .padding({ left: 12, right: 12 })
                    .backgroundColor(this.customUnitIsPx ? '#438EDB' : '#FFFFFF')
                    .fontColor(this.customUnitIsPx ? '#FFFFFF' : '#333333')
                    .onClick(() => {
                      this.switchCustomUnit(true);
                    })
                }
                .width('100%')

                Row({ space: 8 }) {
                  // $$ 双向绑定让 switchCustomUnit 的代码赋值能刷新输入框。
                  // 关键：InputType.Number 数字键盘会过滤小数点，毫米值 24.98 会被显示成 2498，
                  // 所以毫米模式必须用 Normal（全键盘支持小数点），像素模式才用 Number。
                  TextInput({ text: $$this.customWidthText, placeholder: '宽' })
                    .type(this.customUnitIsPx ? InputType.Number : InputType.Normal)
                    .layoutWeight(1)
                    .height(40)
                    .onChange((_value: string) => {
                      this.onCustomValueChange();
                    })
                  Text('×').fontSize(16).fontColor('#999999')
                  TextInput({ text: $$this.customHeightText, placeholder: '高' })
                    .type(this.customUnitIsPx ? InputType.Number : InputType.Normal)
                    .layoutWeight(1)
                    .height(40)
                    .onChange((_value: string) => {
                      this.onCustomValueChange();
                    })
                  Text(this.customUnitIsPx ? 'px' : 'mm').fontSize(13).fontColor('#999999')
                }
                .width('100%')

                if (this.customUnitIsPx) {
                  Text(`直接输出 ${this.currentSpec().widthPx}×${this.currentSpec().heightPx}px；`
                    + `可输入 ${ID_CUSTOM_PX_MIN}~${ID_CUSTOM_PX_MAX}px。`
                    + '超过 1600px 为插值放大，不会增加细节')
                    .fontSize(11).fontColor('#999999')
                } else {
                  Text(`按 ${this.currentDpi()}dpi 输出 ${this.currentSpec().widthPx}×${this.currentSpec().heightPx}px；`
                    + `可输入 ${ID_CUSTOM_MM_MIN}~${ID_CUSTOM_MM_MAX}mm`)
                    .fontSize(11).fontColor('#999999')
                }
              }
              .width('100%')
              .padding(10)
              .backgroundColor('#F7F8FA')
              .borderRadius(8)
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)

          // 2. 选择照片 + 自定义裁剪
          Column({ space: 10 }) {
            Text('2. 选择照片并裁剪').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            if (this.selectedUri.length > 0) {
              if (this.sourceW > 0 && this.sourceH > 0) {
                // 裁剪预览：图片 + 半透明遮罩 + 可拖拽裁剪框。
                // 高度用 aspectRatio 按原图比例自动算，绝不能让 previewBoxW 参与高度计算：
                // 选图瞬间 sourceW 还是 0，height 会变成 NaN，onAreaChange 随即回调 0，
                // 把 previewBoxW 清零后高度永远为 0，整个预览区塌掉（真机实测 bug）。
                // 三层结构：视口(clip) → 平移层(translate) → 缩放层(scale) → 图片+裁剪框。
                // 缩放/平移只作用于显示层，裁剪框归一化坐标不变，生成时按同一区域裁原图。
                // 缩放中心默认组件中心，因此平移边界为 ±(S-1)/2*视口尺寸，见 clampViewOffset。
                Stack() {
                  Stack() {
                    Stack() {
                      Image(this.selectedUri)
                        .width('100%')
                        .height('100%')
                        .objectFit(ImageFit.Fill)
                        .backgroundColor('#000000')

                      // 裁剪框（边框四角可见），内部透明
                      Column() {
                        Row()
                          .width('100%')
                          .height('100%')
                          .border({ width: 2, color: '#FFFFFF' })
                      }
                      .width(`${this.cropW * 100}%`)
                      .height(`${this.cropH * 100}%`)
                      .position({
                        x: `${this.cropX * 100}%`,
                        y: `${this.cropY * 100}%`
                      })
                      // 必须用 Transparent：Block 会截断父层的双指手势，导致放大后
                      // 裁剪框铺满视口时双指缩放/平移失效（表现为"只能操作一次"）。
                      // Transparent 让单指拖框自身响应、双指事件继续传给父层手势组。
                      .hitTestBehavior(HitTestMode.Transparent)
                      .gesture(
                        PanGesture({ fingers: 1, distance: 2 })
                          .onActionStart(() => {
                            this.dragStartX = this.cropX;
                            this.dragStartY = this.cropY;
                          })
                          .onActionUpdate((event: GestureEvent) => {
                            // 屏幕偏移先除以 viewScale 还原成布局像素，再换成归一化坐标
                            const previewH: number = this.previewBoxW * this.sourceH / this.sourceW;
                            const dx: number = event.offsetX / (this.previewBoxW * this.viewScale);
                            const dy: number = event.offsetY / (previewH * this.viewScale);
                            this.cropX = Math.max(0, Math.min(this.dragStartX + dx, 1 - this.cropW));
                            this.cropY = Math.max(0, Math.min(this.dragStartY + dy, 1 - this.cropH));
                          })
                      )
                    }
                    .width('100%')
                    .height('100%')
                    .scale({ x: this.viewScale, y: this.viewScale })
                  }
                  .width('100%')
                  .height('100%')
                  .translate({ x: this.viewOffsetX, y: this.viewOffsetY })
                  // 双指捏合缩放 + 双指拖动平移，并行识别
                  .gesture(
                    GestureGroup(GestureMode.Parallel,
                      PinchGesture({ fingers: 2, distance: 3 })
                        .onActionStart(() => {
                          this.pinchBaseScale = this.viewScale;
                        })
                        .onActionUpdate((event: GestureEvent) => {
                          const next: number = this.pinchBaseScale * event.scale;
                          this.viewScale = Math.max(VIEW_SCALE_MIN, Math.min(next, VIEW_SCALE_MAX));
                          // 缩小时原平移量可能越界，重新夹紧
                          this.clampViewOffset(this.viewOffsetX, this.viewOffsetY);
                          // 保持取景框视觉大小不变：缩放只改变"看清程度"，框住的原图区域随放大而变小
                          this.applyVisualRatio(this.cropVisualRatio);
                        }),
                      PanGesture({ fingers: 2, distance: 2 })
                        .onActionStart(() => {
                          this.panBaseX = this.viewOffsetX;
                          this.panBaseY = this.viewOffsetY;
                        })
                        .onActionUpdate((event: GestureEvent) => {
                          this.clampViewOffset(
                            this.panBaseX + event.offsetX,
                            this.panBaseY + event.offsetY);
                        })
                    )
                  )
                }
                .width('100%')
                .aspectRatio(this.sourceW / this.sourceH)
                .borderRadius(8)
                .clip(true)
                .onAreaChange((_old: Area, newValue: Area) => {
                  const w: number = Number(newValue.width);
                  // 只接受有效宽度，防止初始化瞬间的 0/NaN 把 previewBoxW 清零
                  if (w > 0 && Number.isFinite(w)) {
                    this.previewBoxW = w;
                  }
                })
              } else {
                Column() {
                  Text(this.sourceErrorText.length > 0 ? this.sourceErrorText : '正在读取图片尺寸…')
                    .fontSize(13)
                    .fontColor(this.sourceErrorText.length > 0 ? '#E64340' : '#999999')
                    .textAlign(TextAlign.Center)
                    .padding({ left: 16, right: 16 })
                }
                .width('100%')
                .height(200)
                .justifyContent(FlexAlign.Center)
                .backgroundColor('#F5F5F5')
                .borderRadius(8)
              }

              Text('拖白框选区域（锁定证件照比例）；双指捏合放大、双指拖动平移，可看图片边角')
                .fontSize(11).fontColor('#999999')

              // 裁剪范围滑块：改变裁剪框大小，会影响最终取景范围
              Row({ space: 8 }) {
                Text('取景小').fontSize(12).fontColor('#666666')
                Slider({
                  value: 100,
                  min: 2,
                  max: 100,
                  step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) {
                      // 滑块是"相对当前最大框"的比例：100=能取的最大区域，2=最小区域。
                      // 必须乘 maxVisualRatio() 换算成真实视觉占比，否则横图配竖版证件照时
                      // 最大框视觉宽度只有约 0.5，滑块 100→50 这段全被"高度占满"钳住、拖了没反应。
                      // 与视图缩放解耦：放大后同样的滑块位置框住同样大小的显示区域，原图区域更小更精细。
                      this.applyVisualRatio((value / 100) * this.maxVisualRatio());
                    }
                  })
                Text('取景大').fontSize(12).fontColor('#666666')
              }
              .width('100%')

              // 预览缩放滑块：只放大显示，方便精确拖框，不影响裁剪结果
              Row({ space: 8 }) {
                Text('视图').fontSize(12).fontColor('#666666')
                Slider({
                  value: 1,
                  min: VIEW_SCALE_MIN,
                  max: VIEW_SCALE_MAX,
                  step: 0.1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) {
                      this.viewScale = value;
                      this.clampViewOffset(this.viewOffsetX, this.viewOffsetY);
                      // 保持取景框视觉大小不变，放大只让画面更清晰、框住的原图区域更小
                      this.applyVisualRatio(this.cropVisualRatio);
                    }
                  })
                Text(`${this.viewScale.toFixed(1)}x`).fontSize(12).fontColor('#666666').width(38)
              }
              .width('100%')

              Button('重置裁剪框与视图')
                .width('100%')
                .height(32)
                .fontSize(12)
                .backgroundColor('#F2F2F2')
                .fontColor('#333333')
                .onClick(() => {
                  this.resetCropToDefault();
                })
            } else {
              Column() {
                Text('尚未选择照片').fontSize(14).fontColor('#999999')
              }
              .width('100%')
              .height(200)
              .justifyContent(FlexAlign.Center)
              .backgroundColor('#F5F5F5')
              .borderRadius(8)
            }
            Button('从相册选择照片')
              .width('100%')
              .height(40)
              .onClick(() => {
                void this.selectImage();
              })
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)

          // 3. 背景颜色
          Column({ space: 10 }) {
            Text('3. 背景颜色').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            // 第一排：6 个预设色（原图/白/红/蓝/浅蓝/浅灰），宽度均分保证一排放得下
            Row({ space: 6 }) {
              ForEach(ID_BG_OPTIONS.filter((bg: IdBgOption): boolean => bg.id !== ID_CUSTOM_BG_ID),
                (bg: IdBgOption) => {
                  Column({ space: 4 }) {
                    Row() {
                      if (bg.keepOriginal === true) {
                        Text('原').fontSize(16).fontColor('#666666')
                      }
                    }
                    .width('100%')
                    .aspectRatio(1)
                    .backgroundColor(this.bgOptionHex(bg))
                    .borderRadius(6)
                    .border({
                      width: this.selectedBgIndex === this.bgIndexById(bg.id) ? 2 : 1,
                      color: this.selectedBgIndex === this.bgIndexById(bg.id) ? '#438EDB' : '#DDDDDD'
                    })
                    .justifyContent(FlexAlign.Center)
                    Text(bg.name)
                      .fontSize(11)
                      .fontColor(this.selectedBgIndex === this.bgIndexById(bg.id) ? '#438EDB' : '#666666')
                  }
                  .layoutWeight(1)
                  .onClick(() => {
                    this.selectedBgIndex = this.bgIndexById(bg.id);
                  })
                }, (bg: IdBgOption): string => bg.id)
            }
            .width('100%')

            // 第二排：只放自定义取色入口
            Row({ space: 6 }) {
              ForEach(ID_BG_OPTIONS.filter((bg: IdBgOption): boolean => bg.id === ID_CUSTOM_BG_ID),
                (bg: IdBgOption) => {
                  Column({ space: 4 }) {
                    Row() {
                      Text('自').fontSize(15).fontColor('#333333')
                    }
                    .width('100%')
                    .aspectRatio(1)
                    .backgroundColor(this.bgOptionHex(bg))
                    .borderRadius(6)
                    .border({
                      width: this.selectedBgIndex === this.bgIndexById(bg.id) ? 2 : 1,
                      color: this.selectedBgIndex === this.bgIndexById(bg.id) ? '#438EDB' : '#DDDDDD'
                    })
                    .justifyContent(FlexAlign.Center)
                    Text(bg.name)
                      .fontSize(11)
                      .fontColor(this.selectedBgIndex === this.bgIndexById(bg.id) ? '#438EDB' : '#666666')
                  }
                  .width(48)
                  .onClick(() => {
                    this.selectedBgIndex = this.bgIndexById(bg.id);
                  })
                }, (bg: IdBgOption): string => bg.id)
            }
            .width('100%')

            // 选中「自定义」时展开 RGB 滑块，右侧实时预览生成的颜色
            if (ID_BG_OPTIONS[this.selectedBgIndex].id === ID_CUSTOM_BG_ID) {
              Column({ space: 10 }) {
                Row({ space: 10 }) {
                  Column({ space: 8 }) {
                    Row({ space: 8 }) {
                      Text('R').fontSize(13).fontColor('#E64340').width(14)
                      Slider({
                        value: this.customR, min: 0, max: 255, step: 1,
                        style: SliderStyle.OutSet
                      })
                        .layoutWeight(1)
                        .blockColor('#E64340')
                        .selectedColor('#E64340')
                        .trackColor('#F2F2F2')
                        .onChange((value: number, _mode: SliderChangeMode) => {
                          this.customR = value;
                        })
                      Text(`${Math.round(this.customR)}`).fontSize(12).fontColor('#666666').width(24)
                    }
                    Row({ space: 8 }) {
                      Text('G').fontSize(13).fontColor('#2BA471').width(14)
                      Slider({
                        value: this.customG, min: 0, max: 255, step: 1,
                        style: SliderStyle.OutSet
                      })
                        .layoutWeight(1)
                        .blockColor('#2BA471')
                        .selectedColor('#2BA471')
                        .trackColor('#F2F2F2')
                        .onChange((value: number, _mode: SliderChangeMode) => {
                          this.customG = value;
                        })
                      Text(`${Math.round(this.customG)}`).fontSize(12).fontColor('#666666').width(24)
                    }
                    Row({ space: 8 }) {
                      Text('B').fontSize(13).fontColor('#438EDB').width(14)
                      Slider({
                        value: this.customB, min: 0, max: 255, step: 1,
                        style: SliderStyle.OutSet
                      })
                        .layoutWeight(1)
                        .blockColor('#438EDB')
                        .selectedColor('#438EDB')
                        .trackColor('#F2F2F2')
                        .onChange((value: number, _mode: SliderChangeMode) => {
                          this.customB = value;
                        })
                      Text(`${Math.round(this.customB)}`).fontSize(12).fontColor('#666666').width(24)
                    }
                  }
                  .layoutWeight(1)

                  Column({ space: 6 }) {
                    Row()
                      .width(56)
                      .height(56)
                      .backgroundColor(rgbToHex({
                        r: this.customR, g: this.customG, b: this.customB
                      }))
                      .border({ width: 1, color: '#DDDDDD' })
                      .borderRadius(8)
                    Text(rgbToHex({ r: this.customR, g: this.customG, b: this.customB }))
                      .fontSize(11)
                      .fontColor('#666666')
                  }
                }
                .width('100%')
                Text('拖动滑块调色，右侧为生成后的背景色预览')
                  .fontSize(11).fontColor('#999999')
              }
              .width('100%')
              .padding(10)
              .backgroundColor('#F7F8FA')
              .borderRadius(8)
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)

          // 4. 目标文件大小
          Column({ space: 10 }) {
            Text('4. 目标文件大小（KB）').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            TextInput({ text: this.targetKbText, placeholder: '例如 100' })
              .type(InputType.Number)
              .width('100%')
              .height(42)
              .onChange((value: string) => {
                this.targetKbText = value;
              })
            Text('程序会自动调整 JPEG 画质，使文件不超过该大小。')
              .fontSize(12)
              .fontColor('#999999')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)

          // 5. 生成
          Button(this.isProcessing ? '正在生成…' : '生成证件照')
            .width('100%')
            .height(46)
            .enabled(!this.isProcessing)
            .onClick(() => {
              void this.generate();
            })

          Text(this.statusText)
            .fontSize(13)
            .fontColor('#666666')
            .width('100%')
            .textAlign(TextAlign.Center)

          // 6. 结果预览与保存
          if (this.resultPixelMap !== undefined) {
            Column({ space: 10 }) {
              Text('生成结果').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
              Image(this.resultPixelMap as image.PixelMap)
                .width('100%')
                .height(260)
                .objectFit(ImageFit.Contain)
                .backgroundColor('#F5F5F5')
                .borderRadius(8)
              Text(this.resultSizeText).fontSize(12).fontColor('#666666')
              SaveButton({
                icon: SaveIconStyle.FULL_FILLED,
                text: SaveDescription.SAVE_IMAGE,
                buttonType: ButtonType.Capsule
              })
                .width('100%')
                .height(42)
                .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
                  if (result === SaveButtonOnClickResult.SUCCESS) {
                    void this.saveToAlbum();
                  }
                })
            }
            .width('100%')
            .padding(14)
            .backgroundColor(Color.White)
            .borderRadius(12)
          }

          // 关于我们
          Column({ space: 10 }) {
            Text('关于我们').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            Row({ space: 8 }) {
              Text('作者').fontSize(13).fontColor('#999999').width(44)
              Text(ID_ABOUT_NAME).fontSize(14).fontColor('#333333')
            }
            .width('100%')
            Row({ space: 8 }) {
              Text('邮箱').fontSize(13).fontColor('#999999').width(44)
              Text(ID_ABOUT_EMAIL).fontSize(14).fontColor('#438EDB')
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 32 })
      }
      .width('100%')
      .layoutWeight(1)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F7F8FA')

      // 首次启动隐私政策弹窗：覆盖整个页面，无关闭入口，必须做出选择
      if (!this.privacyAgreed) {
        Column() {
          Column({ space: 12 }) {
            Text('隐私政策提示')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor('#1A1A1A')

            Text('欢迎使用证件照工坊。首次使用前，请您阅读并理解隐私政策。')
              .fontSize(14)
              .fontColor('#333333')
              .width('100%')

            Text('本应用的所有照片仅在您的设备本地处理，不上传服务器、不留存、不共享给第三方；不申请存储权限，保存通过系统安全控件完成。')
              .fontSize(13)
              .fontColor('#666666')
              .lineHeight(20)
              .width('100%')

            Text('《查看完整隐私政策》')
              .fontSize(14)
              .fontColor('#438EDB')
              .width('100%')
              .onClick(() => {
                this.openPrivacyPolicy();
              })

            Row({ space: 12 }) {
              Button('不同意并退出')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .backgroundColor('#F2F2F2')
                .fontColor('#666666')
                .onClick(() => {
                  this.declinePrivacy();
                })

              Button('同意并继续')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .backgroundColor('#438EDB')
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.privacyAgreed = true;
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(20)
          .backgroundColor(Color.White)
          .borderRadius(16)
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .justifyContent(FlexAlign.Center)
        .padding(24)
      }
    }
    .width('100%')
    .height('100%')
  }
}
