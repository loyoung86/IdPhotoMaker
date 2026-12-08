import { image } from '@kit.ImageKit';
import { subjectSegmentation } from '@kit.CoreVisionKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  IdPhotoSpec,
  IdRgb,
  IdCropRect,
  IdProcessResult,
  IdPhotoError,
  ID_ERR_UNSUPPORTED,
  ID_ERR_NO_SUBJECT,
  ID_ERR_SIZE_TOO_LARGE,
  ID_ERR_SEG_FAILED,
  ID_ERR_COMPRESS_FAILED,
  ID_SEG_MIN_SIDE,
  ID_SEG_MAX_SIDE,
  ID_SEG_MAX_RATIO,
  ID_WORK_MAX_SIDE
} from '../common/Constants';

const TAG: string = 'IdPhotoProcessor';
const DOMAIN: number = 0x0000;

/** 合成结果与用到的质量值 */
interface IdCompressResult {
  data: ArrayBuffer;
  quality: number;
}

/**
 * 证件照核心处理流水线：
 * 选图 URI -> 解码器一次性缩到工作尺寸 -> 端侧主体分割 -> 自写面积平均重采样
 * （裁剪 + 缩放 + matting 背景合成一步完成） -> JPEG 压缩到指定 KB。
 *
 * 关键：不使用 PixelMap.scale()。鸿蒙该 API 在大幅缩小时退化成最近邻采样，
 * 实测产生 10.54% 高频噪点。也不能用朴素双线性——缩小超过 2 倍时采样不足
 * 同样混叠（8.42%）。面积平均对目标像素覆盖的源区域加权，实测 4.36%。
 */
export class IdPhotoProcessor {

