// 知络（ZhiLuo）· 鸿蒙阅读器 —— 八屏业务 UI（2026-11-06）+ V3.11 写路径（2026-12-02）
// S1 连接云端 / S2 首建 / S3 书架 / S4 列表 / S5 阅读 / S6 搜索 / S7 设置 / S8 异常恢复
// 口径：V3.11 开放写路径（编辑/新建/删除/改名 + 病例向导，A2 翻案）；A3 按需下载为主 +
//       「Wi-Fi 环境下载全量笔记」兜底、A4 流量开关、A5 只给重新同步清单、A6 不做阅读进度。
//       上行走 obj_sync（与桌面同一判定表）。错误码 → 中文文案表见 Models.ErrorText。
import webview from '@ohos.web.webview';
import connection from '@ohos.net.connection';
import display from '@ohos.display';
import util from '@ohos.util';
import router from '@ohos.router';
import dataPreferences from '@ohos.data.preferences';
import common from '@ohos.app.ability.common';
import { BridgeResult, WizBridge, emptyArgs } from '../common/Bridge';
import { StorageDir, StorageDirInfo, MirrorResult } from '../common/StorageDir';
import {
  PAPER, INK, CLAY, TEXT_MAIN, TEXT_SUB, LINE, CARD,
  SyncData, SettingsData, FolderItem, TreeData, NoteItem, NotesData,
  NoteDetailData, DocumentData, SearchHit, SearchData, ProgressData, CheckData,
  LogData, LibraryStatusData, InitData, formatSize, shortDate, ErrorText,
  ObjFetchItemData, ObjFetchListData, ObjFetchStatusData, ObjProbeData,
} from '../common/Models';

/// 传给 NoteEditor / CaseEditor 的路由参数
interface NoteEditorParams {
  mode: string;
  guid: string;
  title: string;
  location: string;
}
interface CaseParams {
  guid: string;
}

/// 设置页的「标签 · 值」行：做成 @Component 而**不是** @Builder。
///
/// 坑（2026-12-05 真机）：@Builder 的参数按值传递，父组件状态变了不会重算这一行 ——
/// 于是 mirrorStatus / libCount / checkData 这些值在界面上永远停在首帧，
/// 点「立即同步文件」「本地完整性自检」看起来像按钮没反应（其实后台跑了）。
/// @Component + @Prop 才会随父状态刷新。
@Component
struct KvRow {
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Row() {
      Text(this.label).fontSize(13).fontColor(TEXT_MAIN)
      Blank()
      Text(this.value).fontSize(11.5).fontColor(TEXT_SUB).maxLines(1)
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { bottom: 1 }, color: LINE })
  }
}

/// 设置页的动作项：做成**按钮**，不是「可点击的文字行」。
///
/// 理由（2026-12-05 用户反馈）：文字行看不出「这里能点」；点完之后没有任何
/// 可见变化时，用户根本不知道有没有生效。按钮本身给出可点击的暗示，`busy`
/// 时变成「执行中…」并禁用，配合统一的弹窗结果出口（见 `alertResult`）。
/// 与 KvRow 同理必须是 @Component + @Prop：@Builder 按值传参不会随状态刷新。
@Component
struct ActionButton {
  @Prop label: string = '';
  @Prop busy: boolean = false;
  @Prop hint: string = '';
  onTap: () => void = () => {};

  build() {
    Column() {
      Button(this.busy ? this.label + ' · 执行中…' : this.label, { type: ButtonType.Normal })
        .width('100%')
        .height(42)
        .borderRadius(12)
        .backgroundColor('#EFEAE0')
        .fontColor(this.busy ? TEXT_SUB : INK)
        .fontSize(13.5)
        .enabled(!this.busy)
        .opacity(this.busy ? 0.7 : 1)
        .onClick(() => {
          // try/catch 常驻：这类动作多是 async（copy / sync / 桥调用），抛异常若
          // 没人接，在真机上就是「点了没反应、日志也没有」。
          try {
            this.onTap();
          } catch (e) {
            console.error('[WIZ_UI] button threw (' + this.label + '): ' + JSON.stringify(e));
          }
        })
      if (this.hint.length > 0) {
        Text(this.hint).fontSize(10.5).fontColor(TEXT_SUB).width('100%').margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 10 })
  }
}

/// **定时同步周期选择行**（`docs/云存储定时存储逻辑.md` §6.4，2026-12-05 裁定②）。
///
/// 必须是 @Component + @Prop：@Builder 按值传参不会随父状态刷新（见 KvRow 注释）。
/// 用档位而非任意输入：手机数字键盘 + 校验成本高；要任意值去桌面 settings.json 改。
/// 档位对应秒数必须落在后端允许区间（0 或 60–86400），1 分钟是最小档。
@Component
struct SyncIntervalRow {
  @Prop minutes: number = 5; // 0 = 关闭
  onPick: (min: number) => void = () => {};

  private options: number[] = [0, 1, 5, 10, 15, 30];

  private labelOf(m: number): string {
    return m === 0 ? '关闭' : (m + ' 分');
  }

  build() {
    Column() {
      Row() {
        Text('定时同步').fontSize(13).fontColor(TEXT_SUB)
        Blank()
        Text(this.minutes === 0 ? '已关闭' : ('每 ' + this.minutes + ' 分钟'))
          .fontSize(13)
          .fontColor(INK)
      }
      .width('100%')
      .margin({ top: 6 })

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(this.options, (m: number) => {
          Button(this.labelOf(m), { type: ButtonType.Normal })
            .height(30)
            .borderRadius(9)
            .padding({ left: 12, right: 12 })
            .backgroundColor(this.minutes === m ? '#D7E6DC' : '#EFEAE0')
            .fontColor(this.minutes === m ? INK : TEXT_SUB)
            .fontSize(12)
            .margin({ right: 6, top: 6 })
            .onClick(() => this.onPick(m))
        }, (m: number) => 'sync-iv-' + m)
      }
      .width('100%')

      Text('打开应用期间每 N 分钟自动双向同步一次；关闭或切到后台不跑。')
        .fontSize(10.5).fontColor(TEXT_SUB).width('100%').margin({ top: 6 })
    }
    .width('100%')
    .margin({ top: 12 })
  }
}

/// **笔记行**（书架「最近更新」与 S4 列表共用）。
///
/// 必须是 @Component + @Prop：原先的 `@Builder NoteRow(n: NoteItem)` 是**按值传参**，
/// ArkTS 不会因为对象字段变化而重算 —— 2026-12-05 真机实测：另一端改名后
/// 定时同步已把新标题写进本地清单（`export.db` 查得到），书架却仍显示旧标题，
/// 切一次 tab 才变。与 KvRow / ActionButton 同一个坑。
@Component
struct NoteRowView {
  @Prop n: NoteItem = new NoteItem();
  onOpen: (guid: string, title: string) => void = () => {};
  onLong: (n: NoteItem) => void = () => {};

  build() {
    Row() {
      Column() {
        Text(this.n.title).fontSize(14).fontColor(TEXT_MAIN).maxLines(2).width('100%')
        Text(shortDate(this.n.data_modified) + ' · ' + this.n.location + ' · '
          + formatSize(this.n.package_size))
          .fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 4 }).maxLines(1)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.n.location.indexOf('/针灸病例/') >= 0) {
        Text('病例').fontSize(10).fontColor(INK).margin({ left: 8 })
      }
      if (!this.n.downloaded) {
        Text('未下载').fontSize(10).fontColor(CLAY).margin({ left: 8 })
      }
      if (this.n.has_attachment) {
        Text('📎').fontSize(11).margin({ left: 4 })
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(() => this.onOpen(this.n.guid, this.n.title))
    .gesture(LongPressGesture().onAction(() => this.onLong(this.n)))
  }
}

@Entry
@Component
struct Index {
  // ---------------- 状态
  @State screen: string = 'boot'; // boot|onboarding|building|main|list|reader|error
  @State tab: number = 0;         // 0 书架 / 1 搜索 / 2 同步 / 3 设置
  @State busy: boolean = false;
  @State statusText: string = '';
  @State errCode: string = '';
  @State errMessage: string = '';

  @State settings: SettingsData = new SettingsData();
  @State libraryKind: string = 'unset';
  @State configReady: boolean = false;
  @State libraryDir: string = '';
  // 外部笔记目录（首启选择；沙箱库仍由 core 管理，这里只做可见副本）
  @State storageDir: StorageDirInfo | null = null;
  @State storageHint: string = '';
  @State mirrorStatus: string = '未同步';
  /// 镜像目标目录已不可用（被删 / 授权被收回）⇒ 设置页要给出「重新选择」入口。
  @State mirrorNeedReselect: boolean = false;
  private reselectPrompted: boolean = false;
  // 设置页各按钮的「执行中」态：只用于按钮置灰 + 文案，不参与业务判断
  @State mirrorBusy: boolean = false;
  @State checkBusy: boolean = false;
  @State logBusy: boolean = false;
  @State fetchBusy: boolean = false;
  /// 补齐是从设置页点的 ⇒ 结束时弹窗给结论（书架上自动跑的不弹，免得打扰）
  private fetchFromSettings: boolean = false;
  /// 设置页外层 Scroll：日志展开后要能自动滚到底，否则「已展开」也看不见
  private mainScroller: Scroller = new Scroller();

  // S1（新对象存储引擎：与桌面端共用云端数据，reader 端只下行）
  @State endpoint: string = '';
  @State bucket: string = '';
  @State accessKey: string = '';
  @State secretKey: string = '';
  @State region: string = 'us-east-1';
  @State objUser: string = '';      // 账号 ID，英文，与桌面端一致
  @State objLib: string = '';       // 库 uuid，必须与桌面端一致
  @State objDevice: string = '';    // 设备 uuid，本机独立生成一次
  @State objDeviceName: string = '鸿蒙阅读器';
  @State testText: string = '';
  /// 输入框草稿（非 @State）：逐键 setState 会触发整屏 rebuild，真机上密码框在
  /// 键盘顶起页面时既掉字符又乱序（实测写进「前导空格 + 乱序」的 SK）。
  /// 现在只把按键记进草稿，失焦 / 回车 / 点按钮时才回写 @State。
  private drafts: Map<string, string> = new Map<string, string>();

  // S2
  @State progress: ProgressData = new ProgressData();
  @State buildText: string = '正在读取云端清单…';

  // S3 / S4
  @State folders: FolderItem[] = [];
  @State notes: NoteItem[] = [];
  @State folderPath: string = '';
  /// 目录下钻的祖先栈：列表页「返回」/ 系统侧滑返回都退一层，而不是直接跳回书架。
  private folderStack: string[] = [];
  @State sortMode: string = 'modified';
  @State noteCount: number = 0;
  // 目录下钻：allFolders 是整棵树（含二级及以下），subFolders 是当前层的子目录。
  // 只有把子目录列出来，`/针灸病例/` 这类「笔记都在子目录里」的目录才进得去。
  @State allFolders: FolderItem[] = [];
  @State subFolders: FolderItem[] = [];
  @State folderTotal: number = 0;
  /// 'cases' = 病例跨目录平铺视图；'' = 普通目录列表。刷新列表时据此选口径。
  private listSpecial: string = '';
  // 书架自己的数据源：不能与列表页共用 notes，否则后台补齐刷新书架会把列表刷成别的目录。
  @State shelfNotes: NoteItem[] = [];
  @State libCount: number = 0;

  // S5
  @State docHtml: string = '';
  private rawDocHtml: string = ''; // 未加工的原始正文：样式重注入只从这里出发
  @State docTitle: string = '';
  @State readerFrom: string = 'main';
  @State docGuid: string = '';
  @State fontSize: number = 16.5;
  @State darkReader: boolean = false;
  /// 医师姓名：病例「医师签名」默认值（本机设置，不进云端配置；只补空签名）
  @StorageLink('zhiluo_doctor_name') doctorName: string = '';
  /// 输入草稿：提交（失焦/回车）才写 AppStorage，避免逐字落盘 + 回声重写
  @State doctorDraft: string = '';
  @State fetchHint: string = '';       // 后台补齐提示（不阻塞阅读）
  @State fetchRetryGuid: string = '';  // 失败时可重试的 guid
  private fetchTimer: number = -1;
  private fetchPollCount: number = 0;
  private fetchSeq: string = '';
  // 新引擎按需补齐（先补大笔记）：清单离线取，补齐在后台线程，UI 只轮询。
  @State objFetchPending: ObjFetchItemData[] = [];
  @State objFetchHint: string = '';
  private objFetchTimer: number = -1;
  private objFetchSeq: string = '';
  private objFetchPollCount: number = 0;
  private webController: webview.WebviewController = new webview.WebviewController();

  // S6
  @State keyword: string = '';
  @State hits: SearchHit[] = [];
  @State searchMs: number = 0;
  @State history: string[] = [];
  private searchTimer: number = -1;

  // S7
  @State wifiFull: boolean = false;       // A3：Wi-Fi 环境下载全量笔记（默认关）
  @State allowCellular: boolean = false; // A4：使用流量下载
  /// 只读笔记开关：开 = 仅可查看（新建/编辑/病例向导/删除全部拦截），关 = 恢复读写。
  /// 本机偏好（preferences `zhiluo_settings.read_only_notes`），默认开（用户 2026-12-05 指定）。
  @State readOnlyNotes: boolean = true;
  @State checkData: CheckData = new CheckData();
  @State blobProbeText: string = '未测'; // P3：wizBlob 二进制通道自检结果
  @State logLines: string[] = []; // 只在异常页展示（设置页已按用户要求撤掉入口）
  // —— 设置页可编辑项（2026-12-05 用户裁定：每一项都要能改，输入项要有保存按钮）——
  @State cloudEditing: boolean = false;  // 云端配置展开编辑
  @State cloudMsg: string = '';          // 云端保存 / 探测结论
  @State doctorMsg: string = '';         // 医师姓名保存提示

  // ---- 定时同步（`docs/云存储定时存储逻辑.md` §6.1；2026-12-05 裁定①②⑤）----
  /// 周期（分钟，0 = 关闭）。**本机偏好**，存 preferences `zhiluo_settings.syncIntervalMin`；
  /// 不进 settings.obj（那是云端共享配置，多设备会互相覆盖周期）。
  @State syncIntervalMin: number = 5;
  /// 自重排计时器句柄（-1 = 没有在排）
  private autoSyncTimerId: number = -1;
  /// 上一轮自动同步的结论（**诊断用**，只读展示，如 `07:12 · 无变化`）。
  /// 为什么必须有：计时链一旦静默死掉（回调抛异常 / 计时器被清后没重排），界面上
  /// 一个症状都没有 —— 2026-12-05 真机踩过「1 分钟周期、亮屏前台、零导航，2 分半
  /// 没跑过一轮」，全靠人肉猜。有了这行，设置页一眼能看出心跳还在不在。
  @State autoTickText: string = '尚未运行';

  aboutToAppear(): void {
    // 待上行标记必须跨进程存活：保存只落了本机，若用户此刻被系统杀进程/直接关机，
    // 内存里的标记就没了，下次打开也不会自动补上行（数据不丢，但要用户自己点「同步」）。
    // 落成持久属性后，重开应用在书架 onPageShow 就会收口。
    PersistentStorage.persistProp<number>('zhiluo_pending_uplink', 0);
    // 本机设置（医师姓名 / 字号 / 深色 / 流量）：preferences 显式读写，
    // 见 loadLocalPrefs 注释为什么不用 PersistentStorage
    this.loadLocalPrefs();
    this.bootAsync();
  }

