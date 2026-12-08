import { image } from '@kit.ImageKit';
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { IdPhotoProcessor } from '../utils/IdPhotoProcessor';
import {
  ID_PHOTO_SPECS, ID_BG_OPTIONS, IdPhotoSpec, IdBgOption,
  IdPhotoError, IdCropRect, buildIdSpecFromMm,
  buildIdSpecFromPx, ID_CUSTOM_MM_MIN, ID_CUSTOM_MM_MAX,
  ID_CUSTOM_PX_MIN, ID_CUSTOM_PX_MAX, ID_CUSTOM_SPEC_ID
} from '../common/Constants';

const DOMAIN: number = 0x0000;
/** 裁剪框最小宽度占图片比例，防止框太小导致放大后画质崩坏 */
const CROP_MIN_RATIO: number = 0.25;

@Entry
@Component
struct Index {
  @State selectedUri: string = '';
  @State selectedSpecIndex: number = 0;
  @State selectedBgIndex: number = 0;
  @State targetKbText: string = '100';
  @State customWidthText: string = '25';
  @State customHeightText: string = '35';
  /** 自定义尺寸单位：false=毫米（300dpi 换算），true=直接输入像素 */
  @State customUnitIsPx: boolean = false;
  @State statusText: string = '请选择一张正面照片开始制作';
  @State sourceErrorText: string = '';
  @State isProcessing: boolean = false;
  @State resultPixelMap: image.PixelMap | undefined = undefined;
  @State resultSizeText: string = '';

  // 裁剪框：归一化 0~1 坐标，相对原图
  @State cropX: number = 0;
  @State cropY: number = 0;
  @State cropW: number = 1;
  @State cropH: number = 1;
  @State sourceW: number = 0;
  @State sourceH: number = 0;
  @State cropInitialized: boolean = false;
  @State previewBoxW: number = 320; // 预览区宽度(vp)，onAreaChange 更新

  private resultData: ArrayBuffer = new ArrayBuffer(0);
  private dragStartX: number = 0;
  private dragStartY: number = 0;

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

  /** 当前生效规格：选中自定义时按输入值和单位实时构造 */
  private currentSpec(): IdPhotoSpec {
    const preset: IdPhotoSpec = ID_PHOTO_SPECS[this.selectedSpecIndex];
    if (preset.id === ID_CUSTOM_SPEC_ID) {
      return this.buildCustomSpec();
    }
    return preset;
  }

  /** 自定义规格：毫米按 300dpi 换算，像素直接使用；越界回退一寸默认值 */
  private buildCustomSpec(): IdPhotoSpec {
    const w: number = Number(this.customWidthText);
    const h: number = Number(this.customHeightText);
    if (this.customUnitIsPx) {
      const pxW: number = (Number.isFinite(w) && w >= ID_CUSTOM_PX_MIN && w <= ID_CUSTOM_PX_MAX)
        ? Math.round(w) : 295;
      const pxH: number = (Number.isFinite(h) && h >= ID_CUSTOM_PX_MIN && h <= ID_CUSTOM_PX_MAX)
        ? Math.round(h) : 413;
      return buildIdSpecFromPx(pxW, pxH);
    }
    const mmW: number = (Number.isFinite(w) && w >= ID_CUSTOM_MM_MIN && w <= ID_CUSTOM_MM_MAX)
      ? w : 25;
    const mmH: number = (Number.isFinite(h) && h >= ID_CUSTOM_MM_MIN && h <= ID_CUSTOM_MM_MAX)
      ? h : 35;
    return buildIdSpecFromMm(mmW, mmH);
  }

