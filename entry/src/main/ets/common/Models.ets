// 数据模型 + 设计令牌 + 错误码中文文案表（P0-4，≥12 条）。
// 所有 class 字段都带默认值：ArkTS 严格模式要求对象有明确类型上下文。

export const PAPER: string = '#FAF8F3';
export const INK: string = '#1F5F53';
export const CLAY: string = '#A9503A';
export const TEXT_MAIN: string = '#2A2A26';
export const TEXT_SUB: string = '#8A887F';
export const LINE: string = '#E8E3D8';
export const CARD: string = '#FFFFFF';

export class SyncData {
  enabled: boolean = false;
  role: string = 'reader';
  initialized: boolean = false;
  endpoint: string = '';
  bucket: string = '';
  prefix: string = '';
  region: string = 'us-east-1';
  path_style: boolean = true;
  access_key_id: string = '';
  credential_user: string = '';
  download_policy: string = 'on_demand';
  auto_check_on_start: boolean = false;
}

/// 新对象存储引擎配置（与桌面端 ObjSyncSettings 同字段；reader 端只下行）
export class ObjData {
  enabled: boolean = true;
  endpoint: string = '';
  bucket: string = '';
  region: string = 'us-east-1';
  path_style: boolean = false;
  access_key_id: string = '';
  credential_user: string = '';
  /// 账号 ID（英文，与桌面端一致；云端前缀 = user/lib）
  user: string = '';
  /// 库 uuid v4（必须与桌面端一致，否则读到另一个库）
  lib: string = '';
  /// 设备 uuid v4（手机端独立生成一次；重装=新 uuid）
  device: string = '';
  device_name: string = '';
  /// 启动时自动同步一次：**手机端不消费**（2026-12-05 裁定⑤，启动同步会卡首屏）。
  /// 兜底值与 core 默认保持 true 一致；真正生效的只有桌面端。
  /// 手机端的定时周期走 preferences `zhiluo_settings.syncIntervalMin`（本机偏好），
  /// **不放这里**：settings.obj 是云端共享配置，多设备会互相覆盖。
  auto_check_on_start: boolean = true;
  debounce_secs: number = 4;
}

export class SettingsData {
  library_dir: string = '';
  font_size: number = 16;
  theme: string = 'system';
  sync: SyncData = new SyncData();
  obj: ObjData = new ObjData();
}

export class FolderItem {
  path: string = '';
  name: string = '';
  pos: number = 0;
  direct_count: number = 0;
  total_count: number = 0;
  level: number = 1;
}

export class TreeData {
  folders: FolderItem[] = [];
}

export class NoteItem {
  guid: string = '';
  title: string = '';
  location: string = '';
  data_modified: string = '';
  created: string = '';
  has_attachment: boolean = false;
  body_text_length: number = 0;
  package_size: number = 0;
  downloaded: boolean = false;
  is_empty: boolean = false;
}

export class NotesData {
  notes: NoteItem[] = [];
  count: number = 0;
}

export class NoteDetailData {
  guid: string = '';
  title: string = '';
  location: string = '';
  data_modified: string = '';
  package_size: number = 0;
  body_format: string = '';
  downloaded: boolean = false;
}

/// 单篇后台补齐（旧引擎 core::api::note_fetch / note_fetch_status）的轮询快照
export class FetchStatusData {
  running: boolean = false;
  done: boolean = false;
  ok: boolean = false;
  guid: string = '';
  message: string = '';
}

/// 新引擎探测结果（定稿 §5.5 J1 五态矩阵）。
///
/// **只读 `action`**：动作由后端派生，手机端不得自行判「云端非空就该清本地」。
export class ObjProbeData {
  action: string = '';
  cloud: string = '';
  local: string = '';
  kind: string = '';
  cloud_objects: number = 0;
  bucket_objects: number = 0;
  has_snapshot: boolean = false;
  local_state_exists: boolean = false;
  same_identity: boolean = false;
  need_reset_local: boolean = false;
  local_notes: number = 0;
  state_stale: boolean = false;
  message: string = '';
}

/// 新引擎按需补齐清单的一项（size 来自云端规范记录，未下载也有值）
export class ObjFetchItemData {
  guid: string = '';
  title: string = '';
  size: number = 0;
  downloaded: boolean = false;
}

/// 新引擎按需补齐清单接口返回
export class ObjFetchListData {
  items: ObjFetchItemData[] = [];
  pending: number = 0;
  total: number = 0;
}

/// 新引擎按需补齐进度快照（obj_fetch_start 只点火，obj_fetch_status 轮询）
export class ObjFetchStatusData {
  running: boolean = false;
  total: number = 0;
  done: number = 0;
  current_guid: string = '';
  bytes: number = 0;
  ok: boolean = false;
  message: string = '';
}

export class DocumentData {
  html: string = '';
  guid: string = '';
  format: string = '';
}

export class SearchHit {
  guid: string = '';
  title: string = '';
  location: string = '';
  data_modified: string = '';
  snippet: string = '';
  title_hl: string = '';
  hit_in: string = '';
}

export class SearchData {
  kw: string = '';
  notes: SearchHit[] = [];
  elapsed_ms: number = 0;
}

export class ProgressData {
  phase: string = 'idle';
  done: number = 0;
  total: number = 0;
  running: boolean = false;
  last_error: string = '';
}

export class CheckData {
  warnings: string[] = [];
  warning_count: number = 0;
  absent_count: number = 0;
  healthy: boolean = true;
}

export class LogData {
  lines: string[] = [];
  path: string = '';
}