  /// 从编辑器/病例向导返回：写路径改了本地库，列表/书架必须重取。
  /// 标记由编辑页写（AppStorage `zhiluo_library_dirty`），没写过就什么都不做。
  onPageShow(): void {
    const dirty = AppStorage.get<number>('zhiluo_library_dirty');
    if (dirty !== undefined && dirty > 0) {
      AppStorage.setOrCreate('zhiluo_library_dirty', 0);
      if (this.screen === 'reader') {
        // 阅读页看不到书架：只重取正文。书架刷新留给 leaveReader ——
        // 在这里多刷一遍要额外付 `tree`+`notes`（实测约 0.4s，带附图包时更久），
        // 全是保存返回后的白卡时间。
        const args: Record<string, string> = { 'guid': this.docGuid, 'title': this.docTitle };
        const doc = this.call('note_document', args);
        if (doc.ok) {
          const d: DocumentData = doc.data as DocumentData;
          this.renderDocument(d.html, this.docGuid, false);
        }
      } else {
        this.loadShelf();
        if (this.screen === 'list') {
          this.refreshCurrentList();
        }
      }
    }
    // 病例向导保存只落了本机，上行在这里收口（见 syncPendingUplink）。
    // 阅读页先不动：`obj_sync` 是阻塞调用，正在看正文时卡一下比晚几秒更难受；
    // 离开阅读页（leaveReader）或手动同步时会收口。
    if (this.screen !== 'reader') {
      this.syncPendingUplink();
    }
    // 回到前台/从编辑器返回：定时器重新计（§6.2）。编辑器那边 onPageHide 已停表，
    // 这里重排 ⇒ 不会出现"刚从编辑器回来就立刻同步"的卡顿。
    this.scheduleAutoSync();
  }

  /// 页面被独立路由（NoteEditor / CaseEditor）压住：**必须停表**。
  /// Index 退居后台但手写 `setTimeout` 仍会触发，届时 `screen` 还是 `main`，
  /// 光靠门条件拦不住（会卡一次 1.2–1.9s 的阻塞桥调用）。
  onPageHide(): void {
    this.stopAutoSync();
  }

  aboutToDisappear(): void {
    this.stopAutoSync();
  }

  // ---------------- 定时同步（§6.1）

  /// 周期毫秒；0 = 关闭
  private syncIntervalMs(): number {
    return this.syncIntervalMin * 60 * 1000;
  }

  /// 自重排（T6）：先清旧计时器再排下一轮，**不用裸 setInterval**
  private scheduleAutoSync(): void {
    this.stopAutoSync();
    const ms: number = this.syncIntervalMs();
    if (ms <= 0) {
      return; // 关闭：不留计时器
    }
    this.autoSyncTimerId = setTimeout(() => this.autoSyncTick(), ms);
  }

  private stopAutoSync(): void {
    if (this.autoSyncTimerId >= 0) {
      clearTimeout(this.autoSyncTimerId);
      this.autoSyncTimerId = -1;
    }
  }

  /// 到点：门条件全过才跑，跑/跳过都排下一轮（跳过不是失败，绝不报错）
  ///
  /// **try/finally 是硬要求**（2026-12-05 真机校准）：自重排链条只要回调里抛一次异常，
  /// 末尾的 `scheduleAutoSync()` 就永远不执行 ⇒ 定时同步**永久停摆，且界面无任何症状**
  /// （实测：桌面改名后手机 2 分半、周期 1 分钟、亮屏前台、零导航也没动，手动点一下
  /// 档位才复活）。所以这里异常一律吞掉、重排放进 `finally`。
  private autoSyncTick(): void {
    this.autoSyncTimerId = -1;
    try {
      if (this.autoSyncAllowed()) {
        this.manualSync(false, true);
      }
    } catch (e) {
      // 定时轮绝不把异常抛给 UI 线程，也绝不因此断链（T6）
      this.autoTickText = this.hhmmNow() + ' · 异常已跳过';
    } finally {
      this.scheduleAutoSync();
    }
  }

  /// `07:12` 形式（诊断文案用，不做本地化）
  private hhmmNow(): string {
    const d: Date = new Date();
    const h: number = d.getHours();
    const m: number = d.getMinutes();
    return (h < 10 ? '0' + h.toString() : h.toString()) + ':' +
      (m < 10 ? '0' + m.toString() : m.toString());
  }

  /// **定时轮的门条件**（§6.1，全过才跑）。
  ///
  /// 关键：`busy` / 流量 必须在这里拦，**不能**指望 manualSync 内部拦——那里会写
  /// `statusText`（「正在同步中…」「等待 Wi-Fi…」），定时轮本该静默跳过却闪一下状态栏（T8）。
  private autoSyncAllowed(): boolean {
    if (this.busy) {
      return false; // 手动/写后正在同步，手动优先（T2）
    }
    // 阅读器是内部状态 screen='reader'（不是路由）：桥调用阻塞，看正文时不能卡
    if (this.screen !== 'main' && this.screen !== 'list') {
      return false; // boot/onboarding/building/reader/error/storage 都不跑
    }
    if (!this.canDownload()) {
      return false; // A4：蜂窝且未允许用流量 ⇒ 不自动跑（与写后收口同口径）
    }
    const o = this.settings.obj;
    if (!o.enabled) {
      return false;
    }
    // 配对判据看 obj（**不是** settings.sync.initialized：那是旧引擎字段）
    if (o.user.trim().length === 0 || o.lib.trim().length === 0 || o.device.trim().length === 0) {
      return false;
    }
    return true;
  }

  /// 设置页选周期：落盘 + 立即重排 + toast 给结论（改完即时生效，无需重启）
  private setSyncInterval(min: number): void {
    this.syncIntervalMin = min;
    this.putLocal('syncIntervalMin', min);
    this.scheduleAutoSync();
    this.toast(min === 0 ? '已关闭定时同步' : ('定时同步已设为 ' + min + ' 分钟'));
  }

  /// **这一轮有没有实际变化**（T7 判据，2026-12-05 真机校准）。
  ///
  /// 不能只看 `outcome === 'NoChange'`：引擎的 NoChange 还要求 `phase_a.requests <= 2`，
  /// 手机库小 ⇒ 「远端改名/改标签」这类只折叠日志的轮次会被报成 `NoChange`，
  /// 于是这里跳过 `loadShelf` ⇒ 清单已更新、书架仍显示旧标题（真机实测：要切 tab 才变）。
  /// 判据改成**实际产出**：committed 非空 / 折叠了日志记录 / 落了正文或字节 / 上行提交。
  private syncRoundChanged(data: Object): boolean {
    const rep = data as Record<string, Object>;
    const cm = rep.committed as Object[];
    if (cm !== undefined && cm !== null && cm.length > 0) {
      return true;
    }
    const a = rep.phase_a as Record<string, Object>;
    if (a !== undefined && a !== null) {
      const rec = a.records as number;
      if (rec !== undefined && rec > 0) {
        return true;
      }
    }
    const b = rep.phase_b as Record<string, Object>;
    if (b !== undefined && b !== null) {
      const bn = b.notes as number;
      const bb = b.bytes as number;
      if ((bn !== undefined && bn > 0) || (bb !== undefined && bb > 0)) {
        return true;
      }
    }
    const c = rep.phase_c as Record<string, Object>;
    if (c !== undefined && c !== null) {
      const cn = c.notes as number;
      if (cn !== undefined && cn > 0) {
        return true;
      }
    }
    return false;
  }

  /// 系统返回（左/右边缘侧滑进来的返回手势、返回键）默认会直接退出应用。
  /// 现在按当前所在页往后退一层；退无可退时才交回系统（在书架上侧滑即退出）。
  /// 返回 true = 本页已处理，系统不再退出应用。
  onBackPress(): boolean {
    return this.handleBack();
  }

  /// 一条返回逻辑，系统返回键与侧滑手势共用，避免两处口径漂移。
  private lastBackMs: number = 0;

  private handleBack(): boolean {
    // 系统返回手势与应用内侧滑可能对同一次拖动各触发一次 ⇒ 300ms 内只认第一次，
    // 否则一次侧滑会连退两层（列表直接跳回书架）。
    const now: number = Date.now();
    if (now - this.lastBackMs < 300) {
      return true;
    }
    this.lastBackMs = now;
    if (this.screen === 'reader') {
      this.leaveReader();
      return true;
    }
    if (this.screen === 'list') {
      this.backFromList();
      return true;
    }
    if (this.screen === 'error') {
      this.screen = this.configReady ? 'main' : 'onboarding';
      return true;
    }
    if (this.screen === 'building') {
      // 建库/首同步进行中：不让侧滑把同步打断在半路
      return true;
    }
    if (this.screen === 'main' && this.tab !== 0) {
      // 主屏其他 Tab：先回书架，再退才退出应用
      this.tab = 0;
      this.loadShelf();
      return true;
    }
    return false;
  }

  // ---------------- 侧滑返回（应用内自己判，不依赖系统手势）
  // 为什么自己判：这个应用是单 @Entry 页、没有 Navigation 栈，系统返回手势在列表/阅读页
  // 会直接把应用退到桌面（用户实测：和「腾讯新闻」不一样）。这里在根容器上收水平拖动，
  // 左缘向右滑、右缘向左滑都退一层；判不出来就什么都不做，不误伤 Web 里的横向操作。
  private swipeStartX: number = 0;
  private swipeStartY: number = 0;
  private swipeDx: number = 0;
  private swipeDy: number = 0;
  private screenWidthVpCache: number = 0;

  private screenWidthVp(): number {
    if (this.screenWidthVpCache > 0) {
      return this.screenWidthVpCache;
    }
    try {
      this.screenWidthVpCache = this.getUIContext().px2vp(display.getDefaultDisplaySync().width);
    } catch (e) {
      this.screenWidthVpCache = 360;
    }
    return this.screenWidthVpCache;
  }

  /// 根容器的触摸：按下记起点，抬起判定。用窗口坐标，与 Scroll / Web 的位置无关。
  private onRootTouch(e: TouchEvent): void {
    if (e.type === TouchType.Down) {
      if (e.touches.length === 0) {
        return;
      }
      this.swipeStartX = e.touches[0].windowX;
      this.swipeStartY = e.touches[0].windowY;
      this.swipeDx = 0;
      this.swipeDy = 0;
      return;
    }
    if (e.type === TouchType.Move) {
      if (e.touches.length === 0) {
        return;
      }
      this.swipeDx = e.touches[0].windowX - this.swipeStartX;
      this.swipeDy = e.touches[0].windowY - this.swipeStartY;
      return;
    }
    if (e.type === TouchType.Up) {
      this.applySwipeBack(this.swipeDx, this.swipeDy);
      this.swipeDx = 0;
      this.swipeDy = 0;
    }
  }

  private applySwipeBack(dx: number, dy: number): void {
    // 必须是「横向为主」的拖动，避免竖着滚列表时被误判
    if (Math.abs(dx) < Math.abs(dy) * 1.5) {
      return;
    }
    const fromLeft: boolean = this.swipeStartX <= 130 && dx >= 90;
    const fromRight: boolean = this.swipeStartX >= this.screenWidthVp() - 130 && dx <= -90;
    if (!fromLeft && !fromRight) {
      return;
    }
    this.handleBack();
  }

  // ---------------- 桥调用与通用错误出口
  private call(method: string, args: Object): BridgeResult {
    return WizBridge.call(method, args);
  }

  private fail(r: BridgeResult): void {
    this.errCode = r.code;
    this.errMessage = r.message;
    this.screen = 'error';
    this.busy = false;
  }

  /// 设置页所有可执行动作的统一结果出口。
  ///
  /// 用弹窗而不是只改页内某一行：这些动作（自检 / 镜像 / 读日志 / 重新同步）
  /// 的结论常常和操作处不在同一屏，只写状态栏等于「点了不知道哪里会有反应」。
  private alertResult(title: string, message: string): void {
    this.getUIContext().showAlertDialog({
      title: title,
      message: message,
      confirm: { value: '好', action: () => {} },
    });
  }

  /// 就地失败出口：留在原页弹窗，不跳 S8 异常页（自检失败不等于整个应用不可用）
  private alertError(title: string, r: BridgeResult): void {
    this.alertResult(title + '未完成', ErrorText.title(r.code) + '\n错误码：' + r.code +
      (r.message.length > 0 ? '\n' + r.message : ''));
  }

