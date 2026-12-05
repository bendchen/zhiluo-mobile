// 外部笔记目录：首次启动选择（Download / SD 卡等），持久化 URI 授权，
// 并把沙箱库里的笔记文件镜像过去，用户可直接在系统文件管理器里看到。
//
// 设计边界（与手机版定稿的差异，2026-11-25 用户裁定）：
// - 定稿原定「库根固定 filesDir/wizlib，不提供选目录」；现在改为「库仍在沙箱，
//   另选一个外部目录作为笔记落地/可见目录」。这样 core/N-API 一行不用改，
//   只读、索引、搜索链路全部保持原样。
// - 外部目录是**镜像**（单向：沙箱 → 外部），不是权威数据源；用户在文件管理器里
//   改的文件不会回流进应用。若以后要双向，需另做 import 路径。
// - 只镜像笔记目录（note.md / case.json / index_files / attachments），不镜像
//   export.db / 派生索引 / 锁文件 / 回收站。

import picker from '@ohos.file.picker';
import fileShare from '@ohos.fileshare';
import fileUri from '@ohos.file.fileuri';
import uri from '@ohos.uri';
import fs from '@ohos.file.fs';
import preferences from '@ohos.data.preferences';
import common from '@ohos.app.ability.common';
import { BusinessError } from '@ohos.base';

const PREF_NAME: string = 'zhiluo_storage';
const KEY_URI: string = 'note_dir_uri';
/// 鸿蒙权限类错误码：外部目录被删除或系统收回授权时，写文件会返回这个码。
const ERR_PERMISSION_DENIED: number = 13900012;
/// 单文件复制超时：正常文件几十毫秒，4 秒足够；卡死时不再拖住整轮镜像。
const COPY_TIMEOUT_MS: number = 4000;

export class StorageDirInfo {
  uri: string = '';
  path: string = '';
  name: string = '';
}

export class MirrorResult {
  files: number = 0;
  errors: number = 0;
  /// 命中权限类错误 / 目标目录已不可用 ⇒ UI 必须提示「重新选择笔记目录」，
  /// 不能只报「N 处失败」让用户自己猜。
  denied: number = 0;
  /// 单个文件复制超时的数量：`fs.copy` 走跨进程复制通道，真机上出现过
  /// 「第 9 个文件之后再无回调、Promise 永不 resolve」，界面于是永远停在「未同步」。
  timeouts: number = 0;
  needReselect: boolean = false;
  message: string = '';
}

function store(context: common.UIAbilityContext): preferences.Preferences {
  return preferences.getPreferencesSync(context, { name: PREF_NAME });
}

export class StorageDir {
  /// URI → 可读路径 + 显示名。FileUri 继承 uri.URI，path 是解码后的真实路径。
  static infoFromUri(value: string): StorageDirInfo {
    const info: StorageDirInfo = new StorageDirInfo();
    info.uri = value;
    try {
      const u: fileUri.FileUri = new fileUri.FileUri(value);
      info.path = u.path;
      info.name = u.name;
    } catch (e) {
      info.path = '';
      info.name = value;
    }
    return info;
  }

  /// 冷启动读取已保存目录。返回 null = 首次运行，需要走选择页。
  static load(context: common.UIAbilityContext): StorageDirInfo | null {
    let saved: string = '';
    try {
      saved = store(context).getSync(KEY_URI, '') as string;
    } catch (e) {
      saved = '';
    }
    if (saved.length === 0) {
      return null;
    }
    return StorageDir.infoFromUri(saved);
  }

  /// 选中的文件夹授权通常随 picker 关闭即失效，必须持久化 + 每次启动激活。
  static async persistAndSave(context: common.UIAbilityContext, value: string): Promise<string> {
    const policy: fileShare.PolicyInfo = {
      uri: value,
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE,
    };
    try {
      await fileShare.persistPermission([policy]);
    } catch (e) {
      return '目录授权失败：' + JSON.stringify(e) + '（请在系统的文件访问授权页允许）';
    }
    try {
      await fileShare.activatePermission([policy]);
    } catch (e) {
      return '目录激活失败：' + JSON.stringify(e);
    }
    const info: StorageDirInfo = StorageDir.infoFromUri(value);
    if (info.path.length === 0) {
      return '拿不到目录路径，无法写入笔记';
    }
    try {
      if (!fs.accessSync(info.path)) {
        fs.mkdirSync(info.path, true);
      }
    } catch (e) {
      return '目录不可写：' + JSON.stringify(e);
    }
    try {
      const p: preferences.Preferences = store(context);
      p.putSync(KEY_URI, value);
      await p.flush();
    } catch (e) {
      return '目录已授权但保存失败：' + JSON.stringify(e);
    }
    return '';
  }

