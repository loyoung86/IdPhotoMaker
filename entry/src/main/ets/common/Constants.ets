/**
 * 证件照规格常量。
 * 像素值默认按 300dpi 换算：像素 = 毫米 / 25.4 * dpi；用户可在界面改 DPI（见 ID_DPI_MIN/MAX）。
 * 命名统一加 Id 前缀，避免与系统/其他模块顶层声明重名（arkts-no-decl-merging）。
 */

export interface IdRgb {
  r: number;
  g: number;
  b: number;
}

export interface IdPhotoSpec {
  id: string;
  name: string;
  widthMm: number;
  heightMm: number;
  widthPx: number;
  heightPx: number;
}

export interface IdBgOption {
  id: string;
  name: string;
  hex: string;
  rgb: IdRgb;
  /** true = 不换背景，保留原图底色 */
  keepOriginal?: boolean;
}

/** 用户自定义裁剪框，坐标均为相对原图的 0~1 归一化值 */
export interface IdCropRect {
  x: number;
  y: number;
  width: number;
  height: number;
}

/** AGC 版本信息中登记的隐私政策公网链接，首次启动弹窗及「隐私政策」入口中可点击查看 */
export const ID_PRIVACY_URL: string = 'https://idphoto-privacy-18991.app.workbuddy.host/?sharecode=FW6YBWUCKE';

/** 关于我们：作者名与联系邮箱 */
export const ID_ABOUT_NAME: string = '小狼不识丁';
export const ID_ABOUT_EMAIL: string = '355553660@qq.com';

/** 自定义背景色选项 ID（选中后在 RGB 滑块中调配） */
export const ID_CUSTOM_BG_ID: string = 'custom_color';

/** 证件照像素换算标准：默认 300dpi（用户可在界面自定义） */
export const ID_DPI: number = 300;
export const ID_DPI_MIN: number = 30;
export const ID_DPI_MAX: number = 1200;
export const ID_MM_PER_INCH: number = 25.4;

/** 自定义尺寸允许的毫米范围，避免像素过大拖慢编码 */
export const ID_CUSTOM_MM_MIN: number = 10;
export const ID_CUSTOM_MM_MAX: number = 200;
export const ID_CUSTOM_PX_MIN: number = 20;
export const ID_CUSTOM_PX_MAX: number = 3000;
export const ID_CUSTOM_SPEC_ID: string = 'custom';

/** 按毫米尺寸与指定 dpi 构造规格（自定义尺寸专用） */
export function buildIdSpecFromMm(widthMm: number, heightMm: number, dpi: number): IdPhotoSpec {
  const spec: IdPhotoSpec = {
    id: ID_CUSTOM_SPEC_ID,
    name: '自定义',
    widthMm: widthMm,
    heightMm: heightMm,
    widthPx: Math.round(widthMm * dpi / ID_MM_PER_INCH),
    heightPx: Math.round(heightMm * dpi / ID_MM_PER_INCH)
  };
  return spec;
}

/** 按直接输入的像素尺寸构造规格；毫米值按指定 dpi 反算，仅用于界面显示 */
export function buildIdSpecFromPx(widthPx: number, heightPx: number, dpi: number): IdPhotoSpec {
  const spec: IdPhotoSpec = {
    id: ID_CUSTOM_SPEC_ID,
    name: '自定义',
    widthMm: Math.round(widthPx * ID_MM_PER_INCH * 100 / dpi) / 100,
    heightMm: Math.round(heightPx * ID_MM_PER_INCH * 100 / dpi) / 100,
    widthPx: widthPx,
    heightPx: heightPx
  };
  return spec;
}

/** 预设尺寸保留 id/name/mm，但按指定 dpi 重算输出像素 */
export function specWithDpi(spec: IdPhotoSpec, dpi: number): IdPhotoSpec {
  return {
    id: spec.id,
    name: spec.name,
    widthMm: spec.widthMm,
    heightMm: spec.heightMm,
    widthPx: Math.round(spec.widthMm * dpi / ID_MM_PER_INCH),
    heightPx: Math.round(spec.heightMm * dpi / ID_MM_PER_INCH)
  };
}