  /**
   * 主入口。抛出的 IdPhotoError.code 与 Constants 中的 ID_ERR_* 对应。
   */
  static async process(
    uri: string,
    spec: IdPhotoSpec,
    /** undefined = 保留原图背景，跳过 matting 合成 */
    bgRgb: IdRgb | undefined,
    targetBytes: number,
    cropRect?: IdCropRect
  ): Promise<IdProcessResult> {
    if (!canIUse('SystemCapability.AI.Vision.SubjectSegmentation')) {
      throw new IdPhotoError(ID_ERR_UNSUPPORTED, '当前设备不支持端侧人像分割');
    }
    if (targetBytes <= 0) {
      throw new IdPhotoError(ID_ERR_COMPRESS_FAILED, '目标文件大小必须大于 0');
    }

    let srcFile: fileIo.File | undefined = undefined;
    let imageSource: image.ImageSource | undefined = undefined;
    let workPixelMap: image.PixelMap | undefined = undefined;
    let resultPixelMap: image.PixelMap | undefined = undefined;
    let packer: image.ImagePacker | undefined = undefined;
    let initialized: boolean = false;

    try {
      srcFile = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
      imageSource = image.createImageSource(srcFile.fd);

      // 约束校验针对原图尺寸（分割 API 的限制声明基于原图）。
      const origInfo: image.ImageInfo = await imageSource.getImageInfo();
      const origW: number = origInfo.size.width;
      const origH: number = origInfo.size.height;
      hilog.info(DOMAIN, TAG, `source size ${origW}x${origH}`);

      if (origW < ID_SEG_MIN_SIDE || origH < ID_SEG_MIN_SIDE) {
        throw new IdPhotoError(ID_ERR_UNSUPPORTED, '图片尺寸过小，请选择更清晰的照片');
      }
      if (origW > ID_SEG_MAX_SIDE || origH > ID_SEG_MAX_SIDE) {
        throw new IdPhotoError(ID_ERR_SIZE_TOO_LARGE, '图片尺寸超过 9000px，请先缩小再处理');
      }
      if (origW / origH > ID_SEG_MAX_RATIO || origH / origW > ID_SEG_MAX_RATIO) {
        throw new IdPhotoError(ID_ERR_SIZE_TOO_LARGE, '图片宽高比超过 3:1，不适合人像分割');
      }

      // 解码器一次性缩到工作尺寸。这一步走图片解码器的重采样，不用
      // PixelMap.scale()；同时避免在主线程对 4000x3000 全图做逐像素循环。
      let workW: number = origW;
      let workH: number = origH;
      const longestSide: number = Math.max(origW, origH);
      if (longestSide > ID_WORK_MAX_SIDE) {
        workW = Math.round(origW * ID_WORK_MAX_SIDE / longestSide);
        workH = Math.round(origH * ID_WORK_MAX_SIDE / longestSide);
      }
      workPixelMap = await imageSource.createPixelMap({
        desiredSize: { width: workW, height: workH },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
        editable: true
      });
      const workInfo: image.ImageInfo = await workPixelMap.getImageInfo();
      workW = workInfo.size.width;
      workH = workInfo.size.height;
      hilog.info(DOMAIN, TAG, `decoded work size ${workW}x${workH}, format ${workInfo.pixelFormat}`);

      // 只有「换背景」或「未手动框选（需要自动构图）」时才初始化分割模型。
      // 手动框选 + 原图背景时完全跳过分割，速度最快且无任何抠图误差。
      let matting: Int32Array | undefined = undefined;
      let subjectRect: subjectSegmentation.Rectangle | undefined = undefined;
      const needSegmentation: boolean = (bgRgb !== undefined) || (cropRect === undefined);

      if (needSegmentation) {
        initialized = await subjectSegmentation.init();
        if (!initialized) {
          throw new IdPhotoError(ID_ERR_SEG_FAILED, '人像分割服务初始化失败，请稍后重试');
        }

        const visionInfo: subjectSegmentation.VisionInfo = { pixelMap: workPixelMap };
        const config: subjectSegmentation.SegmentationConfig = {
          maxCount: 1,
          enableSubjectDetails: true,
          enableSubjectForegroundImage: false
        };
        const segResult: subjectSegmentation.SegmentationResult =
          await subjectSegmentation.doSegmentation(visionInfo, config);

        if (segResult.subjectCount <= 0) {
          throw new IdPhotoError(ID_ERR_NO_SUBJECT, '未识别到清晰人像，请换一张轮廓更明显的正面照');
        }

        const details: Array<subjectSegmentation.SubjectResult> | undefined = segResult.subjectDetails;
        const subject: subjectSegmentation.SubjectResult =
          (details !== undefined && details.length > 0)
            ? details[0]
            : segResult.fullSubject;
        subjectRect = subject.subjectRectangle;

        if (bgRgb !== undefined) {
          const m: Int32Array = subject.mattingList;
          if (!m || m.length < workW * workH) {
            throw new IdPhotoError(ID_ERR_SEG_FAILED, '分割结果不完整，请重试');
          }
          matting = m;
        }
      }

      // 在工作图坐标上算裁剪区域（用户框选是归一化坐标，映射后比例不变）。
      const cropRegion: image.Region = (cropRect !== undefined)
        ? IdPhotoProcessor.customCropRegion(cropRect, workW, workH, spec)
        : IdPhotoProcessor.calcCropRegion(
            subjectRect, workW, workH, spec.widthPx, spec.heightPx
          );

      // 读工作图像素，自写双线性重采样一步完成：裁剪 + 缩放 + 背景合成。
      const srcBuffer: ArrayBuffer = new ArrayBuffer(workW * workH * 4);
      await workPixelMap.readPixelsToBuffer(srcBuffer);
      const srcPixels: Uint8Array = new Uint8Array(srcBuffer);
      const isBgra: boolean = workInfo.pixelFormat === image.PixelMapFormat.BGRA_8888;

      const outBuffer: ArrayBuffer = IdPhotoProcessor.resampleAndComposite(
        srcPixels, workW, workH, isBgra, cropRegion,
        spec.widthPx, spec.heightPx, matting, bgRgb
      );

      resultPixelMap = await image.createPixelMap(outBuffer, {
        size: { width: spec.widthPx, height: spec.heightPx },
        srcPixelFormat: image.PixelMapFormat.RGBA_8888,
        pixelFormat: image.PixelMapFormat.RGBA_8888
      });

      packer = image.createImagePacker();
      const compressed: IdCompressResult = await IdPhotoProcessor.compressToSize(
        packer, resultPixelMap, targetBytes
      );

      hilog.info(DOMAIN, TAG, `done ${spec.widthPx}x${spec.heightPx}, ${compressed.data.byteLength}B, q=${compressed.quality}`);

      const result: IdProcessResult = {
        data: compressed.data,
        widthPx: spec.widthPx,
        heightPx: spec.heightPx,
        fileBytes: compressed.data.byteLength,
        quality: compressed.quality,
        message: ''
      };
      return result;
    } finally {
      // 释放顺序：先模型，再像素对象，最后文件句柄。任一释放失败不影响主流程异常。
      if (initialized) {
        try {
          await subjectSegmentation.release();
        } catch (err) {
          const e: BusinessError = err as BusinessError;
          hilog.warn(DOMAIN, TAG, `release segmentation failed: ${e.code}`);
        }
      }
      if (packer !== undefined) {
        packer.release();
      }
      if (resultPixelMap !== undefined) {
        resultPixelMap.release();
      }
      if (workPixelMap !== undefined) {
        workPixelMap.release();
      }
      if (imageSource !== undefined) {
        imageSource.release();
      }
      if (srcFile !== undefined) {
        await fileIo.close(srcFile);
      }
    }
  }