  /** 自定义值变化后，按新比例重置裁剪框 */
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
      this.resetCropToDefault();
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
  }

  /** 改变裁剪框大小，保持证件照比例且中心不变 */
  private resizeCrop(scale: number): void {
    if (!this.cropInitialized) {
      return;
    }
    const spec: IdPhotoSpec = this.currentSpec();
    const targetRatio: number = spec.widthPx / spec.heightPx;
    const cx: number = this.cropX + this.cropW / 2;
    const cy: number = this.cropY + this.cropH / 2;

    let w: number = this.cropW * scale;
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
  }

  /** 拖拽裁剪框，限制在图内 */
  private moveCrop(dxNorm: number, dyNorm: number): void {
    this.cropX = Math.max(0, Math.min(this.cropX + dxNorm, 1 - this.cropW));
    this.cropY = Math.max(0, Math.min(this.cropY + dyNorm, 1 - this.cropH));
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
      const bg: IdBgOption = ID_BG_OPTIONS[this.selectedBgIndex];
      const cropRect: IdCropRect | undefined = this.cropInitialized
        ? this.buildCropRect()
        : undefined;
      const result = await IdPhotoProcessor.process(
        this.selectedUri, spec,
        bg.keepOriginal === true ? undefined : bg.rgb,
        targetKb * 1024, cropRect
      );

      this.clearResult();
      this.resultData = result.data;
      const source: image.ImageSource = image.createImageSource(result.data);
      this.resultPixelMap = await source.createPixelMap();
      source.release();

      this.resultSizeText =
        `${result.widthPx}×${result.heightPx}px（${spec.widthMm}×${spec.heightMm}mm） · `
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

          // 1. 选择照片 + 自定义裁剪
          Column({ space: 10 }) {
            Text('1. 选择照片并裁剪').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            if (this.selectedUri.length > 0) {
              if (this.sourceW > 0 && this.sourceH > 0) {
                // 裁剪预览：图片 + 半透明遮罩 + 可拖拽裁剪框。
                // 高度用 aspectRatio 按原图比例自动算，绝不能让 previewBoxW 参与高度计算：
                // 选图瞬间 sourceW 还是 0，height 会变成 NaN，onAreaChange 随即回调 0，
                // 把 previewBoxW 清零后高度永远为 0，整个预览区塌掉（真机实测 bug）。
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
                  .hitTestBehavior(HitTestMode.Block)
                  .gesture(
                    PanGesture({ fingers: 1, distance: 2 })
                      .onActionStart(() => {
                        this.dragStartX = this.cropX;
                        this.dragStartY = this.cropY;
                      })
                      .onActionUpdate((event: GestureEvent) => {
                        // 偏移按预览区实际像素换算成归一化坐标（vx 用宽、vy 用高）
                        const previewH: number = this.previewBoxW * this.sourceH / this.sourceW;
                        const dx: number = event.offsetX / this.previewBoxW;
                        const dy: number = event.offsetY / previewH;
                        this.cropX = Math.max(0, Math.min(this.dragStartX + dx, 1 - this.cropW));
                        this.cropY = Math.max(0, Math.min(this.dragStartY + dy, 1 - this.cropH));
                      })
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

              Text('拖动白框选择要保留的区域（框比例锁定为证件照尺寸）')
                .fontSize(11).fontColor('#999999')

              // 缩放滑块
              Row({ space: 8 }) {
                Text('缩小').fontSize(12).fontColor('#666666')
                Slider({
                  value: 100,
                  min: 25,
                  max: 100,
                  step: 1,
                  style: SliderStyle.OutSet
                })
                  .layoutWeight(1)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) {
                      // 用目标比例反推当前框相对默认框的缩放量
                      const spec: IdPhotoSpec = this.currentSpec();
                      const targetRatio: number = spec.widthPx / spec.heightPx;
                      const imgRatio: number = this.sourceW / this.sourceH;
                      const maxW: number = imgRatio > targetRatio
                        ? targetRatio / imgRatio : 1;
                      const desiredW: number = maxW * value / 100;
                      this.resizeCrop(desiredW / this.cropW);
                    }
                  })
                Text('放大').fontSize(12).fontColor('#666666')
              }
              .width('100%')

              Button('重置裁剪框')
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

          // 2. 选择尺寸
          Column({ space: 10 }) {
            Text('2. 选择尺寸').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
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
                    if (this.cropInitialized) {
                      this.resetCropToDefault();
                    }
                  })
                }
              }, (spec: IdPhotoSpec): string => spec.id)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .rowsGap(8)
            .columnsGap(8)
            .height(190)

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
                  TextInput({ text: this.customWidthText, placeholder: '宽' })
                    .type(InputType.Number)
                    .layoutWeight(1)
                    .height(40)
                    .onChange((value: string) => {
                      this.customWidthText = value;
                      this.onCustomValueChange();
                    })
                  Text('×').fontSize(16).fontColor('#999999')
                  TextInput({ text: this.customHeightText, placeholder: '高' })
                    .type(InputType.Number)
                    .layoutWeight(1)
                    .height(40)
                    .onChange((value: string) => {
                      this.customHeightText = value;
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
                  Text(`按 300dpi 输出 ${this.currentSpec().widthPx}×${this.currentSpec().heightPx}px；`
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

          // 3. 背景颜色
          Column({ space: 10 }) {
            Text('3. 背景颜色').fontSize(16).fontWeight(FontWeight.Medium).alignSelf(ItemAlign.Start)
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(ID_BG_OPTIONS, (bg: IdBgOption, index: number) => {
                Column({ space: 4 }) {
                  Row() {
                    if (bg.keepOriginal === true) {
                      Text('原').fontSize(18).fontColor('#666666')
                    }
                  }
                  .width(44)
                  .height(44)
                  .backgroundColor(bg.hex)
                  .borderRadius(8)
                  .border({
                    width: this.selectedBgIndex === index ? 3 : 1,
                    color: this.selectedBgIndex === index ? '#438EDB' : '#DDDDDD'
                  })
                  .justifyContent(FlexAlign.Center)
                  Text(bg.name)
                    .fontSize(12)
                    .fontColor(this.selectedBgIndex === index ? '#438EDB' : '#666666')
                }
                .width(48)
                .margin({ right: 6, bottom: 4 })
                .onClick(() => {
                  this.selectedBgIndex = index;
                })
              }, (bg: IdBgOption): string => bg.id)
            }
            .width('100%')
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
  }
}