  private toast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
    } catch (e) {
      console.info('[WIZ_UI] toast skipped: ' + msg);
    }
  }

  /// 重新读一次 settings。`obj_config_set` 写的是 Rust 侧配置，ArkTS 的
  /// `this.settings` 不会跟着变，所以首次同步后设置页「云端」区块一直显示「未配置」，
  /// 必须重启才回显。凡配置落盘成功都刷一次。
  private reloadSettings(): void {
    const st = this.call('settings_get', emptyArgs());
    if (st.ok) {
      this.settings = st.data as SettingsData;
    }
  }

  private async bootAsync(): Promise<void> {
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const initArgs: Record<string, string> = { 'filesDir': context.filesDir };
    const init = this.call('init', initArgs);
    if (!init.ok) {
      this.fail(init);
      return;
    }
    if (init.ok) {
      const d: InitData = init.data as InitData;
      if (d.library_dir !== undefined && d.library_dir.length > 0) {
        this.libraryDir = d.library_dir;
      }
    }
    const st = this.call('settings_get', emptyArgs());
    this.configReady = st.ok;
    if (st.ok) {
      const s: SettingsData = st.data as SettingsData;
      this.settings = s;
      const o = s.obj;
      this.endpoint = o.endpoint;
      this.bucket = o.bucket;
      this.accessKey = o.access_key_id;
      this.region = o.region;
      this.objUser = o.user;
      this.objLib = o.lib;
      this.objDevice = o.device;
      this.objDeviceName = o.device_name.length > 0 ? o.device_name : '鸿蒙阅读器';
      // 设备 ID 本机生成一次，保存配置时写进 settings.obj.device；重装即新 uuid
      if (this.objDevice.length === 0) this.objDevice = util.generateRandomUUID();
      this.fontSize = s.font_size > 0 ? s.font_size : 16.5;
      this.wifiFull = s.sync.download_policy === 'full';
    }
    const lib = this.call('library_status', emptyArgs());
    if (lib.ok) {
      const l: LibraryStatusData = lib.data as LibraryStatusData;
      this.libraryKind = l.library_kind;
    }
    // 首次运行：必须先选一个外部笔记目录（Download / SD 卡），否则文件只在应用沙箱里，
    // 用户在系统文件管理器中看不到。跳过仅在明确点击时允许。
    const saved: StorageDirInfo | null = StorageDir.load(context);
    if (saved !== null) {
      const err: string = await StorageDir.activate(saved.uri);
      if (err.length === 0) {
        this.storageDir = saved;
      } else {
        this.storageHint = err;
      }
    }
    if (this.storageDir === null) {
      this.screen = 'storage';
      return;
    }
    this.continueBoot();
  }

  private continueBoot(): void {
    this.screen = (this.configReady && this.settings.sync.initialized) ? 'main' : 'onboarding';
    if (this.screen === 'main') {
      this.loadShelf();
      this.refreshObjFetchList();
    }
  }

  private async pickStorage(): Promise<void> {
    this.busy = true;
    this.storageHint = '';
    try {
      const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const picked: string = await StorageDir.pick(context);
      if (picked.length === 0) {
        this.storageHint = '已取消选择，可稍后在设置里重新选';
        return;
      }
      const err: string = await StorageDir.persistAndSave(context, picked);
      if (err.length > 0) {
        this.storageHint = err;
        return;
      }
      this.storageDir = StorageDir.infoFromUri(picked);
      this.storageHint = '';
      this.mirrorNeedReselect = false;
      this.reselectPrompted = false;
      this.mirrorStatus = '未同步';
      this.continueBoot();
    } catch (e) {
      this.storageHint = '选择目录失败：' + JSON.stringify(e);
    } finally {
      this.busy = false;
    }
  }

  private async changeStorage(): Promise<void> {
    const context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    await StorageDir.clear(context);
    this.storageDir = null;
    this.storageHint = '';
    this.mirrorNeedReselect = false;
    this.mirrorStatus = '未同步';
    this.screen = 'storage';
  }

  /// 沙箱库 → 外部目录的单向镜像；同步完成 / 补下完成后各触发一次。
  /// `base` = 需要保留的状态结论；`''` 表示只更新「文件同步」一行、不动书架状态栏。
  /// 原实现把镜像结果直接写进 statusText，会把「清单已是最新」这类同步结论覆盖掉。
  private async mirrorNotes(base: string): Promise<void> {
    const dirPath: string = this.storageDir === null ? '' : (this.storageDir.path ?? '');
    console.info('[WIZ_UI] mirror notes: dir=' + (this.storageDir !== null ? this.storageDir.name : 'null') +
      ' path.len=' + dirPath.length + ' lib.len=' + this.libraryDir.length);
    if (dirPath.length === 0 || this.libraryDir.length === 0) {
      // 早先这里是静默 return：真机上「立即同步文件到笔记目录」点了毫无反应，
      // 也看不出是目录没就绪还是库没就绪。宁可给结论，也别让按钮像坏的。
      const why: string = dirPath.length === 0
        ? '外部目录路径不可用（请重新选择笔记目录）'
        : '笔记库未就绪';
      this.mirrorStatus = why;
      console.info('[WIZ_UI] mirror skipped: ' + why);
      return;
    }
    this.mirrorStatus = '正在写入…';
    // 上面已按 dirPath 收窄过，这里显式断言（null 已提前 return）
    const dir: StorageDirInfo = this.storageDir as StorageDirInfo;
    const r: MirrorResult = await StorageDir.mirror(dir, this.libraryDir);
    this.mirrorStatus = r.message;
    this.mirrorNeedReselect = r.needReselect;
    if (base.length > 0) {
      this.statusText = base + ' · ' + r.message;
    }
    if (r.needReselect) {
      this.promptReselectDir();
    }
  }

  /// 设置页「立即同步文件到笔记目录」按钮：跑完必须给一句结论。
  /// 目录/库未就绪时 mirrorNotes 会把原因写进 mirrorStatus —— 这里连带弹窗。
  private async mirrorNow(): Promise<void> {
    if (this.mirrorBusy) {
      return;
    }
    this.mirrorBusy = true;
    this.mirrorStatus = '正在写入…';
    await this.mirrorNotes('');
    this.mirrorBusy = false;
    // needReselect 时 promptReselectDir 已经弹了带「重新选择」动作的窗，别再叠一个
    if (!this.mirrorNeedReselect) {
      this.alertResult('文件同步完成', this.mirrorStatus);
    }
  }

  /// 目录失效要给可执行的下一步，不能只报「N 处失败」让用户自己猜。
  private promptReselectDir(): void {
    if (this.reselectPrompted) {
      return;
    }
    this.reselectPrompted = true;
    // API 18+ 推荐走 UIContext，全局 AlertDialog.show 已废弃
    this.getUIContext().showAlertDialog({
      title: '笔记目录已失效',
      message: '外部笔记目录写不进去（可能被删除，或系统收回了授权）。重新选择一个目录后，笔记会继续同步过去；应用内的笔记库不受影响。',
      primaryButton: {
        value: '重新选择',
        action: () => {
          this.reselectPrompted = false;
          this.changeStorage();
        },
      },
      secondaryButton: {
        value: '稍后',
        action: () => {
          this.reselectPrompted = false;
        },
      },
    });
  }

  // ---------------- S1 配置（新对象存储引擎；与桌面端共用云端数据）
  private configArgs(): Record<string, string> {
    // 统一裁剪空白：密码框在键盘遮挡/页面重排时会带进前导空格（真机实测），
    // 这类字符不会报错，只会让 OSS 回 SignatureDoesNotMatch。
    return {
      'endpoint': this.endpoint.trim(),
      'bucket': this.bucket.trim(),
      'region': this.region.trim(),
      'accessKeyId': this.accessKey.trim(),
      'secretKey': this.secretKey.trim(),
      'user': this.objUser.trim(),
      'lib': this.objLib.trim(),
      'device': this.objDevice.trim(),
      'deviceName': this.objDeviceName.trim(),
      'downloadPolicy': this.wifiFull ? 'full' : 'on_demand',
    };
  }

  private testConnection(): void {
    // 焦点可能还在某个输入框里（点按钮不一定触发 onBlur）⇒ 先把草稿全部回写
    this.commitAllFields();
    this.busy = true;
    const cfg = this.call('obj_config_set', this.configArgs());
    if (!cfg.ok) {
      // 配置类错误指回表单，不跳整页错误屏（P0-1 / P0-4「指回具体字段」）。
      this.busy = false;
      this.testText = '请补齐配置：' + ErrorText.title(cfg.code) + ' · ' + cfg.code;
      return;
    }
    // 只读探测：I6 桶级守卫 + 首配对三态，不含任何云端写
    const r = this.call('obj_probe', emptyArgs());
    // 配置已经落盘（哪怕探测失败）⇒ 刷回内存，设置页才能显示真实连接信息
    this.reloadSettings();
    this.busy = false;
    if (!r.ok) {
      this.testText = '连接失败：' + ErrorText.title(r.code) + ' · ' + r.code;
      return;
    }
    // 探测结果是五态动作（§5.5 J1）：`reject` 说明目标位置不是本软件的数据。
    // 这时**不能**报「连接成功」—— 用户接着点开始使用会一路撞到 OBJ_TARGET_REJECTED。
    const probe: ObjProbeData = r.data as ObjProbeData;
    if (probe.action === 'reject') {
      this.testText = '目标位置不是本软件的数据：' + probe.message;
      return;
    }
    this.testText = probe.action === 'incremental'
      ? '连接成功 · 已配对，将按增量同步'
      : '连接成功 · 只读通道可用';
    this.secretKey = ''; // 不留在内存里
  }

  private startFirstSync(): void {
    this.commitAllFields();
    const cfg = this.call('obj_config_set', this.configArgs());
    if (!cfg.ok) {
      this.fail(cfg);
      return;
    }
    const probe = this.call('obj_probe', emptyArgs());
    if (!probe.ok) {
      this.fail(probe);
      return;
    }
    const p: ObjProbeData = probe.data as ObjProbeData;
    if (p.action === 'reject') {
      this.errCode = 'OBJ_TARGET_REJECTED';
      this.errMessage = p.message;
      this.screen = 'error';
      this.busy = false;
      return;
    }
    // `pair_reset` = 本机状态还指着另一个库 ⇒ 先丢弃同步状态再冷启动（笔记不清，
    // 手机是只读端）。其余动作一律 `reset=false`：已配对设备走增量，
    // **绝不能**因为「云端非空」就重置。
    const resetLocal: boolean = p.action === 'pair_reset';
    this.screen = 'building';
    this.buildText = '正在下行云端笔记…';
    // 让进度屏先渲染，再执行同步（桥为同步调用；相位 B 全量下行内容）
    setTimeout(() => {
      // 首轮只下清单/元数据；正文统一由 `obj_fetch_*` 补齐（大笔记不再拖慢首屏）。
      const syncArgs: Record<string, string | boolean> = { 'metaOnly': true, 'resetLocal': resetLocal };
      const r = this.call('obj_sync_down', syncArgs);
      if (!r.ok) {
        this.fail(r);
        return;
      }
      const base: string = this.wifiFull ? '清单已就绪 · 正在下载全量正文' : '清单已就绪 · 正文按需补齐';
      this.buildText = base;
      // 配置与 initialized 都由 Rust 侧落盘；读回来设置页「云端」区块立刻有值
      this.reloadSettings();
      this.screen = 'main';
      this.loadShelf();
      this.refreshObjFetchList();
      this.mirrorNotes(base);
      if (this.wifiFull && this.canDownload()) {
        this.startBigFetch();
      }
    }, 80);
  }

  // ---------------- 同步（tab 2 / 下拉刷新 / 设置页重试）
  /// A4：默认仅 Wi-Fi 下行。判断不可用时放行（不阻断用户手动同步）。
  private isWifi(): boolean {
    try {
      if (!connection.hasDefaultNetSync()) {
        return false;
      }
      const net: connection.NetHandle = connection.getDefaultNetSync();
      // API 26：网络类型在 getNetCapabilitiesSync().bearerTypes（数组，通常只有一项）。
      const caps: connection.NetCapabilities = connection.getNetCapabilitiesSync(net);
      const types: connection.NetBearType[] = caps.bearerTypes;
      return types.indexOf(connection.NetBearType.BEARER_WIFI) >= 0;
    } catch (e) {
      return true;
    }
  }

  private canDownload(): boolean {
    return this.allowCellular || this.isWifi();
  }

  /// `fromSettings` = 设置页「重新同步清单」按钮 ⇒ 开始/结束/被拦都用弹窗说清楚；
  /// TabBar 与同步页触发的自动同步保持原样（那里有常驻状态栏）。
  /// 手动同步 / 定时同步共用的执行体（§6.3）。
  ///
  /// `fromSettings` = 用户从设置页点的（结束后弹窗给结论）；
  /// `auto` = 定时轮触发：**不弹窗、无变化时完全静默**（T3 / T7），
  /// 且被 busy / 流量拦下时**不写 statusText**（T8，门条件已在 autoSyncAllowed 拦过一遍，
  /// 这里是窄缝兜底）。
  private manualSync(fromSettings: boolean = false, auto: boolean = false): void {
    if (this.busy) {
      if (auto) {
        return; // T8：定时轮静默跳过，不闪「正在同步中…」
      }
      this.statusText = '正在同步中…';
      if (fromSettings) {
        this.alertResult('正在同步', '上一次同步还没结束，请等它完成后再点。');
      }
      return;
    }
    // A4：关闭「使用流量下载」时蜂窝网络一律不自动下行。
    if (!this.canDownload()) {
      if (auto) {
        return; // T8：静默跳过（写后收口仍会置「待同步」文案，那是保存路径的事）
      }
      this.statusText = '等待 Wi-Fi · 可在设置里打开「使用流量下载」';
      if (fromSettings) {
        this.alertResult('未开始同步',
          '当前不在 Wi-Fi 下，且「使用流量下载」是关闭的。\n\n' +
          '连上 Wi-Fi，或到设置「下行策略」里打开「使用流量下载」再试。');
      }
      return;
    }
    const prevStatus: string = this.statusText; // T7：定时轮无变化时恢复它
    this.busy = true;
    this.statusText = auto ? '定时同步中…' : '正在双向同步…';
    setTimeout(() => {
      // V3.11 writer：手动同步走**全量** obj_sync（A→fold→B→相位 C）——
      // 旧 reader 时代的 obj_sync_down 跳过相位 C ⇒ 下行删除裁决永不执行
      // （真机实测：另一端删篇 → 手机同步后书架仍留着），本机待上行编辑也靠它收口。
      const r = this.call('obj_sync', emptyArgs());
      this.busy = false;
      if (!r.ok) {
        this.statusText = '同步失败：' + ErrorText.title(r.code);
        if (auto) {
          // T3：自动触发失败只留状态栏 + 日志（Rust 侧已写 sync.log），绝不弹窗
          this.autoTickText = this.hhmmNow() + ' · 失败：' + r.code;
        } else if (fromSettings) {
          this.alertError('重新同步清单', r);
        } else {
          this.fail(r);
        }
        return;
      }
      const changed: boolean = this.syncRoundChanged(r.data);
      if (!changed) {
        // T7 / 裁定③：无变化 ⇒ 不给结论、不写日志；状态栏恢复原值。
        // 但**定时轮仍要静默刷新一次书架**：变化判据可能因引擎口径（requests<=2）
        // 把「只折叠了远端元数据」判成无变化，而本地清单其实已更新 ——
        // 真机实测（2026-12-05）会出现「清单已新、书架还显示旧标题」。
        // 刷新只读本地（tree+notes），不出网、不动状态栏。
        if (auto) {
          this.loadShelf();
          this.refreshObjFetchList();
          this.autoTickText = this.hhmmNow() + ' · 无变化';
        }
        this.statusText = auto ? prevStatus : '清单已是最新';
        return;
      }
      const base: string = '双向同步完成 · 正文按需补齐';
      if (auto) {
        this.autoTickText = this.hhmmNow() + ' · 有变化';
      }
      this.statusText = base;
      this.loadShelf();
      this.refreshObjFetchList();
      this.mirrorNotes(base).then(() => {
        // 目录失效时 promptReselectDir 已经弹了带「重新选择」的窗，别再叠一个
        if (fromSettings && !this.mirrorNeedReselect) {
          this.alertResult('同步完成',
            '本机现有 ' + this.libCount + ' 篇笔记。\n' +
            '文件副本：' + this.mirrorStatus + '\n\n' +
            '正文按需补齐：未下载的篇目在「按需补齐」里列出，可点下面的按钮一次补完。');
        }
      });
      if (this.wifiFull && this.canDownload()) {
        this.startBigFetch();
      }
    }, 60);
  }

  // ---------------- S3 书架 / S4 列表
  private loadShelf(): void {
    const t = this.call('tree', emptyArgs());
    if (t.ok) {
      const d: TreeData = t.data as TreeData;
      // 整棵树都留着：列表页要靠它列出当前层的子目录
      this.allFolders = d.folders;
      const top: FolderItem[] = [];
      for (const f of d.folders) {
        // total_count=0 的是笔记包目录（`{目录}/{标题}/`）或空目录，
        // 点进去必然 0 篇，不摆到书架上。
        if (f.level === 1 && f.total_count > 0) {
          top.push(f);
        }
      }
      this.folders = top.slice(0, 6);
    }
    // 书架单独取一份全量，不写 this.notes：列表页正开着某个目录时不能被刷掉
    const args: Record<string, string> = { 'folder': '', 'sort': this.sortMode };
    const r = this.call('notes', args);
    if (!r.ok) {
      // 索引未建不是「故障」，只给空态引导（P0-2 的空窗产品化）。
      this.shelfNotes = [];
      this.libCount = 0;
      this.statusText = r.code === 'INDEX_NOT_READY' ? '先同步一次清单，就能开始浏览' : r.message;
      return;
    }
    const d: NotesData = r.data as NotesData;
    this.shelfNotes = d.notes;
    this.libCount = d.count;
  }

  /// 树里的目录 path 形如 `/针灸病例/`（带尾斜杠），清单的 `location` 不带尾斜杠。
  /// 两端必须归一，否则按目录取笔记永远是 0 篇。
  private normFolder(folder: string): string {
    let s: string = folder;
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// 目录显示名。树里的 path 带尾斜杠，直接 substring 会得到空串。
  private folderName(path: string): string {
    const p: string = this.normFolder(path);
    const i: number = p.lastIndexOf('/');
    return i >= 0 ? p.substring(i + 1) : p;
  }

  /// 列表页的篇数说明：有子目录时同时给出「本层」和「全子树」，与书架卡片口径一致。
  private listCountText(): string {
    if (this.subFolders.length === 0) {
      return this.noteCount + ' 篇';
    }
    return this.noteCount + ' 篇 · ' + this.subFolders.length + ' 个子目录，共 ' + this.folderTotal + ' 篇';
  }

  /// 当前目录的**下一层**子目录：没有这些入口，笔记全在子目录里的目录就永远打不开。
  private computeSubFolders(folder: string): FolderItem[] {
    const out: FolderItem[] = [];
    const base: string = this.normFolder(folder);
    if (base.length === 0) {
      return out;
    }
    let depth: number = 0;
    for (const seg of base.split('/')) {
      if (seg.length > 0) {
        depth++;
      }
    }
    const prefix: string = base + '/';
    for (const f of this.allFolders) {
      // 笔记包目录（`{目录}/{标题}/`）也会出现在树里，但它 0 篇、点进去是空的：
      // 只列真正含笔记的子目录，避免「子目录入口指向空壳」。
      if (f.level === depth + 1 && f.total_count > 0 &&
          this.normFolder(f.path).startsWith(prefix)) {
        out.push(f);
      }
    }
    return out;
  }

  /// 该目录（含子目录）的篇数，与书架卡片上的数字同源，避免「卡片 2 篇 / 里面 0 篇」。
  private subtreeCount(folder: string): number {
    const key: string = this.normFolder(folder);
    for (const f of this.allFolders) {
      if (this.normFolder(f.path) === key) {
        return f.total_count;
      }
    }
    return 0;
  }

  private loadNotes(folder: string): void {
    this.subFolders = this.computeSubFolders(folder);
    this.folderTotal = this.subtreeCount(folder);
    const args: Record<string, string> = { 'folder': this.normFolder(folder), 'sort': this.sortMode };
    const r = this.call('notes', args);
    if (!r.ok) {
      this.notes = [];
      this.noteCount = 0;
      this.statusText = r.code === 'INDEX_NOT_READY' ? '先同步一次清单，就能开始浏览' : r.message;
      return;
    }
    const d: NotesData = r.data as NotesData;
    this.notes = d.notes;
    this.noteCount = d.count;
  }

  private openFolder(path: string): void {
    // 从书架 / 搜索进入是第一层（栈清空）；在列表里继续下钻才记栈。
    if (this.screen === 'list' && this.listSpecial === '' &&
      this.normFolder(this.folderPath) !== this.normFolder(path)) {
      this.folderStack.push(this.folderPath);
    } else if (this.screen !== 'list') {
      this.folderStack = [];
    }
    this.enterFolder(path);
  }

  private enterFolder(path: string): void {
    this.folderPath = path;
    this.listSpecial = '';
    this.screen = 'list';
    this.loadNotes(path);
  }

  /// 列表页向上退一层：先退父目录，栈空了才回书架。
  private backFromList(): void {
    if (this.listSpecial === '' && this.folderStack.length > 0) {
      const prev: string = this.folderStack.pop() as string;
      this.enterFolder(prev);
      return;
    }
    this.listSpecial = '';
    this.folderStack = [];
    this.screen = 'main';
    this.loadShelf();
  }

  /// 阅读页返回：回到来源屏，并按当前口径重取（补齐可能刚完成）。
  private leaveReader(): void {
    this.screen = this.readerFrom;
    this.refreshCurrentList();
    if (this.readerFrom === 'main') {
      this.loadShelf();
    }
    // 回到书架再收口上行：阅读页不该被 0.8 s 的阻塞同步卡一下
    this.syncPendingUplink();
  }

  /// 正文补齐后清单/体积都变了，列表页必须按当前口径重取；
  /// 否则列表会一直显示「未下载 · 0 B」，只有退出重进才更新。
  private refreshCurrentList(): void {
    if (this.screen !== 'list') {
      return;
    }
    if (this.listSpecial === 'cases') {
      this.openCases();
    } else {
      this.loadNotes(this.folderPath);
    }
  }

  private changeSort(mode: string): void {
    this.sortMode = mode;
    // 就地重排：数据已取回，客户端排序（UI 方案 S4 第 1 条）。
    const arr: NoteItem[] = this.notes.slice();
    if (mode === 'title') {
      arr.sort((a: NoteItem, b: NoteItem) => a.title.localeCompare(b.title));
    } else if (mode === 'size') {
      arr.sort((a: NoteItem, b: NoteItem) => b.package_size - a.package_size);
    } else {
      arr.sort((a: NoteItem, b: NoteItem) => b.data_modified.localeCompare(a.data_modified));
    }
    this.notes = arr;
  }

  // ---------------- V3.11 写路径（2026-12-02，A2 翻案）
  /// 只读闸门：设置「只读笔记」打开时，所有写入口（新建/编辑/病例向导/删除）一律拦截。
  /// 三处入口（openEditor / openCaseWizard / deleteNoteConfirm）都必须先过这一关，
  /// 拦下时给 toast 说明去哪里关——静默 return 会变成「点了没反应」。
  private ensureWritable(): boolean {
    if (this.readOnlyNotes) {
      this.toast('当前为只读模式 · 到设置「笔记库」关闭「只读笔记」后才能编辑');
      return false;
    }
    return true;
  }

  private openEditor(mode: string, guid: string, title: string, location: string): void {
    if (!this.ensureWritable()) {
      return;
    }
    const p: NoteEditorParams = { mode: mode, guid: guid, title: title, location: location };
    router.pushUrl({ url: 'pages/NoteEditor', params: p });
  }

  private openCaseWizard(guid: string): void {
    if (!this.ensureWritable()) {
      return;
    }
    const p: CaseParams = { guid: guid };
    router.pushUrl({ url: 'pages/CaseEditor', params: p });
  }

  /// 删除（进回收站，可恢复；上行由 obj_sync 裁决）
  private deleteNoteConfirm(guid: string, title: string): void {
    if (!this.ensureWritable()) {
      return;
    }
    AlertDialog.show({
      title: '删除笔记',
      message: `「${title}」将移入回收站。若云端没有别的设备改动，删除会随下次同步上行。`,
      primaryButton: {
        value: '取消',
        action: () => {},
      },
      secondaryButton: {
        value: '删除',
        fontColor: CLAY,
        action: () => {
          const args: Record<string, string> = { 'guid': guid };
          const r = this.call('delete_note', args);
          if (!r.ok) {
            this.fail(r);
            return;
          }
          AppStorage.setOrCreate('zhiluo_library_dirty', Date.now());
          this.statusText = '已删除「' + title + '」';
          // 若正在阅读的就是这篇，退出阅读页
          if (this.docGuid === guid && this.screen === 'reader') {
            this.leaveReader();
          }
          this.loadShelf();
          this.refreshCurrentList();
          this.triggerUplink();
        },
      },
    });
  }

  /// 写后上行（轻提示；obj_sync 为同步调用）
  private triggerUplink(): void {
    const r = this.call('obj_sync', emptyArgs());
    if (!r.ok) {
      this.statusText = '上行未完成：' + ErrorText.title(r.code) + '（下次同步会补）';
      return;
    }
    this.statusText = '已上行云端';
  }

  /// 病例向导保存的**上行收口**：编辑页只等本机落盘就返回，把 1.7–1.9 s 的
  /// `obj_sync` 挪到这里（真机实测：空载同步也要 1.18 s，大头是本机全库哈希扫描）。
  ///
  /// 标记留在 AppStorage（`zhiluo_pending_uplink`）：本页不在前台、正在同步、
  /// 或当前网络不允许下载时**不清标记**，下次回到书架再收口，绝不静默丢意图。
  private syncPendingUplink(): void {
    const pend = AppStorage.get<number>('zhiluo_pending_uplink');
    if (pend === undefined || pend <= 0) {
      return;
    }
    if (this.busy || !this.canDownload()) {
      this.statusText = '本地已保存 · 待同步（连 Wi-Fi 或点「同步」补上行）';
      return;
    }
    AppStorage.setOrCreate('zhiluo_pending_uplink', 0);
    this.busy = true;
    this.statusText = '本地已保存 · 正在同步到云端…';
    // 先让返回动画画完再跑同步（同步是阻塞调用，不能卡住这一帧）
    setTimeout(() => {
      const r = this.call('obj_sync', emptyArgs());
      this.busy = false;
      if (!r.ok) {
        this.statusText = '本地已保存 · 同步未完成：' + ErrorText.title(r.code) + '（下次同步会补）';
        return;
      }
      this.statusText = '已保存并同步到云端';
      this.loadShelf();
      // 病例列表/目录列表的「已下载」徽标要跟着刷新（否则同步完成后仍显示「未下载」）
      this.refreshCurrentList();
    }, 120);
  }

  private noteActions(n: NoteItem): void {
    AlertDialog.show({
      title: n.title,
      message: n.location,
      primaryButton: {
        value: '编辑正文',
        action: () => this.openEditor('edit', n.guid, n.title, n.location),
      },
      secondaryButton: {
        value: '更多操作',
        action: () => {
          AlertDialog.show({
            title: n.title,
            message: n.location,
            primaryButton: {
              value: n.location.indexOf('/针灸病例/') >= 0 ? '病例向导' : '转为病例',
              action: () => this.openCaseWizard(n.guid),
            },
            secondaryButton: {
              value: '删除',
              fontColor: CLAY,
              action: () => this.deleteNoteConfirm(n.guid, n.title),
            },
          });
        },
      },
    });
  }

  // ---------------- S5 阅读
  private openNote(guid: string, title: string): void {
    // 记住来源：从书架 / 列表 / 搜索进入，返回时回到那一屏。
    if (this.screen !== 'reader') {
      this.readerFrom = this.screen;
    }
    this.busy = true;
    this.docTitle = title;
    this.docGuid = guid;
    this.fetchHint = '';
    this.fetchRetryGuid = '';
    this.stopFetchPoll();
    const args: Record<string, string> = { 'guid': guid };
    const detail = this.call('note_detail', args);
    let needFetch: boolean = false;
    if (detail.ok) {
      const d: NoteDetailData = detail.data as NoteDetailData;
      this.docTitle = d.title.length > 0 ? d.title : title;
      // 清单文件表不齐（旧正文 / 缺随篇图片）⇒ 后台补齐，UI 绝不等待网络。
      needFetch = !d.downloaded;
    }
    const docArgs: Record<string, string> = { 'guid': guid, 'title': this.docTitle };
    const doc = this.call('note_document', docArgs);
    this.busy = false;
    if (!doc.ok) {
      // 第三态「未下载」：先给可见等待页，后台拉完再重载正文。
      this.renderDocument('<p>这一篇还没下载完成，正在补齐…</p>', guid, true);
      this.screen = 'reader';
      this.startBackgroundFetch(guid);
      return;
    }
    const d: DocumentData = doc.data as DocumentData;
    this.renderDocument(d.html, guid, true);
    this.screen = 'reader';
    if (needFetch) {
      this.startBackgroundFetch(guid);
    }
  }

  /// freshController=true 用于「新打开一篇」；false 用于后台补齐完成后就地重载
  /// （换 controller 会让已挂载的 Web 停在空白页）。
  private renderDocument(html: string, guid: string, freshController: boolean): void {
    console.info('[WIZ_UI] note_document html_len=' + html.length);
    const imgAt: number = html.toLowerCase().indexOf('<img');
    console.info('[WIZ_UI] img_tag=' + (imgAt >= 0 ? html.substring(imgAt, Math.min(imgAt + 220, html.length)) : 'NONE'));
    // P3：loadData 的 baseUrl 为空，index_files/ 相对地址无法解析；
    // 这里把包内附件内联成 data: URI（wizBlob -> core::api::blob -> zipserve::read_entry）。
    this.rawDocHtml = this.inlineAssets(html, guid);
    this.docHtml = this.decorateHtml(this.rawDocHtml);
    if (freshController) {
      // WebviewController 复用会让第二次打开空白，每次打开换新。
      this.webController = new webview.WebviewController();
    } else if (this.screen === 'reader') {
      this.reloadWeb();
    }
  }

  /// 后台补齐：新引擎只读通道，Rust 只点火立即返回，UI 轮询状态；失败给重试，绝不 ANR。
  private startBackgroundFetch(guid: string): void {
    this.stopFetchPoll();
    const fetchArgs: Record<string, string> = { 'guid': guid };
    const r: BridgeResult = this.call('obj_fetch_start', fetchArgs);
    if (!r.ok) {
      this.fetchHint = '无法开始补齐：' + ErrorText.title(r.code) + ' · ' + r.code;
      this.fetchRetryGuid = guid;
      return;
    }
    if (!(r.data as ObjFetchStatusData).running && (r.data as ObjFetchStatusData).total === 0) {
      this.fetchHint = '云端还没有这篇的正文';
      return;
    }
    this.fetchHint = '正在补齐笔记资源…';
    this.fetchRetryGuid = '';
    this.fetchSeq = guid + ':' + Date.now();
    this.fetchPollCount = 0;
    this.pollFetch(guid, this.fetchSeq);
  }

  private stopFetchPoll(): void {
    if (this.fetchTimer >= 0) {
      clearTimeout(this.fetchTimer);
      this.fetchTimer = -1;
    }
    this.fetchSeq = '';
  }

  private pollFetch(guid: string, seq: string): void {
    if (seq !== this.fetchSeq) {
      return;
    }
    this.fetchPollCount++;
    const r: BridgeResult = this.call('obj_fetch_status', emptyArgs());
    if (r.ok) {
      const st: ObjFetchStatusData = r.data as ObjFetchStatusData;
      if (!st.running && st.message.length > 0) {
        if (st.ok && this.docGuid === guid) {
          const docArgs: Record<string, string> = { 'guid': guid, 'title': this.docTitle };
          const doc: BridgeResult = this.call('note_document', docArgs);
          if (doc.ok) {
            this.renderDocument((doc.data as DocumentData).html, guid, false);
            this.fetchHint = '资源已补齐';
            // 正文落地后清单/索引都变了：书架的「未下载」标签与体积要立刻重算
            this.refreshObjFetchList();
            this.loadShelf();
            this.refreshCurrentList();
            this.mirrorNotes('');
            setTimeout(() => { if (this.fetchHint === '资源已补齐') { this.fetchHint = ''; } }, 2500);
          } else {
            this.fetchHint = '补齐完成，但正文仍读不出：' + doc.message;
            this.fetchRetryGuid = guid;
          }
        } else {
          this.fetchHint = '资源未补齐：' + st.message;
          this.fetchRetryGuid = guid;
        }
        return;
      }
    }
    if (this.fetchPollCount > 1000) {
      this.fetchHint = '补齐超时，可点重试再试一次';
      this.fetchRetryGuid = guid;
      return;
    }
    this.fetchTimer = setTimeout(() => { this.pollFetch(guid, seq); }, 400);
  }

  // ---------------- 新引擎按需补齐：先补大笔记
  /// 清单完全离线（读 state.json 的云端 size）；未下载的篇按 size 降序已在 Rust 排好。
  private refreshObjFetchList(): void {
    const r: BridgeResult = this.call('obj_fetch_list', emptyArgs());
    if (!r.ok) {
      return;
    }
    const d: ObjFetchListData = r.data as ObjFetchListData;
    this.objFetchPending = d.items.filter((i: ObjFetchItemData) => !i.downloaded);
  }

  private stopObjFetchPoll(): void {
    if (this.objFetchTimer >= 0) {
      clearTimeout(this.objFetchTimer);
      this.objFetchTimer = -1;
    }
    this.objFetchSeq = '';
  }

  private startBigFetch(fromSettings: boolean = false): void {
    if (fromSettings) {
      // 只认设置页这一次点击：书架/同步后的自动补齐不弹窗
      this.fetchFromSettings = true;
    }
    if (this.objFetchTimer >= 0) {
      this.objFetchHint = '正在补齐中，请稍候…';
      if (fromSettings) {
        this.alertResult('正在补齐', '上一轮补齐还没结束，进度见本页「按需补齐」。');
      }
      return;
    }
    if (!this.canDownload()) {
      this.objFetchHint = '等待 Wi-Fi · 可在设置里打开「使用流量下载」';
      if (fromSettings) {
        this.alertResult('未开始补齐', '当前不在 Wi-Fi 下，且「使用流量下载」是关闭的。');
        this.fetchFromSettings = false;
      }
      return;
    }
    const r: BridgeResult = this.call('obj_fetch_start', emptyArgs());
    if (!r.ok) {
      this.objFetchHint = '无法开始补齐：' + ErrorText.title(r.code) + ' · ' + r.code;
      if (fromSettings) {
        this.alertError('开始补齐', r);
        this.fetchFromSettings = false;
      }
      return;
    }
    const started: ObjFetchStatusData = r.data as ObjFetchStatusData;
    if (started.total === 0) {
      this.objFetchHint = '没有待补齐的笔记';
      this.refreshObjFetchList();
      if (fromSettings) {
        this.alertResult('无需补齐', '所有笔记的正文都已在本机，共 ' + this.libCount + ' 篇。');
        this.fetchFromSettings = false;
      }
      return;
    }
    this.objFetchHint = '正在补齐 0/' + started.total + ' · 先补最大的几篇';
    if (fromSettings) {
      this.toast('已开始补齐 ' + started.total + ' 篇，完成后会弹窗告知');
    }
    this.fetchBusy = true;
    this.objFetchPollCount = 0;
    this.objFetchSeq = 'batch:' + Date.now();
    this.pollObjFetch(this.objFetchSeq);
  }

  private pollObjFetch(seq: string): void {
    if (seq !== this.objFetchSeq) {
      return;
    }
    this.objFetchPollCount++;
    const r: BridgeResult = this.call('obj_fetch_status', emptyArgs());
    if (r.ok) {
      const st: ObjFetchStatusData = r.data as ObjFetchStatusData;
      this.objFetchHint = '正在补齐 ' + st.done + '/' + st.total + ' · 已收 ' + formatSize(st.bytes);
      if (!st.running && st.message.length > 0) {
        this.objFetchHint = st.ok ? st.message : ('补齐未完成：' + st.message);
        this.stopObjFetchPoll();
        this.objFetchPollCount = 0;
        this.fetchBusy = false;
        this.refreshObjFetchList();
        this.loadShelf();
        this.refreshCurrentList();
        this.mirrorNotes('');
        if (this.fetchFromSettings) {
          this.fetchFromSettings = false;
          this.alertResult(st.ok ? '补齐完成' : '补齐未完成',
            st.message + '\n\n待补齐剩余 ' + this.objFetchPending.length + ' 篇。');
        }
        return;
      }
    }
    // 大笔记可能要几分钟：每 500 ms 轮询，1000 次约 8 分钟上限。
    if (this.objFetchPollCount > 1000) {
      this.objFetchHint = '补齐超时，可再点一次继续（已补齐的不会重下）';
      this.stopObjFetchPoll();
      this.objFetchPollCount = 0;
      this.fetchBusy = false;
      if (this.fetchFromSettings) {
        this.fetchFromSettings = false;
        this.alertResult('补齐超时', '已下载的部分不会重下，再点一次「先补齐大笔记」可继续。');
      }
      return;
    }
    this.objFetchTimer = setTimeout(() => { this.pollObjFetch(seq); }, 500);
  }

  /// MD_CSS 写死在 core/md.rs（定稿 P1-1 头号风险）：ArkTS 侧注入覆盖样式，
  /// 不改 Rust，也不重载 Web —— 字号 / 主题只改 CSS 变量。
  private decorateHtml(raw: string): string {
    const bg: string = this.darkReader ? '#1B1C1A' : PAPER;
    const fg: string = this.darkReader ? '#E9E6DC' : TEXT_MAIN;
    const css: string = '<style>' +
      'html,body{background:' + bg + ' !important;color:' + fg + ' !important;' +
      'font-size:' + this.fontSize + 'px !important;line-height:1.85 !important;' +
      'padding:0 18px 120px 18px !important;}' +
      'h1,h2,h3{font-family:serif;color:' + INK + ';}' +
      'pre,code{white-space:pre !important;overflow-x:auto !important;}' +
      'img{max-width:100%;border-radius:12px;}' +
      'a{color:' + INK + ';}' +
      '</style>';
    let out: string = raw.indexOf('</head>') >= 0
      ? raw.replace('</head>', css + '</head>')
      : css + raw;
    // 正文自带标题时不再注入，避免阅读页出现两个大标题；
    // 没有标题（含空笔记）时保留 banner，保证有可见锚点。
    const lower: string = raw.toLowerCase();
    const hasHeading: boolean = lower.indexOf('<h1') >= 0 || lower.indexOf('<h2') >= 0 ||
      lower.indexOf('<h3') >= 0;
    if (!hasHeading) {
      const banner: string = '<h1 style="font-family:serif;font-size:23px;color:' + INK +
        ';margin:18px 0 12px 0;">' + this.docTitle + '</h1>';
      const bi: number = out.indexOf('<body');
      if (bi >= 0) {
        const gt: number = out.indexOf('>', bi);
        if (gt >= 0) {
          out = out.substring(0, gt + 1) + banner + out.substring(gt + 1);
        }
      }
    }
    return out;
  }

  /// 把 HTML 里所有 index_files/… 引用换成 data: URI，让包内附件离线可读。
  /// 不走 ArkWeb onInterceptRequest：loadData 的 baseUrl 为空，且该回调「放行走网络」
  /// 需要在 ArkTS 严格模式下返回 null，类型与真机行为都不稳；内联是确定性路径。
  private inlineAssets(html: string, guid: string): string {
    const marker: string = 'index_files/';
    let out: string = '';
    let pos: number = 0;
    let count: number = 0;
    while (count < 200) {
      const i: number = html.indexOf(marker, pos);
      if (i < 0) {
        out += html.substring(pos);
        break;
      }
      let j: number = i;
      while (j < html.length) {
        const c: string = html.charAt(j);
        if (c === '"' || c === "'" || c === '>' || c === ')' || c === ' ' ||
            c === '<' || c === '(' || c === ';') {
          break;
        }
        j++;
      }
      const rel: string = html.substring(i, j);
      const dataUrl: string = this.assetDataUrl(guid, rel);
      out += html.substring(pos, i);
      out += dataUrl.length > 0 ? dataUrl : rel;
      pos = j;
      count++;
    }
    if (count >= 200) {
      out += html.substring(pos);
    }
    console.info('[WIZ_UI] inline assets count=' + count + ' out_len=' + out.length);
    return out;
  }

  private assetDataUrl(guid: string, rel: string): string {
    try {
      const buf: ArrayBuffer = WizBridge.blob(guid, rel);
      console.info('[WIZ_UI] blob rel=' + rel + ' bytes=' + buf.byteLength);
      if (buf.byteLength === 0 || buf.byteLength > 4 * 1024 * 1024) {
        return '';
      }
      const b64: string = new util.Base64Helper().encodeToStringSync(new Uint8Array(buf));
      console.info('[WIZ_UI] b64 len=' + b64.length);
      return 'data:' + this.assetMime(rel) + ';base64,' + b64;
    } catch (e) {
      console.warn('[WIZ_UI] asset inline failed: ' + rel + ' err=' + JSON.stringify(e));
      return '';
    }
  }

  private assetMime(rel: string): string {
    const lower: string = rel.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.css')) return 'text/css';
    if (lower.endsWith('.js')) return 'text/javascript';
    return 'application/octet-stream';
  }

  private refreshReaderStyle(): void {
    if (this.rawDocHtml.length > 0) {
      // 只从原始正文重新注入：不能在已加工过的 docHtml 上叠加，否则会反复追加 CSS。
      this.docHtml = this.decorateHtml(this.rawDocHtml);
    }
  }

  /// 病例笔记按普通笔记读：只用现有 notes 接口筛出 针灸病例/ 下的篇目，
  /// 打开仍走 openNote → note_document，结构化 case.json 不参与展示。
  private openCases(): void {
    const args: Record<string, string> = { 'folder': '', 'sort': this.sortMode };
    const r: BridgeResult = this.call('notes', args);
    if (!r.ok) {
      this.statusText = r.message;
      return;
    }
    const all: NoteItem[] = (r.data as NotesData).notes;
    const cases: NoteItem[] = all.filter((n: NoteItem) => n.location.indexOf('/针灸病例/') >= 0);
    this.notes = cases;
    this.noteCount = cases.length;
    this.listSpecial = 'cases';
    // 病例页是跨目录的平铺视图，不再列子目录（否则同一篇会出现两次）
    this.subFolders = [];
    this.folderTotal = cases.length;
    this.folderPath = '针灸病例';
    // 病例是跨目录平铺视图，没有父目录可退：清栈，返回直接回书架
    this.folderStack = [];
    this.screen = 'list';
  }

  // ---------------- S6 搜索
  private onKeywordChange(v: string): void {
    this.keyword = v;
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
    }
    if (v.trim().length === 0) {
      this.hits = [];
      this.loadHistory();
      return;
    }
    this.searchTimer = setTimeout(() => {
      this.runSearch(v.trim());
    }, 250);
  }

  private runSearch(kw: string): void {
    const args: Record<string, string> = { 'kw': kw };
    const r = this.call('search', args);
    if (!r.ok) {
      this.hits = [];
      return;
    }
    const d: SearchData = r.data as SearchData;
    this.hits = d.notes;
    this.searchMs = d.elapsed_ms;
  }

  private loadHistory(): void {
    const r = this.call('get_search_history', emptyArgs());
    if (r.ok) {
      const d: Record<string, string[]> = r.data as Record<string, string[]>;
      const h: string[] | undefined = d['history'];
      this.history = h === undefined ? [] : h;
    }
  }

  private clearHistory(): void {
    this.call('clear_search_history', emptyArgs());
    this.history = [];
  }

  // ---------------- S7 设置
  private setWifiFull(on: boolean): void {
    this.wifiFull = on;
    const args: Record<string, string> = { 'downloadPolicy': on ? 'full' : 'on_demand' };
    const r = this.call('obj_config_set', args);
    if (!r.ok) {
      this.wifiFull = !on; // 落盘失败要回弹开关，否则界面显示的和配置不一致
      this.alertError('切换下行策略', r);
      return;
    }
    this.reloadSettings();
    this.toast(on ? '已改为下载全量笔记' : '已改为按需下载');
    // A3：打开即把待补齐队列一次跑完（大笔记在前）；不切回相位 B 全量，
    // 因为元数据同步已推进基线，那条路径会把空正文判成「本地脏」而跳过。
    if (on && this.canDownload()) {
      this.refreshObjFetchList();
      this.startBigFetch();
    } else if (on) {
      this.statusText = '已开启全量下载；请在 Wi-Fi 下点「同步」开始';
    } else {
      this.statusText = '已切回按需下载';
      this.refreshObjFetchList();
    }
  }

  /// `fromSettings` = 由设置页按钮触发 ⇒ 结束时弹窗给结论（TabBar 进设置页时
  /// 自动跑的那次只更新页内「完整性自检」一行，不弹窗）。
  private runCheck(fromSettings: boolean = false): void {
    if (this.checkBusy) {
      return;
    }
    this.checkBusy = true;
    const r = this.call('library_check', emptyArgs());
    this.checkBusy = false;
    if (r.ok) {
      this.checkData = r.data as CheckData;
      console.info('[WIZ_UI] check healthy=' + this.checkData.healthy +
        ' warnings=' + this.checkData.warning_count +
        ' first=' + (this.checkData.warnings.length > 0 ? this.checkData.warnings[0] : ''));
      this.statusText = this.checkData.healthy ? '本地完整性自检通过' : ('发现 ' + this.checkData.warning_count + ' 条提示');
      if (fromSettings) {
        if (this.checkData.healthy) {
          this.alertResult('自检通过',
            '笔记库未发现结构问题：清单、目录与笔记包一致，共 ' + this.libCount + ' 篇。');
        } else {
          const head: string[] = this.checkData.warnings.slice(0, 3);
          this.alertResult('自检发现 ' + this.checkData.warning_count + ' 条提示',
            '笔记仍可正常打开，以下是前几条：\n' + head.join('\n') +
            (this.checkData.warning_count > head.length ? '\n…' : '') +
            '\n\n提示不等于损坏：多为清单里登记了、目录里暂时找不到的条目，\n重新同步一次清单可自动修正。');
        }
      }
    } else {
      this.alertError('本地完整性自检', r);
    }
    this.probeBlobChannel();
  }

  /// P3 诊断：包内 note.md 一定存在，用它证明 wizBlob → core::api::blob →
  /// zipserve::read_entry 这条二进制链路在真机可用。只读、不触云端、不改自检结论。
  private probeBlobChannel(): void {
    let guid: string = this.docGuid;
    if (guid.length === 0) {
      const r = this.call('notes', emptyArgs());
      if (r.ok) {
        const d: NotesData = r.data as NotesData;
        if (d.notes.length > 0) {
          guid = d.notes[0].guid;
        }
      }
    }
    if (guid.length === 0) {
      console.info('[WIZ_UI] blob probe skipped: no local note');
      this.blobProbeText = '无本地笔记';
      return;
    }
    try {
      const buf: ArrayBuffer = WizBridge.blob(guid, 'note.md');
      console.info('[WIZ_UI] blob probe bytes=' + buf.byteLength);
      this.blobProbeText = buf.byteLength > 0 ? ('正常 · ' + buf.byteLength + ' B') : '空';
    } catch (e) {
      console.warn('[WIZ_UI] blob probe failed');
      this.blobProbeText = '异常';
    }
  }

  /// 同步日志只用于**排查异常**：sync.log 只在同步出错 / 云端有变更时才写一行，
  /// 正常设备永远是空的。2026-12-05 用户裁定：设置页不再放这个入口（点开只有「没有日志」）。
  /// 所有结果一律用弹窗给结论，不往设置页追加内容——追加了也常在屏幕外，看起来像「点了没反应」。
  private loadLogs(): void {
    if (this.logBusy) {
      return;
    }
    this.logBusy = true;
    const args: Record<string, string> = { 'n': '200' };
    const r = this.call('sync_log_tail', args);
    this.logBusy = false;
    if (!r.ok) {
      this.alertError('读取同步日志', r);
      return;
    }
    const d: LogData = r.data as LogData;
    const lines: string[] = d.lines === undefined ? [] : d.lines;
    this.logLines = lines;
    if (lines.length === 0) {
      const p: string = d.path !== undefined && d.path.length > 0 ? d.path : 'sync.log';
      this.alertResult('本机暂无同步日志',
        '这台设备还没有产生同步日志。\n\n日志文件：\n' + p + '\n\n' +
        '只有同步出错、或云端有变更时才写一行；一直没写过，说明至今没遇到需要记录的异常。日志只在本机，不上传云端。');
      return;
    }
    const tail: string[] = lines.slice(-12);
    this.alertResult('同步日志 · 共 ' + lines.length + ' 行（最近 ' + tail.length + ' 行）',
      tail.join('\n'));
  }

  // ---------------- 通用小组件
  @Builder
  SectionTitle(text: string) {
    Text(text)
      .fontSize(12)
      .fontColor(TEXT_SUB)
      .margin({ top: 18, bottom: 8 })
      .width('100%')
  }

  @Builder
  TabBar() {
    Row() {
      this.TabItem(0, '⌂', '书架')
      this.TabItem(1, '⌕', '搜索')
      this.TabItem(2, '↻', '同步')
      this.TabItem(3, '⚙', '设置')
    }
    .width('100%')
    .height(66)
    .backgroundColor(CARD)
    .border({ width: { top: 1 }, color: LINE })
  }

  @Builder
  TabItem(index: number, icon: string, label: string) {
    Column() {
      Text(icon)
        .fontSize(21)
        .fontColor(this.tab === index ? INK : TEXT_SUB)
      Text(label)
        .fontSize(11)
        .fontColor(this.tab === index ? INK : TEXT_SUB)
        .margin({ top: 2 })
    }
    .width('25%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.tab = index;
      this.screen = 'main';
      // 从底部 Tab 回主屏等于换根：目录下钻的祖先栈与病例视图都要作废
      this.listSpecial = '';
      this.folderStack = [];
      if (index === 1) {
        this.loadHistory();
      }
      if (index === 2) {
        this.manualSync();
      }
      if (index === 3) {
        this.runCheck();
      }
    })
  }

  // ---------------- S0 首次运行：选择外部笔记目录
  @Builder
  StorageView() {
    Column() {
      Text('知络').fontSize(30).fontFamily('serif').fontColor(INK).margin({ bottom: 4 })
      Text('选择笔记目录').fontSize(20).fontColor(TEXT_MAIN).margin({ top: 12, bottom: 12 })
      Text('笔记文件会同步显示在这个目录里，你可以在手机的文件管理器中直接看到它们。')
        .fontSize(13).fontColor(TEXT_SUB).width('100%').lineHeight(22)
      Text('建议选 Download 或 SD 卡里专门的文件夹；应用会在其中建立「针灸病例」等目录。')
        .fontSize(12).fontColor(TEXT_SUB).width('100%').lineHeight(20).margin({ top: 8 })
      if (this.storageHint.length > 0) {
        Text(this.storageHint).fontSize(12).fontColor(CLAY).width('100%')
          .padding(10).backgroundColor('#F6E3DC').borderRadius(10).margin({ top: 14 })
      }
      Button('选择笔记目录', { type: ButtonType.Capsule })
        .width('100%').backgroundColor(INK).fontColor('#FFFFFF')
        .margin({ top: 26 }).onClick(() => this.pickStorage())
      Text('跳过：笔记只保存在应用内部，文件管理器看不到')
        .fontSize(12).fontColor(INK).margin({ top: 18 })
        .onClick(() => { this.storageDir = new StorageDirInfo(); this.continueBoot(); })
      if (this.busy) {
        Text('正在等待系统目录选择…').fontSize(12).fontColor(TEXT_SUB).margin({ top: 12 })
      }
    }.width('100%').padding(24)
  }

  // ---------------- S1 连接云端
  @Builder
  OnboardingView() {
    Column() {
      Text('知络')
        .fontSize(30)
        .fontFamily('serif')
        .fontColor(INK)
        .margin({ bottom: 4 })
      Text('把你的笔记带到手机上')
        .fontSize(15)
        .fontColor(TEXT_SUB)
        .margin({ bottom: 20 })
      Text('V3.11 写路径版 · 密钥需 GetObject + ListBucket + Put/DeleteObject 权限')
        .fontSize(11.5)
        .fontColor(CLAY)
        .width('100%')
        .margin({ bottom: 14 })

      this.Field('endpoint', '服务地址', 'oss-cn-beijing.aliyuncs.com', this.endpoint, (v: string) => { this.endpoint = v; }, false)
      this.Field('bucket', '存储桶', 'zhiluo', this.bucket, (v: string) => { this.bucket = v; }, false)
      this.Field('region', '区域', 'us-east-1', this.region, (v: string) => { this.region = v; }, false)
      this.Field('user', '账号 ID', '与桌面端一致', this.objUser, (v: string) => { this.objUser = v; }, false)
      this.Field('lib', '库 ID', '桌面端的库 ID（uuid）', this.objLib, (v: string) => { this.objLib = v; }, false)
      this.Field('device', '设备 ID（自动生成）', this.objDevice, this.objDevice, (v: string) => { this.objDevice = v; }, false)
      this.Field('deviceName', '设备名', '鸿蒙阅读器', this.objDeviceName, (v: string) => { this.objDeviceName = v; }, false)
      this.Field('ak', '访问密钥 AK', '', this.accessKey, (v: string) => { this.accessKey = v; }, false)
      this.Field('sk', '密钥 SK（不写入配置）', '', this.secretKey, (v: string) => { this.secretKey = v; }, true)

      if (this.testText.length > 0) {
        Text(this.testText)
          .fontSize(12)
          .fontColor(this.testText.indexOf('成功') >= 0 ? INK : CLAY)
          .width('100%')
          .padding(10)
          .backgroundColor('#EFEAE0')
          .borderRadius(10)
          .margin({ top: 12 })
      }
      Row() {
        Button('测试并连接', { type: ButtonType.Capsule })
          .backgroundColor(INK)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .onClick(() => this.testConnection())
        Button('开始使用', { type: ButtonType.Capsule })
          .backgroundColor(this.testText.indexOf('成功') >= 0 ? INK : '#C9C4B8')
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .margin({ left: 10 })
          .onClick(() => this.startFirstSync())
      }
      .width('100%')
      .margin({ top: 18 })
      if (this.busy) {
        Text('正在连接…').fontSize(12).fontColor(TEXT_SUB).margin({ top: 10 })
      }
    }
    .width('100%')
    .padding(20)
  }

  /// 草稿优先：没动过的字段仍显示已保存的值。
  private draftOf(key: string, committed: string): string {
    const v: string | undefined = this.drafts.get(key);
    return v === undefined ? committed : v;
  }

  /// 失焦 / 回车时才回写。只在这里 setState，输入过程中不重建，光标不会跳、字符不会乱序。
  private commitDraft(key: string, apply: (v: string) => void): void {
    const v: string | undefined = this.drafts.get(key);
    if (v === undefined) {
      return;
    }
    this.drafts.delete(key);
    apply(v.trim());
  }

  /// 点按钮时输入框多半还没失焦（焦点在按钮上），先把全部草稿回写，
  /// 保证 configArgs() 拿到的是屏幕上看到的内容。
  /// 医师姓名：**preferences 显式读写**，不用 PersistentStorage。
  ///
  /// 踩过两次（真机）：
  /// ① 软键盘「完成」既不触发 onSubmit 也不触发 onBlur ⇒ 只靠失焦提交会把输入丢掉；
  /// ② `@StorageLink` 在页面构造阶段就把同名键建成默认空串，之后再 `persistProp` 不会用磁盘旧值
  ///    覆盖 AppStorage ⇒ 冷启动读回永远是空（`persistent_storage` 里明明存着值）。
  /// 改成 preferences.getSync 主动读 + putSync 主动写，写入时机和读取时机都由我们掌握。
  /// 本机设置（preferences `zhiluo_settings`）：医师姓名 / 正文字号 / 深色正文 / 使用流量。
  /// 为什么不用 PersistentStorage 见下；为什么字号不写 settings.json：桥只给了
  /// `settings_get`，没有写设置的入口，而这四项都是「本机阅读偏好」，不随库、不同步。
  private localPref: dataPreferences.Preferences | null = null;

  private async loadLocalPrefs(): Promise<void> {
    try {
      this.localPref = await dataPreferences.getPreferences(getContext(this), 'zhiluo_settings');
      const dn = this.localPref.getSync('doctor_name', '') as string;
      this.doctorName = dn;
      this.doctorDraft = dn;
      const fs = this.localPref.getSync('font_size', 0) as number;
      if (fs > 0) {
        this.fontSize = fs; // 本机偏好优先于 settings.json 的默认值
      }
      this.darkReader = this.localPref.getSync('dark_reader', false) as boolean;
      this.allowCellular = this.localPref.getSync('allow_cellular', false) as boolean;
      // 只读笔记开关：默认开。用户关闭后本机记住，不进云端配置（与 allow_cellular 同口径）
      this.readOnlyNotes = this.localPref.getSync('read_only_notes', true) as boolean;
      // 定时同步周期（分钟，0 = 关闭）：本机偏好，缺省 5（裁定①②）
      const iv = this.localPref.getSync('syncIntervalMin', 5) as number;
      this.syncIntervalMin = iv >= 0 ? iv : 5;
    } catch (e) {
      // 读不到就用默认值：不挡路，改一次就会写进去
    }
    // 偏好读完才知道周期 ⇒ 这里起定时器（aboutToAppear 里不能提前排，否则用默认 5 分钟覆盖用户设置）
    this.scheduleAutoSync();
  }

  /// 本机偏好写盘（putSync + flush，时机由我们掌握，不依赖 AppStorage 的隐式持久化）
  private putLocal(key: string, v: string | number | boolean): void {
    const p = this.localPref;
    if (p === null) {
      return;
    }
    p.putSync(key, v);
    p.flush().catch(() => {});
  }

  private saveDoctorPref(): void {
    const t = this.doctorDraft.trim();
    this.doctorDraft = t;
    this.doctorName = t; // @StorageLink ⇒ AppStorage，病例页直接读得到
    this.putLocal('doctor_name', t);
  }

  /// 保存出口：显式「保存」按钮、回车、失焦都走这里（三者幂等）。
  /// 真机上软键盘「完成」不一定触发 onSubmit/onBlur，所以按钮才是确定出口。
  private commitDoctor(): void {
    this.saveDoctorPref();
    this.doctorMsg = this.doctorName.length > 0
      ? '已保存 · 新建病例的「医师签名」将带入'
      : '已清空 · 新建病例签名留空';
    // 页内提示容易被滚动带过，再补一条 toast 确认「真的存了」
    this.toast(this.doctorName.length > 0 ? '已保存医师姓名：' + this.doctorName : '已清空医师姓名');
  }

  /// 正文字号：每档 1px，12–24 收敛（再大窄屏一行挤不出几个字）
  private changeFont(step: number): void {
    const next: number = Math.min(24, Math.max(12, this.fontSize + step));
    if (next === this.fontSize) {
      this.toast(step < 0 ? '已是最小字号 ' + this.fontSize + ' px' : '已是最大字号 ' + this.fontSize + ' px');
      return;
    }
    this.fontSize = next;
    this.putLocal('font_size', next);
    // 正文在阅读页才看得到，设置页必须自己给反馈，否则点了像没生效
    this.toast('正文字号 ' + next + ' px · 下次打开正文生效');
  }

  /// 设置页改云端配置（2026-12-05 用户裁定「应该可以修改云端的信息」）。
  /// 与引导页共用同一套字段和 `obj_config_set`；差别只有一条：改地址/桶/目录
  /// 等于换目标云端，必须先确认 —— 桌面端同场景会弹「以云存储内容为准」。
  private saveCloud(test: boolean): void {
    this.commitAllFields();
    if (this.endpoint.trim().length === 0 || this.bucket.trim().length === 0) {
      this.cloudMsg = '请填写服务地址与存储桶';
      return;
    }
    const o = this.settings.obj;
    const changed: boolean = this.endpoint.trim() !== o.endpoint ||
      this.bucket.trim() !== o.bucket ||
      this.objUser.trim() !== o.user ||
      this.objLib.trim() !== o.lib;
    if (changed) {
      this.getUIContext().showAlertDialog({
        title: '确认切换云端',
        message: '改动地址、桶或目录等于换一个目标位置：本机要重新与云端配对后才能双向同步；' +
          '若目标位置已有笔记，以云端内容为准。当前本机笔记不会被删除。',
        primaryButton: { value: '继续保存', action: () => { this.applyCloud(test); } },
        secondaryButton: { value: '取消', action: () => { this.cloudMsg = '已取消'; } },
      });
      return;
    }
    this.applyCloud(test);
  }

  private applyCloud(test: boolean): void {
    this.cloudMsg = '正在保存…';
    const cfg = this.call('obj_config_set', this.configArgs());
    this.reloadSettings();
    if (!cfg.ok) {
      // 换桶/换目录会改 credential_user ⇒ 后端要求重填 Secret Key（OBJ_NO_CREDENTIAL）
      this.cloudMsg = '保存失败：' + ErrorText.title(cfg.code) + ' · ' + cfg.code;
      this.alertError('保存云端配置', cfg);
      return;
    }
    this.secretKey = ''; // 不留在内存里
    this.syncCloudFields();
    if (!test) {
      this.cloudMsg = '已保存。点「同步 → 立即检查一次」按新配置校验。';
      this.toast('云端配置已保存');
      return;
    }
    const r = this.call('obj_probe', emptyArgs());
    if (!r.ok) {
      this.cloudMsg = '已保存，但连接失败：' + ErrorText.title(r.code) + ' · ' + r.code;
      this.alertError('连接新云端', r);
      return;
    }
    const p: ObjProbeData = r.data as ObjProbeData;
    if (p.action === 'reject') {
      this.cloudMsg = '目标位置不是本软件的数据：' + p.message;
    } else if (p.action === 'incremental') {
      this.cloudMsg = '连接成功 · 已配对，将按增量同步';
    } else if (p.action === 'pair_first' || p.action === 'pair_reset') {
      this.cloudMsg = '连接成功 · 新位置需要配对：点「同步 → 立即检查一次」';
    } else {
      this.cloudMsg = '连接成功 · 可同步';
    }
    this.toast(this.cloudMsg);
    // 结论同时弹窗：字段区滚出屏幕后，页内 cloudMsg 就看不到了
    this.alertResult(this.cloudMsg.indexOf('成功') >= 0 ? '云端配置已生效' : '云端配置已保存（需处理）',
      this.cloudMsg + '\n\n目标：' + this.endpoint.trim() + ' / ' + this.bucket.trim() +
      '\n目录：' + this.objUser.trim() + '/' + this.objLib.trim());
  }

  /// 保存成功后把表单与内存对齐（后端会归一 region / path-style / endpoint 尾斜杠）
  private syncCloudFields(): void {
    const o = this.settings.obj;
    this.endpoint = o.endpoint;
    this.bucket = o.bucket;
    this.region = o.region;
    this.accessKey = o.access_key_id;
    this.objUser = o.user;
    this.objLib = o.lib;
    this.drafts.clear();
  }

  private commitAllFields(): void {
    this.commitDraft('endpoint', (v: string) => { this.endpoint = v; });
    this.commitDraft('bucket', (v: string) => { this.bucket = v; });
    this.commitDraft('region', (v: string) => { this.region = v; });
    this.commitDraft('user', (v: string) => { this.objUser = v; });
    this.commitDraft('lib', (v: string) => { this.objLib = v; });
    this.commitDraft('device', (v: string) => { this.objDevice = v; });
    this.commitDraft('deviceName', (v: string) => { this.objDeviceName = v; });
    this.commitDraft('ak', (v: string) => { this.accessKey = v; });
    this.commitDraft('sk', (v: string) => { this.secretKey = v; });
  }

  @Builder
  Field(key: string, label: string, hint: string, value: string, apply: (v: string) => void, secret: boolean) {
    Column() {
      Text(label).fontSize(11.5).fontColor(TEXT_SUB).width('100%')
      TextInput({ placeholder: hint, text: this.draftOf(key, value) })
        .type(secret ? InputType.Password : InputType.Normal)
        .height(44)
        .borderRadius(12)
        .backgroundColor(CARD)
        .padding({ left: 12 })
        .onChange((v: string) => { this.drafts.set(key, v); })
        .onSubmit(() => this.commitDraft(key, apply))
        .onBlur(() => this.commitDraft(key, apply))
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  // ---------------- S2 首建进度
  @Builder
  BuildingView() {
    Column() {
      Text('正在建立笔记库')
        .fontSize(21)
        .fontFamily('serif')
        .fontColor(INK)
        .margin({ bottom: 8 })
      Text(this.buildText)
        .fontSize(13)
        .fontColor(TEXT_SUB)
      Progress({ value: 0, total: 100, type: ProgressType.Linear })
        .width('80%')
        .color(INK)
        .margin({ top: 30, bottom: 20 })
      Text('按需模式只同步清单，笔记在打开时才下载')
        .fontSize(12)
        .fontColor(INK)
        .padding(12)
        .backgroundColor('#EFEAE0')
        .borderRadius(10)
      Text('请保持应用在前台；切到后台可能被系统暂停。')
        .fontSize(11.5)
        .fontColor(CLAY)
        .margin({ top: 14 })
      Button('查看同步日志')
        .fontSize(12)
        .backgroundColor(Color.Transparent)
        .fontColor(INK)
        .onClick(() => this.loadLogs())
        .margin({ top: 20 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding(24)
  }

  // ---------------- S3 书架
  @Builder
  ShelfView() {
    Column() {
      Row() {
        Text('书架').fontSize(27).fontFamily('serif').fontColor(INK)
        Blank()
        Button('＋ 新建').fontSize(12).height(30).backgroundColor('#EFEAE0').fontColor(INK)
          .margin({ right: 10 })
          .onClick(() => {
            AlertDialog.show({
              title: '新建',
              message: '新建空白笔记，或从病例向导建一篇结构化病例（针灸病例/）。',
              primaryButton: {
                value: '空白笔记',
                action: () => this.openEditor('create', '', '', '/'),
              },
              secondaryButton: {
                value: '病例向导',
                action: () => this.openCaseWizard(''),
              },
            });
          })
        Text('↻').fontSize(20).fontColor(INK).onClick(() => this.manualSync())
      }.width('100%').margin({ bottom: 14 })

      Row() {
        Text('搜索 ' + this.libCount + ' 篇笔记').fontSize(13).fontColor(TEXT_SUB)
        Blank()
        Text('全文').fontSize(11).fontColor(INK)
      }
      .width('100%')
      .height(42)
      .padding({ left: 14, right: 14 })
      .backgroundColor(CARD)
      .borderRadius(21)
      .onClick(() => { this.tab = 1; this.loadHistory(); })
      .margin({ bottom: 12 })

      Row() {
        Text('● 可写 · ' + this.statusText).fontSize(11.5).fontColor(TEXT_SUB)
        Blank()
        Text('🔒').fontSize(12)
      }.width('100%').margin({ bottom: 16 })

      this.SectionTitle('病例笔记')
      Row() {
        Column() {
          Text('针灸病例').fontSize(14).fontColor(TEXT_MAIN)
          Text('按患者与诊次阅读 note.md 正文').fontSize(11).fontColor(TEXT_SUB).margin({ top: 3 })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('›').fontSize(18).fontColor(INK)
      }
      .width('100%').padding({ top: 12, bottom: 12 })
      .backgroundColor(CARD).borderRadius(12).margin({ bottom: 12 })
      .onClick(() => this.openCases())

      this.SectionTitle('目录')
      if (this.folders.length === 0) {
        Text(this.libCount > 0 ? '笔记都在根目录，见下方「最近更新」' : '还没有目录，先同步一次清单')
          .fontSize(12).fontColor(TEXT_SUB).width('100%').margin({ bottom: 14 })
      } else {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          ForEach(this.folders, (f: FolderItem) => {
            Column() {
              Text(f.name).fontSize(13).fontColor(TEXT_MAIN).maxLines(1)
              Text(f.total_count + ' 篇').fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 4 })
            }
            .width('47%')
            .height(58)
            .padding(10)
            .backgroundColor(CARD)
            .borderRadius(12)
            .margin({ bottom: 10 })
            .alignItems(HorizontalAlign.Start)
            .justifyContent(FlexAlign.Center)
            .onClick(() => this.openFolder(f.path))
          }, (f: FolderItem) => f.path + '|' + f.name + '|' + f.total_count)
        }.width('100%')
      }

      this.SectionTitle('最近更新')
      ForEach(this.shelfNotes.slice(0, 4), (n: NoteItem) => {
          NoteRowView({
            n: n,
            onOpen: (g: string, t: string) => this.openNote(g, t),
            onLong: (x: NoteItem) => this.noteActions(x),
          })
      }, (n: NoteItem) => n.guid + '|' + n.title + '|' + n.data_modified)
      Text('— 共 ' + this.libCount + ' 篇 —')
        .fontSize(11).fontColor(TEXT_SUB).margin({ top: 14 })
    }
    .width('100%')
    .padding(20)
  }

  @Builder
  NoteRow(n: NoteItem) {
    Row() {
      Column() {
        Text(n.title).fontSize(14).fontColor(TEXT_MAIN).maxLines(2).width('100%')
        Text(shortDate(n.data_modified) + ' · ' + n.location + ' · ' + formatSize(n.package_size))
          .fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 4 }).maxLines(1)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (n.location.indexOf('/针灸病例/') >= 0) {
        Text('病例').fontSize(10).fontColor(INK).margin({ left: 8 })
      }
      if (!n.downloaded) {
        Text('未下载').fontSize(10).fontColor(CLAY).margin({ left: 8 })
      }
      if (n.has_attachment) {
        Text('📎').fontSize(11).margin({ left: 4 })
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { bottom: 1 }, color: LINE })
    .onClick(() => this.openNote(n.guid, n.title))
    .gesture(LongPressGesture().onAction(() => this.noteActions(n)))
  }


  // ---------------- S4 笔记列表
  @Builder
  ListView() {
    Column() {
      Row() {
        Text('‹ 返回').fontSize(14).fontColor(INK).onClick(() => this.backFromList())
        Blank()
        Button('＋ 新建').fontSize(12).height(30).backgroundColor('#EFEAE0').fontColor(INK)
          .onClick(() => {
            AlertDialog.show({
              title: '新建',
              message: '新建空白笔记，或从病例向导建一篇结构化病例（针灸病例/）。',
              primaryButton: {
                value: '空白笔记',
                action: () => this.openEditor('create', '', '', this.folderPath),
              },
              secondaryButton: {
                value: '病例向导',
                action: () => this.openCaseWizard(''),
              },
            });
          })
      }.width('100%').margin({ bottom: 14 })
      Text(this.folderName(this.folderPath))
        .fontSize(26).fontFamily('serif').fontColor(INK).width('100%')
      Text(this.listCountText()).fontSize(11.5).fontColor(TEXT_SUB).width('100%').margin({ bottom: 12 })
      Row() {
        this.SortChip('modified', '最近修改')
        this.SortChip('title', '标题')
        this.SortChip('size', '体积')
      }.width('100%').margin({ bottom: 8 })
      if (this.subFolders.length > 0) {
        this.SectionTitle('子目录')
        ForEach(this.subFolders, (f: FolderItem) => {
          Row() {
            Column() {
              Text(f.name).fontSize(14).fontColor(TEXT_MAIN).maxLines(1)
              Text(f.total_count + ' 篇').fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 3 })
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Text('›').fontSize(16).fontColor(INK)
          }
          .width('100%')
          .padding({ top: 10, bottom: 10 })
          .border({ width: { bottom: 1 }, color: LINE })
          .onClick(() => this.openFolder(f.path))
        }, (f: FolderItem) => f.path + '|' + f.name + '|' + f.total_count)
        if (this.notes.length > 0) {
          this.SectionTitle('本目录笔记')
        }
      }
      if (this.notes.length === 0) {
        Text(this.subFolders.length > 0 ? '这个目录没有直接笔记，从上面的子目录进入' : '这个目录没有笔记')
          .fontSize(13).fontColor(TEXT_SUB).margin({ top: 20 })
      } else {
        ForEach(this.notes, (n: NoteItem) => {
            NoteRowView({
            n: n,
            onOpen: (g: string, t: string) => this.openNote(g, t),
            onLong: (x: NoteItem) => this.noteActions(x),
          })
        // key 必须含**会随同步变化的展示字段**（标题/时间/大小）：只给 guid 时，
        // ArkTS 认为 key 未变 ⇒ 行不重渲染。真机实测（2026-12-05）：另一端改名后
        // 定时同步已把新标题落库，书架却要切一次 tab 才显示新名字。
        }, (n: NoteItem) => n.guid + '|' + n.title + '|' + n.data_modified)
      }
    }
    .width('100%')
    .padding(20)
  }

  @Builder
  SortChip(mode: string, label: string) {
    Text(label)
      .fontSize(11.5)
      .fontColor(this.sortMode === mode ? '#FFFFFF' : INK)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .backgroundColor(this.sortMode === mode ? INK : '#EFEAE0')
      .borderRadius(14)
      .margin({ right: 8 })
      .onClick(() => this.changeSort(mode))
  }

  // ---------------- S5 阅读
  @Builder
  ReaderView() {
    Column() {
      Row() {
        Text('‹ 返回').fontSize(14).fontColor(INK).onClick(() => this.leaveReader())
        Blank()
        Text(this.docTitle).fontSize(12).fontColor(TEXT_SUB).maxLines(1)
      }.width('100%').height(44).padding({ left: 16, right: 16 })
      if (this.fetchHint.length > 0) {
        Row() {
          Text(this.fetchHint).fontSize(12).fontColor(TEXT_MAIN).layoutWeight(1)
          if (this.fetchRetryGuid.length > 0) {
            Button('重试').fontSize(11).height(28).backgroundColor('#EFEAE0').fontColor(INK)
              .onClick(() => { this.startBackgroundFetch(this.fetchRetryGuid); })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 12, top: 8, bottom: 8 })
        .backgroundColor(this.fetchHint.indexOf('未补齐') >= 0 || this.fetchHint.indexOf('超时') >= 0 ||
          this.fetchHint.indexOf('无法开始') >= 0 ? '#F6E3DC' : '#E8EFEA')
      }
      if (this.docHtml.length > 0) {
        Web({ src: '', controller: this.webController })
          .width('100%')
          .layoutWeight(1)
          .backgroundColor(this.darkReader ? '#1B1C1A' : PAPER)
          .onControllerAttached(() => {
            console.info('[WIZ_UI] web controller attached, loadData len=' + this.docHtml.length);
            this.webController.loadData(this.docHtml, 'text/html', 'UTF-8', ' ', ' ');
          })
      } else {
        Text('正文为空').fontSize(13).fontColor(TEXT_SUB)
      }
      Row() {
        Button('A−').fontSize(12).backgroundColor(Color.Transparent).fontColor(INK)
          .onClick(() => { this.fontSize = Math.max(14, this.fontSize - 0.5); this.refreshReaderStyle(); this.reloadWeb(); })
        Button('A+').fontSize(12).backgroundColor(Color.Transparent).fontColor(INK)
          .onClick(() => { this.fontSize = Math.min(24, this.fontSize + 0.5); this.refreshReaderStyle(); this.reloadWeb(); })
        Button(this.darkReader ? '浅色' : '深色').fontSize(12).backgroundColor(Color.Transparent).fontColor(INK)
          .onClick(() => { this.darkReader = !this.darkReader; this.refreshReaderStyle(); this.reloadWeb(); })
        Blank()
        Button('编辑').fontSize(12).height(32).backgroundColor('#EFEAE0').fontColor(INK)
          .onClick(() => this.openEditor('edit', this.docGuid, this.docTitle, ''))
        Button('病例向导')
          .fontSize(12).height(32).backgroundColor('#EFEAE0').fontColor(INK).margin({ left: 6 })
          .onClick(() => this.openCaseWizard(this.docGuid))
      }
      .width('100%')
      .height(52)
      .padding({ left: 12, right: 16 })
      .backgroundColor(CARD)
      .border({ width: { top: 1 }, color: LINE })
    }
    .width('100%')
    .height('100%')
  }

  private reloadWeb(): void {
    if (this.docHtml.length > 0) {
      this.webController.loadData(this.docHtml, 'text/html', 'UTF-8', ' ', ' ');
    }
  }

  // ---------------- S6 搜索
  @Builder
  SearchView() {
    Column() {
      Row() {
        TextInput({ placeholder: '搜索笔记标题与正文', text: this.keyword })
          .height(42)
          .layoutWeight(1)
          .borderRadius(21)
          .backgroundColor(CARD)
          .padding({ left: 14 })
          .onChange((v: string) => this.onKeywordChange(v))
        Text('取消').fontSize(13).fontColor(INK).margin({ left: 12 })
          .onClick(() => this.onKeywordChange(''))
      }.width('100%').margin({ bottom: 14 })

      if (this.keyword.trim().length === 0) {
        this.SectionTitle('最近搜索')
        if (this.history.length === 0) {
          Text('还没有搜索记录').fontSize(12).fontColor(TEXT_SUB).width('100%')
        } else {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.history, (h: string) => {
              Text(h).fontSize(12).fontColor(INK)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor('#EFEAE0').borderRadius(14).margin({ right: 8, bottom: 8 })
                .onClick(() => { this.keyword = h; this.runSearch(h); })
            }, (h: string) => h)
          }.width('100%')
        }
        Text('搜索完全离线 · 不上传任何关键词')
          .fontSize(11.5).fontColor(TEXT_SUB).width('100%').margin({ top: 16 })
      } else {
        Text(this.hits.length + ' 条结果 · ' + this.searchMs + ' ms')
          .fontSize(11.5).fontColor(TEXT_SUB).width('100%').margin({ bottom: 8 })
        if (this.hits.length === 0) {
          Text('没有匹配「' + this.keyword + '」的笔记').fontSize(13).fontColor(TEXT_SUB).margin({ top: 30 })
          Text('试试更短的关键词，或从目录进入').fontSize(11.5).fontColor(TEXT_SUB).margin({ top: 6 })
        } else {
          ForEach(this.hits, (h: SearchHit) => {
            Column() {
              Text(h.title).fontSize(14).fontColor(TEXT_MAIN).width('100%').maxLines(1)
              Text(h.snippet).fontSize(12).fontColor(TEXT_SUB).width('100%').maxLines(2).margin({ top: 4 })
              Text(h.location + ' · ' + shortDate(h.data_modified))
                .fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 4 })
            }
            .width('100%')
            .padding({ top: 10, bottom: 10 })
            .border({ width: { bottom: 1 }, color: LINE })
            .onClick(() => this.openNote(h.guid, h.title))
          }, (h: SearchHit) => h.guid)
        }
      }
    }
    .width('100%')
    .padding(20)
  }

  // ---------------- S7 设置
  @Builder
  SettingsView() {
    Column() {
      Text('设置').fontSize(27).fontFamily('serif').fontColor(INK).width('100%').margin({ bottom: 12 })
      Text('双向同步 · 本机编辑经对象存储引擎上行（与桌面同一判定表）')
        .fontSize(12).fontColor(INK).width('100%').padding(12)
        .backgroundColor('#EAF1ED').borderRadius(10).margin({ bottom: 8 })

      this.SectionTitle('云端')
      // 直接读表单状态：settings 是冷启动快照，配置落盘后不重读会一直显示「未配置」
      KvRow({ label: '连接', value: this.bucket.length > 0 ? this.bucket : '未配置' })
      KvRow({ label: '地址', value: this.endpoint.length > 0 ? this.endpoint : '—' })
      KvRow({
        label: '云端目录',
        value: this.objUser.length > 0 && this.objLib.length > 0
          ? this.objUser + '/' + this.objLib : '未配置',
      })
      this.CloudToggleRow()
      if (this.cloudEditing) {
        this.CloudEditor()
      }

      this.SectionTitle('笔记库')
      // 只读笔记开关（与「使用流量下载」同一 ToggleRow 构件）：开=仅查看，关=可读写。
      // 写入口闸门见 ensureWritable（openEditor / openCaseWizard / deleteNoteConfirm）。
      this.ToggleRow('只读笔记', '打开时只能查看笔记；关闭后才能新建、编辑、删改。默认开。',
        this.readOnlyNotes,
        (v: boolean) => {
          this.readOnlyNotes = v;
          this.putLocal('read_only_notes', v);
          this.toast(v ? '已开启只读 · 仅可查看笔记' : '已关闭只读 · 可以编辑笔记');
        })
      KvRow({
        label: '外部目录',
        value: this.storageDir === null ? '未选择' :
          (this.storageDir.name.length > 0 ? this.storageDir.name : this.storageDir.path),
      })
      KvRow({ label: '文件同步', value: this.mirrorStatus })
      if (this.mirrorNeedReselect) {
        Text('笔记目录已不可写（被删除或授权被收回），请重新选择')
          .fontSize(11.5).fontColor(CLAY).width('100%')
          .padding(10).backgroundColor('#F6E3DC').borderRadius(10).margin({ top: 8 })
        ActionButton({
          label: '重新选择笔记目录（必须处理）',
          onTap: () => { this.changeStorage(); },
        })
      } else {
        ActionButton({
          label: '重新选择笔记目录',
          onTap: () => { this.changeStorage(); },
        })
      }
      ActionButton({
        label: '立即同步文件到笔记目录',
        busy: this.mirrorBusy,
        hint: '把应用内笔记复制到手机文件管理器里能看到的外部目录；完成后弹窗给份数与失败数',
        onTap: () => { this.mirrorNow(); },
      })
      KvRow({ label: '本地篇数', value: this.libCount + ' 篇' })
      KvRow({
        label: '完整性自检',
        value: this.checkBusy ? '执行中…' :
          (this.checkData.healthy ? '通过' : ('发现 ' + this.checkData.warning_count + ' 条提示')),
      })
      if (!this.checkData.healthy && this.checkData.warnings.length > 0) {
        Text(this.checkData.warnings[0]).fontSize(11).fontColor(CLAY).width('100%')
          .margin({ top: 4, bottom: 6 })
      }
      KvRow({ label: '包内附件通道', value: this.blobProbeText })
      ActionButton({
        label: '本地完整性自检',
        busy: this.checkBusy,
        hint: '只读检查清单、目录与笔记包是否一致；有问题弹窗列出前几条',
        onTap: () => { this.runCheck(true); },
      })
      // 设置页不放「查看同步日志」入口：sync.log 只在同步出错/有变更时才写，
      // 绝大多数设备永远是空的，点开只能得到「没有日志」——2026-12-05 用户裁定删掉此项。
      // 诊断入口只在异常页保留（那时日志才可能有内容）。
      ActionButton({
        label: '重新同步清单（双向）',
        busy: this.busy,
        hint: '下行云端改动、上行本机编辑；结束后弹窗给篇数与文件副本结论',
        onTap: () => { this.manualSync(true); },
      })
      // 定时同步周期（裁定②）：改完立即重排计时器，无需重启/返回书架
      SyncIntervalRow({
        minutes: this.syncIntervalMin,
        onPick: (min: number) => { this.setSyncInterval(min); },
      })
      // 心跳自证（只读）：没有这行，计时链静默死掉时界面看不出任何异常
      KvRow({
        label: '上次自动同步',
        value: this.syncIntervalMin === 0 ? '已关闭' : this.autoTickText,
      })

      this.SectionTitle('下行策略')
      this.ToggleRow('Wi-Fi 环境下载全量笔记', '默认关。首次只下清单，正文按需补齐。', this.wifiFull,
        (v: boolean) => this.setWifiFull(v))
      this.ToggleRow('使用流量下载', '关闭时仅建议在 Wi-Fi 下同步。', this.allowCellular,
        (v: boolean) => {
          this.allowCellular = v;
          this.putLocal('allow_cellular', v);
          this.toast(v ? '已允许用流量下载笔记' : '已限制为仅 Wi-Fi 下载');
        })

      this.SectionTitle('按需补齐')
      KvRow({ label: '待补齐', value: this.objFetchPending.length + ' 篇' })
      ForEach(this.objFetchPending.slice(0, 3), (i: ObjFetchItemData) => {
        Text(i.title + ' · ' + formatSize(i.size)).fontSize(11).fontColor(TEXT_SUB)
          .width('100%').padding({ top: 2 })
      })
      ActionButton({
        label: '先补齐大笔记（按大小降序）',
        busy: this.fetchBusy,
        hint: '一次补完待补齐队列；完成后弹窗给结论（已下载的不会重下）',
        onTap: () => { this.startBigFetch(true); },
      })
      if (this.objFetchHint.length > 0) {
        Text(this.objFetchHint).fontSize(11).fontColor(CLAY).width('100%').padding({ top: 4 })
      }

      this.SectionTitle('病例')
      Column() {
        Text('医师姓名').fontSize(13).fontColor(TEXT_MAIN).width('100%')
        Row() {
          TextInput({ placeholder: '如：李某某', text: this.doctorDraft })
            .layoutWeight(1)
            .height(44)
            .borderRadius(12)
            .backgroundColor(CARD)
            .padding({ left: 12 })
            // 只更新草稿：真机上软键盘「完成」不一定触发 onSubmit/onBlur，
            // 所以确定的保存出口是按钮（回车/失焦也提交，三者幂等）。
            .onChange((v: string) => { this.doctorDraft = v; })
            .onSubmit(() => this.commitDoctor())
            .onBlur(() => this.commitDoctor())
          Button('保存')
            .height(44).width(72).margin({ left: 10 })
            .backgroundColor(INK).fontColor('#FFFFFF').fontSize(13)
            .onClick(() => this.commitDoctor())
        }
        .width('100%').margin({ top: 6 })
        if (this.doctorMsg.length > 0) {
          Text(this.doctorMsg).fontSize(10.5).fontColor(CLAY).width('100%').margin({ top: 6 })
        }
        Text('病例「医师签名」的默认值：新建病例自动带入；已有签名不覆盖（仅本机，不同步云端）')
          .fontSize(10.5).fontColor(TEXT_SUB).width('100%').margin({ top: 6 })
      }
      .width('100%').padding({ top: 6, bottom: 10 })

      this.SectionTitle('阅读')
      Row() {
        Text('正文字号').fontSize(13).fontColor(TEXT_MAIN)
        Blank()
        // 纯文字 A-/A+ 看不出是按钮（2026-12-05 用户要求可操作项一律做成按钮）。
        // 宽度给足 64vp + 左右零内边距，否则胶囊按钮会把「A-」裁成「…」（真机实测）。
        Button('A-', { type: ButtonType.Normal })
          .width(64).height(34).borderRadius(10)
          .padding({ left: 0, right: 0 })
          .backgroundColor('#EFEAE0').fontColor(INK).fontSize(13)
          .enabled(this.fontSize > 12)
          .opacity(this.fontSize > 12 ? 1 : 0.45)
          .onClick(() => this.changeFont(-1))
        Text(this.fontSize + ' px').fontSize(11.5).fontColor(TEXT_SUB)
          .width(52).textAlign(TextAlign.Center)
        Button('A+', { type: ButtonType.Normal })
          .width(64).height(34).borderRadius(10)
          .padding({ left: 0, right: 0 })
          .backgroundColor('#EFEAE0').fontColor(INK).fontSize(13)
          .enabled(this.fontSize < 24)
          .opacity(this.fontSize < 24 ? 1 : 0.45)
          .onClick(() => this.changeFont(1))
      }
      .width('100%').padding({ top: 10, bottom: 10 })
      .border({ width: { bottom: 1 }, color: LINE })
      this.ToggleRow('深色正文', '只改样式、不重载正文；下次打开正文生效。', this.darkReader,
        (v: boolean) => {
          this.darkReader = v;
          this.putLocal('dark_reader', v);
          this.toast(v ? '已开启深色正文' : '已关闭深色正文');
        })

      this.SectionTitle('关于')
      this.InfoRow('版本', '0.2.0 · V3.11 写路径 · HarmonyOS NEXT')
      this.InfoRow('清单元数据', 'manifest v7 · writer')
    }
    .width('100%')
    .padding(20)
  }

  /// 展开/收起云端配置。**不能**用 `this.ActionRow(label, ...)`：@Builder 按值传参，
  /// 状态变化不会重算 label（真机实测展开后仍显示「修改云端配置」），必须在这里直读状态。
  @Builder
  CloudToggleRow() {
    Column() {
      Button(this.cloudEditing ? '收起云端配置' : '修改云端配置', { type: ButtonType.Normal })
        .width('100%')
        .height(42)
        .borderRadius(12)
        .backgroundColor('#EFEAE0')
        .fontColor(INK)
        .fontSize(13.5)
        .onClick(() => {
          this.cloudEditing = !this.cloudEditing;
          this.cloudMsg = '';
          this.toast(this.cloudEditing ? '展开云端配置，改完记得点保存' : '已收起云端配置');
        })
      Text('可改服务地址 / 桶 / 目录 / 密钥；改完点「保存」或「保存并测试连接」')
        .fontSize(10.5).fontColor(TEXT_SUB).width('100%').margin({ top: 4 })
    }
    .width('100%')
    .margin({ top: 10, bottom: 4 })
  }

  /// 云端配置编辑区（设置页展开）：字段与 S1 引导页同口径。密钥只经
  /// `obj_config_set` 进系统凭据库，配置落盘后立刻从内存清空。
  @Builder
  CloudEditor() {
    Column() {
      Text('改动地址 / 桶 / 目录等于换一个目标云端：本机要重新配对；目标位置已有笔记时以云端为准。')
        .fontSize(10.5).fontColor(TEXT_SUB).width('100%').lineHeight(16).margin({ bottom: 10 })
      this.Field('endpoint', '服务地址', 'oss-cn-beijing.aliyuncs.com', this.endpoint,
        (v: string) => { this.endpoint = v; }, false)
      this.Field('bucket', '存储桶', 'zhiluo', this.bucket,
        (v: string) => { this.bucket = v; }, false)
      this.Field('user', '云端用户（目录第一段）', 'user', this.objUser,
        (v: string) => { this.objUser = v; }, false)
      this.Field('lib', '库名（目录第二段）', 'library', this.objLib,
        (v: string) => { this.objLib = v; }, false)
      this.Field('ak', 'AccessKey ID', '', this.accessKey,
        (v: string) => { this.accessKey = v; }, false)
      this.Field('sk', 'Secret Key（留空 = 不改）', '', this.secretKey,
        (v: string) => { this.secretKey = v; }, true)
      this.Field('region', '区域（留空 = 自动判断）', 'oss-cn-beijing', this.region,
        (v: string) => { this.region = v; }, false)
      Row() {
        Button('保存')
          .layoutWeight(1).height(42)
          .backgroundColor('#EFEAE0').fontColor(INK)
          .onClick(() => this.saveCloud(false))
        Button('保存并测试连接')
          .layoutWeight(1).height(42).margin({ left: 10 })
          .backgroundColor(INK).fontColor('#FFFFFF')
          .onClick(() => this.saveCloud(true))
      }
      .width('100%').margin({ top: 10 })
      if (this.cloudMsg.length > 0) {
        Text(this.cloudMsg).fontSize(11).fontColor(CLAY).width('100%').margin({ top: 8 })
      }
      Text('换桶或换目录会改凭据归属，必须重填一次 Secret Key。')
        .fontSize(10).fontColor(TEXT_SUB).width('100%').margin({ top: 8 })
    }
    .width('100%').padding({ top: 2, bottom: 12 })
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row() {
      Text(label).fontSize(13).fontColor(TEXT_MAIN)
      Blank()
      Text(value).fontSize(11.5).fontColor(TEXT_SUB).maxLines(1)
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { bottom: 1 }, color: LINE })
  }

  /// 注意：设置页的动作项一律用 `ActionButton`（@Component），**不要**再新增
  /// 「可点击文字行」——文字行看不出能点，也没有执行中/完成反馈（2026-12-05 用户要求）。
  @Builder
  ToggleRow(label: string, hint: string, value: boolean, action: (v: boolean) => void) {
    Column() {
      Row() {
        Column() {
          Text(label).fontSize(13).fontColor(TEXT_MAIN)
          Text(hint).fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 3 })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: value })
          .selectedColor(INK)
          .onChange((v: boolean) => action(v))
      }.width('100%')
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { bottom: 1 }, color: LINE })
  }

  // ---------------- S8 异常恢复（固定三段：中文结论 → 原始错误码 → 三条出路）
  @Builder
  ErrorView() {
    Column() {
      Text('☁').fontSize(64).fontColor(CLAY).margin({ bottom: 16 })
      Text(ErrorText.title(this.errCode))
        .fontSize(19.5).fontColor(TEXT_MAIN).margin({ bottom: 10 })
      Text(this.errCode)
        .fontSize(10.5).fontColor(CLAY)
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .backgroundColor('#F3E7E2').borderRadius(13)
        .copyOption(CopyOptions.LocalDevice)
      Text(ErrorText.hint(this.errCode))
        .fontSize(13).fontColor(TEXT_SUB).width('100%')
        .margin({ top: 16, bottom: 6 })
      Text(this.errMessage)
        .fontSize(11).fontColor(TEXT_SUB).width('100%')
        .copyOption(CopyOptions.LocalDevice)

      Button('重试', { type: ButtonType.Capsule })
        .width('100%').backgroundColor(INK).fontColor('#FFFFFF')
        .margin({ top: 24 })
        .onClick(() => { this.screen = 'onboarding'; })
      Button('重新同步清单', { type: ButtonType.Capsule })
        .width('100%').backgroundColor('#EFEAE0').fontColor(INK)
        .margin({ top: 10 })
        .onClick(() => { this.screen = 'main'; this.manualSync(); })
      // 原来是一行可点文字：既不像按钮，点了也只往下追加几行（可能还在屏幕外）。
      // 现在走按钮 + 弹窗，日志为空也会明确说「本机没有日志」。
      Button('查看同步日志', { type: ButtonType.Normal })
        .width('100%').height(40).borderRadius(12)
        .backgroundColor('#F3E7E2').fontColor(INK).fontSize(13)
        .margin({ top: 16 })
        .enabled(!this.logBusy)
        .opacity(this.logBusy ? 0.6 : 1)
        .onClick(() => { this.loadLogs(); })
      Text('补下不会影响已读笔记，也不会改动云端任何对象')
        .fontSize(10.5).fontColor(TEXT_SUB).margin({ top: 24 })
      if (this.logLines.length > 0) {
        ForEach(this.logLines.slice(-8), (l: string) => {
          Text(l).fontSize(10).fontColor(TEXT_SUB).width('100%')
        }, (l: string, i: number) => 'err' + i.toString())
      }
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
  }

  // ---------------- 主框架
  build() {
    Column() {
      if (this.screen === 'boot') {
        Text('知络').fontSize(28).fontFamily('serif').fontColor(INK)
        Text('正在准备…').fontSize(12).fontColor(TEXT_SUB).margin({ top: 8 })
      } else if (this.screen === 'storage') {
        Scroll() { this.StorageView() }.width('100%').layoutWeight(1)
      } else if (this.screen === 'onboarding') {
        Scroll() { this.OnboardingView() }.width('100%').layoutWeight(1)
      } else if (this.screen === 'building') {
        this.BuildingView()
      } else if (this.screen === 'list') {
        Scroll() { this.ListView() }.width('100%').layoutWeight(1)
        this.TabBar()
      } else if (this.screen === 'reader') {
        this.ReaderView()
      } else if (this.screen === 'error') {
        Scroll() { this.ErrorView() }.width('100%').layoutWeight(1)
      } else {
        Scroll(this.mainScroller) {
          if (this.tab === 0) {
            this.ShelfView()
          } else if (this.tab === 1) {
            this.SearchView()
          } else if (this.tab === 2) {
            Column() {
              Text('同步').fontSize(27).fontFamily('serif').fontColor(INK).width('100%')
              Text(this.statusText).fontSize(13).fontColor(TEXT_SUB).width('100%').margin({ top: 14 })
              Text('双向同步：下行云端改动，上行本机编辑（对象存储引擎，与桌面同一判定表）。')
                .fontSize(12).fontColor(INK).width('100%').margin({ top: 14 })
              Button('立即检查一次', { type: ButtonType.Capsule })
                .width('100%').backgroundColor(INK).fontColor('#FFFFFF').margin({ top: 20 })
                .onClick(() => this.manualSync())
              if (this.busy) {
                Text('正在同步…').fontSize(12).fontColor(TEXT_SUB).margin({ top: 12 })
              }
            }.width('100%').padding(20)
          } else {
            this.SettingsView()
          }
        }.width('100%').layoutWeight(1)
        this.TabBar()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
    // 侧滑返回：用触摸事件判（Scroll / Web 会吃掉手势竞技场，触摸事件仍会冒泡到这里）
    .onTouch((e: TouchEvent) => this.onRootTouch(e))
  }
}