  /// 冷启动激活已持久化的授权。失败时返回中文原因，由 UI 决定是否重选。
  static async activate(value: string): Promise<string> {
    const policy: fileShare.PolicyInfo = {
      uri: value,
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE,
    };
    try {
      await fileShare.activatePermission([policy]);
      return '';
    } catch (e) {
      return '已保存的笔记目录授权失效，请重新选择：' + JSON.stringify(e);
    }
  }

  static async clear(context: common.UIAbilityContext): Promise<void> {
    const p: preferences.Preferences = store(context);
    p.deleteSync(KEY_URI);
    await p.flush();
  }

  /// 弹出系统文件夹选择器。手机端 selectMode=FOLDER 一次最多选一个目录。
  static async pick(context: common.UIAbilityContext): Promise<string> {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.selectMode = picker.DocumentSelectMode.FOLDER;
    opts.maxSelectNumber = 1;
    const picked: string[] = await docPicker.select(opts);
    if (picked.length === 0 || picked[0].length === 0) {
      return '';
    }
    return picked[0];
  }

  /// 把沙箱库里的笔记目录镜像到外部目录。逐篇复制，避免 fs.copy 单次 500 文件上限。
  static async mirror(info: StorageDirInfo, libraryDir: string): Promise<MirrorResult> {
    const out: MirrorResult = new MirrorResult();
    if (info.path.length === 0 || libraryDir.length === 0) {
      out.message = '笔记库或目标目录未就绪';
      out.errors++;
      return out;
    }
    // 目标目录可能已被用户在文件管理器里删除，或系统在重启后收回了授权。
    // 先探一次：只有确认可用才复制，否则给出「重新选择目录」的明确结论。
    if (!StorageDir.targetUsable(info.path)) {
      out.needReselect = true;
      out.errors++;
      out.message = '外部笔记目录已不可用（可能被删除或授权被收回）';
      return out;
    }
    let topNames: string[] = [];
    try {
      topNames = fs.listFileSync(libraryDir);
    } catch (e) {
      out.message = '读不出笔记库目录：' + JSON.stringify(e);
      out.errors++;
      return out;
    }
    const skip: string[] = ['_trash', 'secrets', 'wizhome'];
    for (const top of topNames) {
      if (top.startsWith('.') || skip.indexOf(top) >= 0) {
        continue;
      }
      const src: string = libraryDir + '/' + top;
      let st: fs.Stat;
      try {
        st = fs.statSync(src);
      } catch (e) {
        continue;
      }
      if (!st.isDirectory()) {
        // export.db / 派生索引 / 锁文件都不给用户看
        continue;
      }
      try {
        StorageDir.ensureDir(info.path + '/' + top);
        await StorageDir.copyTree(src, info.uri, info.path, [top], out);
      } catch (e) {
        if (StorageDir.isDenied(e)) {
          out.denied++;
        }
        out.errors++;
        out.message = '复制「' + top + '」失败：' + JSON.stringify(e);
      }
    }
    // 权限类失败单独表态：这句必须能指导用户点「重新选择笔记目录」。
    if (out.denied > 0) {
      out.needReselect = true;
      out.message = '外部笔记目录授权已失效，' + out.denied + ' 个文件写不进去';
    } else if (out.message.length === 0) {
      out.message = '已写入 ' + out.files + ' 个文件';
      if (out.timeouts > 0) {
        out.message += '（' + out.timeouts + ' 个文件超时未完成）';
      } else if (out.errors > 0) {
        out.message += '（' + out.errors + ' 处失败）';
      }
    }
    return out;
  }

