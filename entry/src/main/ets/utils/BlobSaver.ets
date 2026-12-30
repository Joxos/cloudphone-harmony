/**
 * BlobSaver —— 字节落盘工具（P2-1a/P2-6 共用）
 *
 * 职责（单一）：Uint8Array → 系统文件选择器写盘（DocumentViewPicker 免存储权限，
 *   用户选位置即获授权），结果以回调透出（调用方决定 toast 语义）。
 * 消费方：ArkWebView.saveShotPng（P2-6 截图）、FileCenterPage.saveFile（P2-1 下载）。
 */
import { common } from '@kit.AbilityKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Logger } from '../utils/Logger';

export class BlobSaver {
  private static pendingByUri: Map<string, Promise<void>> = new Map();

  private static async runSerialized<T>(uri: string, task: () => Promise<T>): Promise<T> {
    const prev: Promise<void> = BlobSaver.pendingByUri.get(uri) ?? Promise.resolve();
    let release!: () => void;
    const gate: Promise<void> = new Promise<void>((resolve) => {
      release = resolve;
    });
    const tail: Promise<void> = prev.then(() => gate, () => gate);
    BlobSaver.pendingByUri.set(uri, tail);
    await prev.catch(() => {});
    try {
      return await task();
    } finally {
      release();
      if (BlobSaver.pendingByUri.get(uri) === tail) {
        BlobSaver.pendingByUri.delete(uri);
      }
    }
  }

  private static async writeAll(fd: number, bytes: Uint8Array): Promise<void> {
    const total: number = bytes.byteLength;
    let written: number = 0;
    while (written < total) {
      const slice: ArrayBuffer = bytes.buffer.slice(
        bytes.byteOffset + written,
        bytes.byteOffset + total,
      );
      const count: number = await fileIo.write(fd, slice, { length: slice.byteLength });
      if (count <= 0) {
        throw new Error('写入字节数为 0');
      }
      written += count;
    }
  }

  /**
   * 保存字节数组为文件。
   * @param context  UI 上下文（选择器需要）
   * @param bytes    文件内容
   * @param fileName 建议文件名（DocumentSaveOptions.newFileNames 数组承载）
   * @returns 'ok'=写盘成功；'cancel'=用户取消（空数组）；'error'=异常
   */
  static async save(context: common.Context, bytes: Uint8Array, fileName: string): Promise<string> {
    try {
      const ctx = context as common.UIAbilityContext;
      const view = new picker.DocumentViewPicker(ctx);
      // DocumentSaveOptions 字段为 newFileNames: string[]（本 SDK 无 fileName）
      const uris = await view.save({ newFileNames: [fileName] });
      if (uris.length === 0) {
        return 'cancel';
      }
      const uri: string = uris[0];
      return await BlobSaver.runSerialized(uri, async (): Promise<string> => {
        const file: fileIo.File = await fileIo.open(uri,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        let writeOk: boolean = false;
        try {
          await BlobSaver.writeAll(file.fd, bytes);
          writeOk = true;
          return 'ok';
        } finally {
          await fileIo.close(file);
          if (!writeOk) {
            try {
              await fileIo.unlink(uri);
            } catch (_) {
              // DocumentViewPicker 授权的外部 URI 可能不支持直接 unlink，尽力清理
            }
          }
        }
      });
    } catch (e) {
      Logger.warn('BlobSaver', '保存取消或失败');
      return 'error';
    }
  }

  /** base64 → Uint8Array（同步兼容出口） */
  static fromBase64(b64: string): Uint8Array {
    return new util.Base64Helper().decodeSync(b64);
  }

  /** base64 → Uint8Array（异步解码，避免大载荷阻塞 UI 线程） */
  static async fromBase64Async(b64: string): Promise<Uint8Array> {
    return await new util.Base64Helper().decode(b64);
  }
}