  /**
   * 用户自定义裁剪：把归一化坐标映射到工作图，并校正为证件照精确比例。
   * 以框选中心为锚点，按目标比例重新取景，保证裁剪后无需拉伸变形。
   */
  private static customCropRegion(
    rect: IdCropRect,
    srcW: number,
    srcH: number,
    spec: IdPhotoSpec
  ): image.Region {
    const targetRatio: number = spec.widthPx / spec.heightPx;
    const cx: number = (rect.x + rect.width / 2) * srcW;
    const cy: number = (rect.y + rect.height / 2) * srcH;

    let w: number = rect.width * srcW;
    let h: number = w / targetRatio;
    if (h > srcH) {
      h = srcH;
      w = h * targetRatio;
    }
    w = Math.max(1, Math.min(w, srcW));
    h = Math.max(1, Math.min(h, srcH));

    let x: number = cx - w / 2;
    let y: number = cy - h / 2;
    x = Math.max(0, Math.min(x, srcW - w));
    y = Math.max(0, Math.min(y, srcH - h));

    const region: image.Region = {
      x: Math.round(x),
      y: Math.round(y),
      size: { width: Math.round(w), height: Math.round(h) }
    };
    return region;
  }

  /**
   * 依据人像内切框计算裁剪区域。
   * 目标：人像高度约占成片 78%，顶部留白约 10%，水平居中，且不越出原图边界。
   */
  private static calcCropRegion(
    rect: subjectSegmentation.Rectangle | undefined,
    srcW: number,
    srcH: number,
    targetW: number,
    targetH: number
  ): image.Region {
    const safeRect: subjectSegmentation.Rectangle = rect !== undefined
      ? rect
      : { left: 0, top: 0, width: srcW, height: srcH };

    const targetRatio: number = targetW / targetH;
    const subjectCenterX: number = safeRect.left + safeRect.width / 2;

    let cropH: number = safeRect.height / 0.78;
    let cropW: number = cropH * targetRatio;

    if (cropW > srcW) {
      cropW = srcW;
      cropH = cropW / targetRatio;
    }
    if (cropH > srcH) {
      cropH = srcH;
      cropW = cropH * targetRatio;
    }

    let x: number = subjectCenterX - cropW / 2;
    let y: number = safeRect.top - cropH * 0.10;

    x = Math.max(0, Math.min(x, srcW - cropW));
    y = Math.max(0, Math.min(y, srcH - cropH));

    const region: image.Region = {
      x: Math.round(x),
      y: Math.round(y),
      size: { width: Math.round(cropW), height: Math.round(cropH) }
    };
    return region;
  }