  /// 目标目录是否仍然可用（存在且是目录）。被删或授权失效时返回 false。
  private static targetUsable(path: string): boolean {
    try {
      if (!fs.accessSync(path)) {
        return false;
      }
      return fs.statSync(path).isDirectory();
    } catch (e) {
      return false;
    }
  }

  private static isDenied(e: Object): boolean {
    const be = e as BusinessError;
    return be !== undefined && be !== null && be.code === ERR_PERMISSION_DENIED;
  }

  private static ensureDir(path: string): void {
    try {
      if (!fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      // 目录已存在等情形忽略；真正写文件时会再报一次，带具体文件名更好排查。
    }
  }

  /// 目录树复制：src 是沙箱里的一个笔记目录，segs 是外部目录 URI 下的相对路径。
  /// 目录只 `mkdir` 后递归，**不能** `fs.copy`：目标目录已存在时该调用会失败
  /// （真机实测首同步报「已写入 0 个文件（4 处失败）」，第二轮之后每轮都失败）。
  private static async copyTree(src: string, baseUri: string, destRoot: string, segs: string[],
    out: MirrorResult): Promise<void> {
    let names: string[] = [];
    try {
      names = fs.listFileSync(src);
    } catch (e) {
      out.errors++;
      return;
    }
    for (const name of names) {
      if (name.startsWith('.')) {
        continue;
      }
      const srcPath: string = src + '/' + name;
      const nextSegs: string[] = segs.concat([name]);
      let st: fs.Stat;
      try {
        st = fs.statSync(srcPath);
      } catch (e) {
        out.errors++;
        continue;
      }
      if (st.isDirectory()) {
        try {
          StorageDir.ensureDir(destRoot + '/' + nextSegs.join('/'));
          await StorageDir.copyTree(srcPath, baseUri, destRoot, nextSegs, out);
        } catch (e) {
          if (StorageDir.isDenied(e)) {
            out.denied++;
          }
          out.errors++;
        }
        continue;
      }
      const destUri: string = StorageDir.childUri(baseUri, nextSegs);
      // 2026-12-05 真机：`fs.copy` 走 distributedfile_daemon，12 篇里复制到第 9 个文件后
      // 回调不再来（日志停在 CopyFile，Promise 永不 resolve）⇒「文件同步」永远停在
      // 「未同步」；改成同步 `copyFileSync` 更糟，整块 UI 直接冻住 45 秒以上。
      // 所以保留异步 copy，但给每个文件加超时：卡住的那个记超时、继续下一个，
      // 至少能收口并如实告诉用户「N 个文件没写完」。
      const why: string = await StorageDir.copyOne(srcPath, destUri, COPY_TIMEOUT_MS);
      if (why.length === 0) {
        out.files++;
      } else {
        out.errors++;
        if (why === 'timeout') {
          out.timeouts++;
        } else if (why.indexOf(String(ERR_PERMISSION_DENIED)) >= 0) {
          out.denied++;
        }
      }
    }
  }

  /// 复制单个文件，**带超时**：返回 '' = 成功；'timeout' = 到点没回调；
  /// 其它 = 异常文本（含系统错误码，供上面的 denied 判定）。
  /// 超时的那次 copy 仍会挂在系统侧，但当它终有一天完成时只写文件，不再影响 UI 结论。
  private static async copyOne(srcPath: string, destUri: string, ms: number): Promise<string> {
    let settled: boolean = false;
    let failure: string = '';
    const work: Promise<void> = fs.copy(fileUri.getUriFromPath(srcPath), destUri);
    work.then(() => {
      settled = true;
    }).catch((e: Object) => {
      settled = true;
      failure = 'copy: ' + JSON.stringify(e);
    });
    await Promise.race([work.catch(() => {}), StorageDir.delay(ms)]);
    if (!settled) {
      return 'timeout';
    }
    return failure;
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void) => {
      setTimeout(() => { resolve(); }, ms);
    });
  }

  /// 用 URI 的 addEncodedSegment 拼子路径：中文目录名必须编码，不能手拼字符串。
  private static childUri(base: string, segs: string[]): string {
    let u: uri.URI = new uri.URI(base);
    for (const s of segs) {
      u = u.addEncodedSegment(encodeURIComponent(s));
    }
    return u.toString();
  }
}