export class LibraryStatusData {
  library_kind: string = 'unset';
  library_dir: string = '';
}

/// `init` 的返回值：桥把沙箱库根告诉我们，ArkTS 才能把它镜像到外部笔记目录。
export class InitData {
  role: string = 'reader';
  library_dir: string = '';
  wiz_home: string = '';
}

export function formatSize(n: number): string {
  if (n < 1024) {
    return n + ' B';
  }
  if (n < 1024 * 1024) {
    return (n / 1024).toFixed(1) + ' KB';
  }
  return (n / 1024 / 1024).toFixed(1) + ' MB';
}

export function shortDate(s: string): string {
  // data_modified 是本地时间字符串，列表只显示 MM-DD（P1-7 时区口径）。
  if (s.length >= 10) {
    return s.substring(5, 10).replace('-', '/');
  }
  return s;
}

/// P0-4：错误码 → 中文结论。保留原始错误码在 UI 上单独显示，便于对日志。
export class ErrorText {
  static title(code: string): string {
    switch (code) {
      case 'SYNC_NO_MANIFEST': return '云端还没有笔记库';
      case 'SYNC_MD5_MISMATCH': return '有笔记没有下载完整';
      case 'SYNC_BUSY': return '正在同步中';
      case 'LOCK_UNSUPPORTED': return '存储不可用';
      case 'SYNC_CONFIG_INVALID': return '配置不完整';
      case 'OBJ_CONFIG_INVALID': return '配置不完整';
      case 'OBJ_NO_CREDENTIAL': return '缺少密钥';
      case 'OBJ_PREFIX_INVALID': return '账号 ID 或库 ID 不合法';
      case 'OBJ_TARGET_REJECTED': return '这不是知络的云端数据';
      case 'OBJ_FETCH_TIMEOUT': return '补齐超时';
      // V3.11 写路径
      case 'EMPTY_CASE': return '病例数据为空';
      case 'CASE_TOO_LARGE': return '病例数据超出上限';
      case 'CASE_JSON_INVALID': return '病例数据不是合法 JSON';
      case 'NOTE_BODY_MISSING': return '这篇笔记没有正文文件';
      case 'NOTE_BODY_FORMAT': return '正文格式不受支持';
      case 'NOTE_ALREADY_EXISTS': return '同名笔记已存在';
      case 'NOTE_NOT_IN_MANIFEST': return '这篇笔记不在清单里';
      case 'IMAGE_TOO_LARGE': return '图片超出 20 MB 上限';
      case 'EMPTY_IMAGE': return '图片内容为空';
      case 'IMAGE_BAD_FORMAT': return '这不是可识别的图片格式';
      case 'PATH_UNSAFE': return '目标路径不安全';
      case 'TITLE_INVALID': return '标题不合法';
      case 'NOTE_MD_INVALID': return '正文里有不允许的内容';
      case 'SYNC_NO_CREDENTIAL': return '凭据已失效';
      case 'SYNC_MANIFEST_STALE': return '本地清单落后';
      case 'AccessDenied': return '密钥没有读权限';
      case 'NoSuchBucket': return '找不到这个存储桶';
      case 'RequestTimeout': return '网络连接中断';
      case 'INDEX_NOT_READY': return '本地索引还没建好';
      case 'NOTE_NOT_FOUND': return '这篇笔记不在清单里';
      case 'ZIP_ENTRY': return '这篇笔记的文件读不出来';
      case 'INIT_NO_FILESDIR': return '应用沙箱初始化失败';
      case 'BRIDGE_EXCEPTION': return '本地桥调用异常';
      case 'METHOD_NOT_FOUND': return '功能不受支持';
      default: return '这一步没能完成';
    }
  }

  static hint(code: string): string {
    switch (code) {
      case 'SYNC_NO_MANIFEST': return '请先在电脑端完成一次同步，再回到手机点重试。';
      case 'SYNC_NO_CREDENTIAL': return '重新输入一次密钥即可；卸载重装后出现属预期。';
      case 'AccessDenied': return '改用具备 GetObject + ListBucket 权限的只读密钥。';
      case 'NoSuchBucket': return '核对桶名与区域后再试。';
      case 'RequestTimeout': return '换个网络重试，已下载的部分不会丢。';
      case 'SYNC_CONFIG_INVALID': return '检查服务地址、存储桶、访问密钥是否都填了。';
      case 'OBJ_CONFIG_INVALID': return '检查服务地址、桶、账号 ID、库 ID、设备 ID 是否都填了。';
      case 'OBJ_NO_CREDENTIAL': return '首次配置请填 Secret Key；改了地址、桶或库 ID 后也要重填。';
      case 'OBJ_PREFIX_INVALID': return '账号 ID 需 2–32 位英文小写/数字/-/_；库 ID 要与桌面端一致。';
      case 'OBJ_TARGET_REJECTED': return '核对桌面端的账号 ID 和库 ID，手机端读的是同一份云端数据。';
      case 'OBJ_FETCH_TIMEOUT': return '网络较慢，已补齐的笔记会保留；可点「先补齐大笔记」重试。';
      case 'INDEX_NOT_READY': return '先同步一次清单，索引建好后就能浏览。';
      case 'SYNC_BUSY': return '等这一轮同步结束再试。';
      case 'SYNC_MANIFEST_STALE': return '会自动先下行对齐，点重试即可。';
      case 'NOTE_NOT_FOUND': return '回到书架刷新清单，或重新同步。';
      default: return '可以重试，或查看同步日志确认原因；云端数据不会受影响。';
    }
  }
}