/** 证件照常见尺寸，按 300dpi 换算；最后一项是自定义入口 */
export const ID_PHOTO_SPECS: IdPhotoSpec[] = [
  { id: 'one_inch', name: '一寸', widthMm: 25, heightMm: 35, widthPx: 295, heightPx: 413 },
  { id: 'one_inch_small', name: '小一寸', widthMm: 22, heightMm: 32, widthPx: 260, heightPx: 378 },
  { id: 'one_inch_large', name: '大一寸', widthMm: 33, heightMm: 48, widthPx: 390, heightPx: 567 },
  { id: 'two_inch', name: '二寸', widthMm: 35, heightMm: 49, widthPx: 413, heightPx: 579 },
  { id: 'two_inch_small', name: '小二寸', widthMm: 35, heightMm: 45, widthPx: 413, heightPx: 531 },
  { id: 'two_inch_large', name: '大二寸', widthMm: 35, heightMm: 53, widthPx: 413, heightPx: 626 },
  { id: 'passport', name: '护照', widthMm: 33, heightMm: 48, widthPx: 390, heightPx: 567 },
  { id: 'visa_us', name: '美签 51×51', widthMm: 51, heightMm: 51, widthPx: 600, heightPx: 600 },
  { id: 'custom', name: '自定义', widthMm: 25, heightMm: 35, widthPx: 295, heightPx: 413 }
];

/** RGB 转十六进制颜色串，用于自定义背景色预览 */
export function rgbToHex(rgb: IdRgb): string {
  const toHex = (v: number): string => {
    const n: number = Math.max(0, Math.min(255, Math.round(v)));
    return n.toString(16).padStart(2, '0').toUpperCase();
  };
  return `#${toHex(rgb.r)}${toHex(rgb.g)}${toHex(rgb.b)}`;
}

/** 常用证件照背景色；最后一项是自定义取色入口 */
export const ID_BG_OPTIONS: IdBgOption[] = [
  { id: 'original', name: '原图', hex: '#FFFFFF', rgb: { r: 0, g: 0, b: 0 }, keepOriginal: true },
  { id: 'white', name: '白色', hex: '#FFFFFF', rgb: { r: 255, g: 255, b: 255 } },
  { id: 'red', name: '红色', hex: '#D9001B', rgb: { r: 217, g: 0, b: 27 } },
  { id: 'blue', name: '蓝色', hex: '#438EDB', rgb: { r: 67, g: 142, b: 219 } },
  { id: 'light_blue', name: '浅蓝', hex: '#99CCFF', rgb: { r: 153, g: 204, b: 255 } },
  { id: 'light_gray', name: '浅灰', hex: '#F2F2F2', rgb: { r: 242, g: 242, b: 242 } },
  { id: ID_CUSTOM_BG_ID, name: '自定义', hex: '#FFFFFF', rgb: { r: 255, g: 255, b: 255 } }
];

/** 主体分割输入图片约束（来自 Core Vision Kit 开发指南） */
export const ID_SEG_MIN_SIDE: number = 20;
export const ID_SEG_MAX_SIDE: number = 9000;
export const ID_SEG_MAX_RATIO: number = 3;

/**
 * 抠图与合成前的工作图长边上限。
 * 证件照最终输出仅 295~600px，在 4000x3000 原图上逐像素合成会阻塞主线程
 * 超过 6 秒并触发系统 THREAD_BLOCK 强杀。1600px 对分割精度和最终画质都足够。
 */
export const ID_WORK_MAX_SIDE: number = 1600;

/** 合成结果 */
export interface IdProcessResult {
  data: ArrayBuffer;
  widthPx: number;
  heightPx: number;
  fileBytes: number;
  quality: number;
  message: string;
}

/** 业务错误：code 用于 UI 分情况提示 */
export class IdPhotoError extends Error {
  code: number;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

export const ID_ERR_UNSUPPORTED: number = 1;
export const ID_ERR_NO_SUBJECT: number = 2;
export const ID_ERR_SIZE_TOO_LARGE: number = 3;
export const ID_ERR_SEG_FAILED: number = 4;
export const ID_ERR_COMPRESS_FAILED: number = 5;