  /**
   * 面积平均（box filter）重采样：裁剪 + 缩放 + matting 合成一步完成。
   *
   * 为什么不用双线性：目标 295px 对应工作图约 4~5px，缩小超过 2 倍时
   * 双线性只采样 2x2 邻域会跳过大量源像素，产生混叠噪点（实测高频 8.42%，
   * 与最近邻 8.83% 接近）；面积平均对目标像素覆盖的整个源区域加权求和，
   * 才是正确的抗锯齿下采样（实测 4.36%，接近理论最优 2.51%）。
   *
   * 背景合成在源像素级先做（先 alpha 混合再面积平均），边缘过渡更自然。
   * 输出固定 RGBA_8888 不透明图。
   */
  private static resampleAndComposite(
    src: Uint8Array,
    srcW: number,
    srcH: number,
    isBgra: boolean,
    crop: image.Region,
    targetW: number,
    targetH: number,
    matting: Int32Array | undefined,
    bgRgb: IdRgb | undefined
  ): ArrayBuffer {
    const outBuffer: ArrayBuffer = new ArrayBuffer(targetW * targetH * 4);
    const out: Uint8Array = new Uint8Array(outBuffer);

    const cx: number = crop.x;
    const cy: number = crop.y;
    const cw: number = crop.size.width;
    const ch: number = crop.size.height;
    const stepX: number = cw / targetW;
    const stepY: number = ch / targetH;

    const bg: IdRgb | undefined = bgRgb;
    const hasBg: boolean = (bg !== undefined) && (matting !== undefined);
    const bgR: number = bg !== undefined ? bg.r : 0;
    const bgG: number = bg !== undefined ? bg.g : 0;
    const bgB: number = bg !== undefined ? bg.b : 0;
    const ri: number = isBgra ? 2 : 0;
    const bi: number = isBgra ? 0 : 2;

    for (let ty: number = 0; ty < targetH; ty++) {
      const top: number = cy + ty * stepY;
      const bottom: number = cy + (ty + 1) * stepY;
      let iyStart: number = Math.floor(top);
      let iyEnd: number = Math.ceil(bottom);
      iyStart = Math.max(0, Math.min(iyStart, srcH));
      iyEnd = Math.max(0, Math.min(iyEnd, srcH));
      if (iyEnd <= iyStart) { iyEnd = iyStart + 1; }

      for (let tx: number = 0; tx < targetW; tx++) {
        const left: number = cx + tx * stepX;
        const right: number = cx + (tx + 1) * stepX;
        let ixStart: number = Math.floor(left);
        let ixEnd: number = Math.ceil(right);
        ixStart = Math.max(0, Math.min(ixStart, srcW));
        ixEnd = Math.max(0, Math.min(ixEnd, srcW));
        if (ixEnd <= ixStart) { ixEnd = ixStart + 1; }

        let sumR: number = 0;
        let sumG: number = 0;
        let sumB: number = 0;
        let totalW: number = 0;

        for (let iy: number = iyStart; iy < iyEnd; iy++) {
          const ovY: number = Math.min(iy + 1, bottom) - Math.max(iy, top);
          if (ovY <= 0) { continue; }
          const rowBase: number = iy * srcW * 4;
          const mrow: number = iy * srcW;

          for (let ix: number = ixStart; ix < ixEnd; ix++) {
            const ovX: number = Math.min(ix + 1, right) - Math.max(ix, left);
            if (ovX <= 0) { continue; }
            const p: number = rowBase + ix * 4;
            const sr: number = src[p + ri];
            const sg: number = src[p + 1];
            const sb: number = src[p + bi];

            let cr: number = sr;
            let cg: number = sg;
            let cb: number = sb;
            if (hasBg && matting !== undefined) {
              const a: number = matting[mrow + ix];
              const inv: number = 255 - a;
              cr = (sr * a + bgR * inv) / 255;
              cg = (sg * a + bgG * inv) / 255;
              cb = (sb * a + bgB * inv) / 255;
            }

            const w: number = ovX * ovY;
            sumR += cr * w;
            sumG += cg * w;
            sumB += cb * w;
            totalW += w;
          }
        }

        if (totalW <= 0) { totalW = 1; }
        const o: number = (ty * targetW + tx) * 4;
        out[o] = Math.round(sumR / totalW);
        out[o + 1] = Math.round(sumG / totalW);
        out[o + 2] = Math.round(sumB / totalW);
        out[o + 3] = 255;
      }
    }
    return outBuffer;
  }

  /**
   * 找满足目标字节数的最大 JPEG 质量。
   * 先用最高质量编码一次，命中即返回，避免对同一 PixelMap 反复 packToData。
   */
  private static async compressToSize(
    packer: image.ImagePacker,
    pixelMap: image.PixelMap,
    targetBytes: number
  ): Promise<IdCompressResult> {
    const topOption: image.PackingOption = { format: 'image/jpeg', quality: 100 };
    const topData: ArrayBuffer = await packer.packToData(pixelMap, topOption);
    if (topData.byteLength <= targetBytes) {
      const hit: IdCompressResult = { data: topData, quality: 100 };
      return hit;
    }

    const lowOption: image.PackingOption = { format: 'image/jpeg', quality: 1 };
    let bestData: ArrayBuffer = await packer.packToData(pixelMap, lowOption);
    if (bestData.byteLength > targetBytes) {
      throw new IdPhotoError(
        ID_ERR_COMPRESS_FAILED,
        '该尺寸下最低画质仍超过目标大小，请放宽文件大小'
      );
    }
    let bestQuality: number = 1;
    let low: number = 2;
    let high: number = 99;
    while (low <= high) {
      const mid: number = Math.floor((low + high) / 2);
      const optionMid: image.PackingOption = { format: 'image/jpeg', quality: mid };
      const data: ArrayBuffer = await packer.packToData(pixelMap, optionMid);
      if (data.byteLength <= targetBytes) {
        bestData = data;
        bestQuality = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }

    const result: IdCompressResult = { data: bestData, quality: bestQuality };
    return result;
  }
}
