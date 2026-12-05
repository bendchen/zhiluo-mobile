// 病例向导（V3.11，2026-12-02）：桌面 CaseStudio 的 ArkTS 移植。
// 契约（铁律，勿破）：
// ① case.json 是真相源，note.md 是 composeSections 可再生视图；保存写 case.json，
//    正文**已同步过**（bodySynced：打开时比对 note.md ≡ caseMarkdown(doc)）才顺手刷新
//    note.md；不同步（手改/遗留陈旧）不刷新 —— 防覆盖手改正文。
// ② 目录归属 caseLocation()（`针灸病例/{姓名}/`）；改姓名必须一次 IPC 同时改标题+目录
//    （rename_and_move_note），禁止拆成 rename+move 两次；只有姓名变化才搬。
// ③ 同名策略：新建姓名与库内重名时二选一 —— 新患者 nextDistinctName 加最小序号，
//    老患者保留姓名且诊次 = 已有最大 +1。
// ④ 附图：字节进笔记包 index_files/（add_note_image_data，魔数嗅探），case.json 只存
//    photos:[{entry,caption}]；必须先建篇；附图节由 caseMarkdown 生成，不进 13 节结构。
// ⑤ 字段存的是**label 文本**（与桌面 CaseForm.vue 同口径，不经过字典库 code）。
import router from '@ohos.router';
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BridgeResult, WizBridge, emptyArgs } from '../common/Bridge';
import { PAPER, INK, CLAY, TEXT_MAIN, TEXT_SUB, LINE, CARD, ErrorText } from '../common/Models';
import { blankCase, normalizeCase } from '../case/types';
import type { CaseDoc, CaseFinding, CasePoint, CasePhoto } from '../case/types';
import { caseTitle, caseLocation, caseMarkdown, nextDistinctName } from '../case/text';
import {
  REGIONS, QUALITIES, NATURES, TRIGGERS, LAYERS, RULES, COMBOS, F_TYPES, CONTRA,
  TECHS, MOXA, MOXA_FEEL, OTHERS, ADVICE, FREQ, POSITIONS, ALL_M,
} from '../case/data';
import { resolvePointName, searchPoints } from '../case/point-search';
import { NATIONAL_NAMES, NATIONAL_INDEX, NATIONAL_ALIAS } from '../case/national-points';
import type { NationalPoint } from '../case/national-points';

// 选项常量（与桌面 CaseForm.vue 逐项一致）
const SIDES: string[] = ['左侧', '右侧', '双侧', '中线'];
const COMPARES: string[] = ['左侧反应显著', '右侧反应显著', '双侧对称', '无法比较'];
const RELATIONS: string[] = ['表里经', '同名经', '交会相关', '母子相生', '无特殊'];
const ROLES: string[] = ['主穴', '配穴'];
const GENDERS: string[] = ['女', '男'];
const STEPS: string[] = ['主诉', '察经', '辨证', '处方', '操作', '疗效'];
/// 经脉 chip 分组（与桌面 MER_GROUPS 一致）
const MER_IDS: string[] = ['LU', 'PC', 'HT', 'LI', 'TE', 'SI', 'SP', 'LR', 'KI', 'ST', 'BL', 'GB', 'CV', 'GV', 'CH', 'DAI', 'YINQ', 'YANGQ', 'YINW', 'YANGW'];
const MER_GROUP_NAMES: string[] = ['手三阴', '手三阳', '足三阴', '足三阳', '奇经'];

/// @Builder 单参数形态（ArkTS 严格模式要求对象字面量参数）
interface FieldOpts {
  label: string;
  text: string;
  placeholder: string;
  onChange: (v: string) => void;
}
interface AreaOpts {
  label: string;
  text: string;
  placeholder: string;
  onChange: (v: string) => void;
}
interface PickerOpts {
  label: string;
  options: string[];
  current: string;
  onPick: (v: string) => void;
}
interface ChipsOpts {
  label: string;
  options: string[];
  selected: string[];
  onToggle: (v: string) => void;
}
interface HeadOpts {
  n: number;
  title: string;
}
/// 经脉 chip：值仍是 id（case.json 与桌面同口径，不能落中文），只把**显示**换成中文全称简称
interface MerChipsOpts {
  label: string;
  selected: string[];
  onToggle: (v: string) => void;
}

interface CaseParams {
  guid: string; // '' = 新建病例
}

/// list_cases 返回的患者时间线行（只要 patient + visits[].visit）
interface PatientTimelineRow {
  patient: string;
  visits: CaseVisitRow[];
}
interface CaseVisitRow {
  guid: string;
  visit: number;
}

@Entry
@Component
struct CaseEditor {
  @State guid: string = '';
  @State isNew: boolean = true;
  @State doc: CaseDoc = blankCase();
  @State loaded: boolean = false;
  @State busy: boolean = false;
  @State errText: string = '';
  @State okText: string = '';
  @State bodySynced: boolean = false;
  @State origName: string = '';
  @State step: number = 0; // 0..5
  // 动态行（ArkTS 需要整体替换数组才能触发刷新）
  @State findings: CaseFinding[] = [];
  @State points: CasePoint[] = [];
  @State photos: CasePhoto[] = [];
  /// 设置 · 医师姓名（Index 已持久化到 PersistentStorage）：病例签名默认值
  @StorageLink('zhiluo_doctor_name') doctorName: string = '';
  // 腧穴输入联想（V3.11 补验轮）：suggestFor = 正在输入的穴位下标，-1 = 无
  @State suggestFor: number = -1;
  @State suggests: string[] = [];
  // 动态行稳定 id：ForEach key 绝不能含正在编辑的字段值，否则输入首字即重建节点、焦点丢失
  private findingKeys: string[] = [];
  private pointKeys: string[] = [];
  private keySeq: number = 0;
  /// 换页要回滚到顶部：内容高度变了以后残留偏移会把标题顶出屏幕
  private scroller: Scroller = new Scroller();
  // 选项数组（常量，启动时算一次）
  private regionNames: string[] = REGIONS.map((r) => r[0]);
  private qualityNames: string[] = QUALITIES.map((q) => q[0]);
  private usedPatients: string[] = [];
  private usedMaxVisit: number = 0;
  private timelineRows: PatientTimelineRow[] = [];

  /// 保存时按**当时**的姓名在时间线里实时取该患者已有最大诊次
  private computeMaxVisit(): void {
    const name = this.doc.meta.name;
    let maxVisit = 0;
    for (const t of this.timelineRows) {
      if (t.patient === name) {
        for (const v of t.visits) {
          if (v.visit > maxVisit) {
            maxVisit = v.visit;
          }
        }
      }
    }
    this.usedMaxVisit = maxVisit;
  }

  onPageShow(): void {
    if (this.loaded) {
      return;
    }
    const p = router.getParams() as CaseParams;
    this.guid = (p !== undefined && p !== null) ? p.guid : '';
    this.isNew = this.guid === '';
    this.loadAll();
  }

  private call(method: string, args: Object): BridgeResult {
    return WizBridge.call(method, args);
  }

  private loadAll(): void {
    if (!this.isNew) {
      const args: Record<string, string> = { 'guid': this.guid };
      const r = this.call('get_case_data', args);
      if (r.ok) {
        const d = r.data as Record<string, string | null>;
        const raw = d['json'];
        if (raw !== null && raw !== undefined && raw.length > 0) {
          this.doc = normalizeCase(JSON.parse(raw));
        }
      } else {
        this.errText = '读取病例失败：' + ErrorText.title(r.code) + ' · ' + r.code;
      }
      // bodySynced：打开时比对 note.md ≡ caseMarkdown(doc)
      const src = this.call('note_source', args);
      if (src.ok) {
        const s = src.data as Record<string, string>;
        const md = s['text'] !== undefined ? s['text'] : '';
        this.bodySynced = md === caseMarkdown(this.doc);
      }
    }
    // 患者索引（同名检查 / 诊次续接）。maxVisit 不能在这里算：
    // 新建模式此刻姓名还是空串，比对必不命中 —— 保存时按当时的姓名实时算（saveNew）。
    const scan = this.call('list_cases', emptyArgs());
    if (scan.ok) {
      const d = scan.data as Record<string, object>;
      const tl = d['timeline'] as PatientTimelineRow[];
      const names: string[] = [];
      if (tl !== undefined && tl !== null) {
        this.timelineRows = tl;
        for (const t of tl) {
          names.push(t.patient);
        }
      }
      this.usedPatients = names;
    }
    // 补签名放在 bodySynced 比对之后：正文此前同步过 ⇒ 下次保存顺手写进 note.md；
    // 正文手改过 ⇒ bodySynced=false 已定，补签名绝不会触发改写。
    this.applyDoctorDefault();
    this.findings = this.doc.exam.findings.slice();
    this.points = this.doc.rx.points.slice();
    this.photos = this.doc.photos.slice();
    this.findingKeys = this.findings.map(() => this.nextKey('f'));
    this.pointKeys = this.points.map(() => this.nextKey('p'));
    this.origName = this.doc.meta.name;
    this.loaded = true;
  }

  /// 设置里的「医师姓名」→ 病例签名默认值。**只补空签名**，已有签名不覆盖
  /// （与桌面 applyDoctorDefault 同口径；别的医师的记录不能被顶掉落款）。
  private applyDoctorDefault(): void {
    const name = this.doctorName.trim();
    if (name.length === 0) {
      return;
    }
    if (this.doc.meta.doctor.trim().length > 0) {
      return;
    }
    const d = this.cloneDoc(this.doc);
    d.meta.doctor = name;
    this.doc = d;
  }

  private toggleIn(arr: string[], v: string): string[] {
    const out = arr.slice();
    const i = out.indexOf(v);
    if (i >= 0) {
      out.splice(i, 1);
    } else {
      out.push(v);
    }
    return out;
  }

  private nextKey(prefix: string): string {
    this.keySeq += 1;
    return prefix + '-' + this.keySeq;
  }

  private keyAt(keys: string[], i: number): string {
    return keys[i] !== undefined ? keys[i] : String(i);
  }

  /// 行 key 只能含「不影响输入过程」的派生量（类型集合 / 国标码 / 角色）。
  /// 含正在编辑的 name/point ⇒ 输入首字即重建、焦点丢失；
  /// 不含派生量 ⇒ 稳定 id 下 ForEach 复用行节点，@Builder 参数不重新求值，
  /// chip 选中色 / 国标码文本点了不刷新（2026-12-05 真机：反应类型点不动）。
  private findingRowKey(f: CaseFinding, i: number): string {
    // 含 i：增删行后行号与内容必须跟着重排（2026-12-05 真机：删首行后标题仍显示「反应点 2」、点名列空）。
    // 不含 point：输入穴名时 key 稳定，焦点不丢。
    return this.keyAt(this.findingKeys, i) + '|' + i + '|' + f.types.join('|');
  }

  private pointRowKey(p: CasePoint, i: number): string {
    return this.keyAt(this.pointKeys, i) + '|' + i + '|' + p.code + '|' + p.role;
  }

  /// 穴位代码/归经查表：规范名 → 别名归一（与桌面 CaseForm.pointMeta 同口径）。
  /// 手机端没有图谱旧索引 P_INDEX，只保留国标规范名与别名两条。
  private pointMetaByName(name: string): NationalPoint | undefined {
    return NATIONAL_INDEX[name] || NATIONAL_INDEX[NATIONAL_ALIAS[name]];
  }

  /// 同引用赋回 @State 不会触发 ArkUI 重建：chip 选中色 / Counter / 条件字段要切页才刷新。
  /// 深拷贝出新对象再赋回，UI 才能即时响应。
  private cloneDoc(d: CaseDoc): CaseDoc {
    return JSON.parse(JSON.stringify(d)) as CaseDoc;
  }

  /// 稳定 key 下 ForEach 复用子节点：必须连行对象一起换新引用，行内文案/角色/选中态才会刷新
  private clonePoints(): CasePoint[] {
    return JSON.parse(JSON.stringify(this.points)) as CasePoint[];
  }

  private cloneFindings(): CaseFinding[] {
    return JSON.parse(JSON.stringify(this.findings)) as CaseFinding[];
  }

  /// 换页统一入口：切步骤并把滚动位置拉回顶部（否则上一页残留的偏移会把本页标题顶出屏幕）
  private goStep(i: number): void {
    if (i < 0 || i >= STEPS.length) {
      return;
    }
    this.step = i;
    this.scroller.scrollTo({ xOffset: 0, yOffset: 0 });
  }

  private merName(id: string): string {
    for (const m of ALL_M) {
      if (m.id === id) {
        return m.name;
      }
    }
    return id;
  }

  private merShort(id: string): string {
    for (const m of ALL_M) {
      if (m.id === id) {
        return m.short;
      }
    }
    return id;
  }

  private selectOpts(options: string[]): SelectOption[] {
    const out: SelectOption[] = [];
    for (const o of options) {
      const so: SelectOption = { value: o };
      out.push(so);
    }
    return out;
  }

  // ---------------- 保存
  private save(): void {
    if (this.busy) {
      return;
    }
    if (this.doc.meta.name.trim() === '' || this.doc.chief.text.trim() === '') {
      this.errText = '姓名与主诉必填';
      return;
    }
    this.busy = true;
    this.errText = '';
    this.okText = '';
    // 动态行收回 doc
    this.doc.exam.findings = this.findings.slice();
    this.doc.rx.points = this.points.slice();
    this.doc.photos = this.photos.slice();
    this.doc.updated = Date.now();
    const caseJson = JSON.stringify(this.doc);
    const title = caseTitle(this.doc);
    const loc = caseLocation(this.doc);

    if (this.isNew) {
      this.saveNew(caseJson, title, loc);
    } else {
      this.saveExisting(caseJson, title, loc);
    }
  }

  /// 新建：同名裁定 → create_note → save_case_data（正文由建篇一次写入，bodySynced 恒 true）
  private saveNew(caseJson: string, title: string, loc: string): void {
    this.computeMaxVisit();
    if (this.usedPatients.indexOf(this.doc.meta.name) >= 0 && this.doc.meta.visit <= this.usedMaxVisit) {
      this.askSameName(caseJson);
      return;
    }
    this.commitNew(caseJson, title, loc);
  }

  private askSameName(caseJson: string): void {
    const maxV = this.usedMaxVisit;
    const newName = nextDistinctName(this.doc.meta.name, this.usedPatients);
    const patient = this.doc.meta.name;
    AlertDialog.show({
      title: '库内已有同名患者',
      message: `「${patient}」已有 ${maxV} 诊。\n「老患者续诊」本篇记为第 ${maxV + 1} 诊；「新患者」将改名为「${newName}」另起目录。`,
      primaryButton: {
        value: '老患者续诊',
        action: () => {
          const d = this.doc;
          d.meta.visit = maxV + 1;
          this.doc = d;
          this.commitNew(caseJson, caseTitle(this.doc), caseLocation(this.doc));
        },
      },
      secondaryButton: {
        value: '新患者',
        action: () => {
          const d = this.doc;
          d.meta.name = newName;
          this.doc = this.cloneDoc(d);
          this.commitNew(caseJson, caseTitle(this.doc), caseLocation(this.doc));
        },
      },
    });
  }

  private commitNew(caseJson: string, title: string, loc: string): void {
    // ① 建篇（必须先建篇：无包无处落盘；不偷偷 saveNow 建篇）
    const createArgs: Record<string, string> = {
      'title': title,
      'location': loc,
      'md': caseMarkdown(this.doc),
    };
    const cr = this.call('create_note', createArgs);
    if (!cr.ok) {
      this.busy = false;
      this.errText = '建篇失败：' + ErrorText.title(cr.code) + ' · ' + cr.code + '：' + cr.message;
      return;
    }
    const rep = cr.data as Record<string, object>;
    this.guid = String(rep['guid']);
    this.isNew = false;
    // ② case.json（真相源）
    const caseArgs: Record<string, string> = { 'guid': this.guid, 'json': caseJson };
    const sr = this.call('save_case_data', caseArgs);
    if (!sr.ok) {
      this.busy = false;
      this.errText = '病例数据写入失败：' + ErrorText.title(sr.code) + ' · ' + sr.code;
      return;
    }
    this.bodySynced = true;
    this.origName = this.doc.meta.name;
    this.uplink('已建篇');
  }

  /// 编辑：一次 IPC 写 case.json + note.md（`bodySynced` 才刷新正文，防覆盖手改正文）；
  /// 姓名变化另一次 IPC 改标题+目录（只改名/移动才走）。
  private saveExisting(caseJson: string, title: string, loc: string): void {
    // 合并写：原先是 save_case_data + save_note_source 两次调用，同一条写链走两遍
    // （锁/文件表/清单事务/统计缓存/全库自检/派生索引），真机实测 317+298 ms。
    // 正文不同步（手改过 note.md / 遗留陈旧）时**只写结构化数据**，与改造前同语义 ——
    // 绝不拿 caseMarkdown 去覆盖手改过的正文。
    let sr: BridgeResult;
    if (this.bodySynced) {
      const args: Record<string, string> = {
        'guid': this.guid, 'json': caseJson, 'md': caseMarkdown(this.doc),
      };
      sr = this.call('save_case_and_body', args);
    } else {
      const args: Record<string, string> = { 'guid': this.guid, 'json': caseJson };
      sr = this.call('save_case_data', args);
    }
    if (!sr.ok) {
      this.busy = false;
      this.errText = '病例数据写入失败：' + ErrorText.title(sr.code) + ' · ' + sr.code;
      return;
    }
    const msg = '已保存病例';
    if (this.doc.meta.name !== this.origName) {
      const rmArgs: Record<string, string> = { 'guid': this.guid, 'newTitle': title, 'newLocation': loc };
      const rm = this.call('rename_and_move_note', rmArgs);
      if (!rm.ok) {
        this.busy = false;
        this.errText = '改名/搬目录失败：' + ErrorText.title(rm.code) + ' · ' + rm.code;
        return;
      }
    }
    this.origName = this.doc.meta.name;
    this.uplink(msg);
  }

  /// 保存的收尾：**只等本机落盘，不等上行**。
  ///
  /// 原先这里同步调 `obj_sync`（真机 1.7–1.9 s，其中大头是本机全库哈希扫描），
  /// 成功后再 `setTimeout(router.back, 700)` —— 用户要停在编辑页干等 2.6 s。
  /// 现在：置「待上行」标记 + 立即返回，由书架页 `onPageShow` 收口（本地已落盘，
  /// 上行失败也只是「下次同步补」，与原来的失败语义一致）。
  private uplink(okMsg: string): void {
    this.busy = false;
    this.okText = okMsg;
    AppStorage.setOrCreate('zhiluo_library_dirty', Date.now());
    AppStorage.setOrCreate('zhiluo_pending_uplink', Date.now());
    router.back();
  }

  // ---------------- 附图
  private addPhoto(): void {
    if (this.isNew) {
      this.errText = '必须先建篇（点一次保存）才能附图';
      return;
    }
    const opts: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
    opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opts.maxSelectNumber = 1;
    const picker = new photoAccessHelper.PhotoViewPicker();
    picker.select(opts).then((result: photoAccessHelper.PhotoSelectResult) => {
      console.info('zhiluo-photo select resolved uris=' + result.photoUris.length);
      if (result.photoUris.length > 0) {
        this.uploadPhoto(result.photoUris[0]);
      }
    }).catch((e: object) => {
      console.info('zhiluo-photo select rejected: ' + JSON.stringify(e));
      this.errText = '未选择图片';
    });
  }

  private uploadPhoto(uri: string): void {
    this.busy = true;
    try {
      const f = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(f.fd);
      console.info('zhiluo-photo opened size=' + stat.size);
      const buf = new ArrayBuffer(stat.size);
      fs.readSync(f.fd, buf);
      fs.closeSync(f);
      const b64 = new util.Base64().encodeToStringSync(new Uint8Array(buf));
      const args: Record<string, string> = { 'guid': this.guid, 'dataB64': b64, 'name': 'case_photo' };
      const r = this.call('add_note_image_data', args);
      console.info('zhiluo-photo add_note_image_data ok=' + r.ok + (r.ok ? '' : ' code=' + r.code));
      this.busy = false;
      if (!r.ok) {
        this.errText = '附图失败：' + ErrorText.title(r.code) + ' · ' + r.code;
        return;
      }
      const d = r.data as Record<string, object>;
      const entry = String(d['entry']);
      const row: CasePhoto = { entry: entry, caption: '' };
      this.photos = this.photos.concat([row]);
      this.doc.photos = this.photos.slice();
      this.okText = '附图已入包，点「保存」写入 case.json';
    } catch (e) {
      this.busy = false;
      this.errText = '读取图片失败';
    }
  }

  // ---------------- UI 部件
  @Builder
  Head(o: HeadOpts) {
    Text(`${o.n + 1}. ${o.title}`)
      .fontSize(16).fontWeight(FontWeight.Bold).fontColor(TEXT_MAIN)
      .width('100%').margin({ top: 14, bottom: 4 })
  }

  @Builder
  Field(o: FieldOpts) {
    Column() {
      Text(o.label).fontSize(12).fontColor(TEXT_SUB).width('100%')
      TextInput({ text: o.text, placeholder: o.placeholder })
        .fontSize(15).width('100%').height(40)
        .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
        .onChange((v: string) => {
          if (v !== o.text) {
            o.onChange(v);
          }
        })
    }
    .width('100%').margin({ bottom: 8 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  Area(o: AreaOpts) {
    Column() {
      Text(o.label).fontSize(12).fontColor(TEXT_SUB).width('100%')
      TextArea({ text: o.text, placeholder: o.placeholder })
        .fontSize(15).width('100%').height(72)
        .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
        .onChange((v: string) => {
          if (v !== o.text) {
            o.onChange(v);
          }
        })
    }
    .width('100%').margin({ bottom: 8 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  Picker(o: PickerOpts) {
    Row() {
      Text(o.label).fontSize(13).fontColor(TEXT_MAIN).width(96)
      Select(this.selectOpts(o.options))
        .selected(o.options.indexOf(o.current) >= 0 ? o.options.indexOf(o.current) : -1)
        .value(o.current === '' ? '选择…' : o.current)
        .onSelect((index: number) => o.onPick(o.options[index]))
        .layoutWeight(1)
    }
    .width('100%').margin({ bottom: 8 })
  }

  @Builder
  Chips(o: ChipsOpts) {
    Column() {
      Text(o.label).fontSize(12).fontColor(TEXT_SUB).width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(o.options, (op: string) => {
          Text(op)
            .fontSize(13)
            .fontColor(o.selected.indexOf(op) >= 0 ? Color.White : TEXT_MAIN)
            .backgroundColor(o.selected.indexOf(op) >= 0 ? INK : CARD)
            .borderColor(LINE).borderWidth(1).borderRadius(14)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .margin({ right: 6, bottom: 6 })
            .onClick(() => o.onToggle(op))
        }, (op: string) => op + (o.selected.indexOf(op) >= 0 ? '·on' : ''))
      }
      .width('100%')
    }
    .width('100%').margin({ bottom: 8 }).alignItems(HorizontalAlign.Start)
  }

  /// 经脉 chip：值与 case.json 一致（id），显示中文简称（肺经 / 大肠经 …）
  @Builder
  MerChips(o: MerChipsOpts) {
    Column() {
      Text(o.label).fontSize(12).fontColor(TEXT_SUB).width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(MER_IDS, (id: string) => {
          Text(this.merShort(id))
            .fontSize(13)
            .fontColor(o.selected.indexOf(id) >= 0 ? Color.White : TEXT_MAIN)
            .backgroundColor(o.selected.indexOf(id) >= 0 ? INK : CARD)
            .borderColor(LINE).borderWidth(1).borderRadius(14)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .margin({ right: 6, bottom: 6 })
            .onClick(() => o.onToggle(id))
        }, (id: string) => id + (o.selected.indexOf(id) >= 0 ? '·on' : ''))
      }
      .width('100%')
    }
    .width('100%').margin({ bottom: 8 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  StepBar() {
    Row() {
      ForEach(STEPS, (s: string, i: number) => {
        Text(s)
          .fontSize(13)
          .fontColor(i === this.step ? Color.White : TEXT_SUB)
          .backgroundColor(i === this.step ? INK : CARD)
          .borderRadius(12)
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .onClick(() => this.goStep(i))
      }, (s: string, i: number) => s + i + (i === this.step ? '·cur' : ''))
    }
    .width('100%').justifyContent(FlexAlign.SpaceBetween).padding({ top: 6, bottom: 6 })
  }

  /// 页脚「下一步」：内容输完就在屏幕最下方，不必滚回顶部去点标签
  @Builder
  NavBar() {
    Row() {
      if (this.step > 0) {
        Text('上一步')
          .fontSize(15).fontColor(TEXT_MAIN)
          .padding({ left: 20, right: 20, top: 8, bottom: 8 })
          .backgroundColor(CARD).borderColor(LINE).borderWidth(1).borderRadius(18)
          .onClick(() => this.goStep(this.step - 1))
      }
      Blank()
      Text(this.step < STEPS.length - 1 ? '下一步' : '保存')
        .fontSize(15).fontColor(Color.White).fontWeight(FontWeight.Medium)
        .padding({ left: 26, right: 26, top: 8, bottom: 8 })
        .backgroundColor(INK).borderRadius(18)
        .onClick(() => {
          if (this.step < STEPS.length - 1) {
            this.goStep(this.step + 1);
          } else {
            this.save();
          }
        })
    }
    .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 10 })
    .backgroundColor(PAPER)
    .border({ width: { top: 1 }, color: LINE })
  }

  build() {
    Column() {
      Row() {
        Text('返回').fontSize(16).fontColor(INK).onClick(() => router.back())
        Blank()
        Text(this.isNew ? '新建病例' : this.doc.meta.name + ' · 第' + this.doc.meta.visit + '诊')
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor(TEXT_MAIN)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Text('保存').fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium).onClick(() => this.save())
      }
      .width('100%').padding({ left: 16, right: 16, top: 12, bottom: 4 })

      if (this.errText !== '') {
        Text(this.errText).fontSize(13).fontColor(CLAY)
          .width('100%').padding({ left: 16, right: 16 })
      }
      if (this.okText !== '') {
        Text(this.okText).fontSize(13).fontColor(INK)
          .width('100%').padding({ left: 16, right: 16 })
      }

      this.StepBar()

      Scroll(this.scroller) {
        Column() {
          if (this.step === 0) {
            // ===== 第 1 步：主诉（meta + chief + history + trace）
            this.Head({ n: 0, title: '基本信息' })
            this.Field({ label: '姓名', text: this.doc.meta.name, placeholder: '患者姓名', onChange: (v: string) => {
              const d = this.doc; d.meta.name = v; this.doc = this.cloneDoc(d);
            } })
            this.Picker({ label: '性别', options: GENDERS, current: this.doc.meta.gender, onPick: (v: string) => {
              const d = this.doc; d.meta.gender = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '年龄', text: this.doc.meta.age, placeholder: '如 52', onChange: (v: string) => {
              const d = this.doc; d.meta.age = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '职业', text: this.doc.meta.occupation, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.meta.occupation = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '就诊日期', text: this.doc.meta.date, placeholder: 'YYYY-MM-DD', onChange: (v: string) => {
              const d = this.doc; d.meta.date = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '诊次', text: String(this.doc.meta.visit), placeholder: '第几诊', onChange: (v: string) => {
              const n = parseInt(v, 10);
              const d = this.doc; d.meta.visit = isNaN(n) ? 1 : n; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '医师签名', text: this.doc.meta.doctor, placeholder: '默认取「设置 · 医师姓名」', onChange: (v: string) => {
              const d = this.doc; d.meta.doctor = v; this.doc = this.cloneDoc(d);
            } })

            this.Head({ n: 0, title: '主诉' })
            this.Area({ label: '主诉', text: this.doc.chief.text, placeholder: '什么部位、什么问题、多久', onChange: (v: string) => {
              const d = this.doc; d.chief.text = v; this.doc = this.cloneDoc(d);
            } })
            this.Picker({ label: '症状分区', options: this.regionNames, current: this.doc.chief.region, onPick: (v: string) => {
              const d = this.doc; d.chief.region = v; this.doc = this.cloneDoc(d);
            } })
            this.Picker({ label: '侧别', options: SIDES, current: this.doc.chief.side, onPick: (v: string) => {
              const d = this.doc; d.chief.side = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '病程', text: this.doc.chief.duration, placeholder: '如 3 个月', onChange: (v: string) => {
              const d = this.doc; d.chief.duration = v; this.doc = this.cloneDoc(d);
            } })

            this.Head({ n: 0, title: '病史' })
            this.Field({ label: '起病', text: this.doc.history.onset, placeholder: '何时起病', onChange: (v: string) => {
              const d = this.doc; d.history.onset = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '诱因', options: TRIGGERS, selected: this.doc.history.triggers, onToggle: (v: string) => {
              const d = this.doc; d.history.triggers = this.toggleIn(d.history.triggers, v); this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '加重', text: this.doc.history.worse, placeholder: '什么情况加重', onChange: (v: string) => {
              const d = this.doc; d.history.worse = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '缓解', text: this.doc.history.better, placeholder: '什么情况缓解', onChange: (v: string) => {
              const d = this.doc; d.history.better = v; this.doc = this.cloneDoc(d);
            } })
            this.Area({ label: '既往治疗', text: this.doc.history.prior, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.history.prior = v; this.doc = this.cloneDoc(d);
            } })

            this.Head({ n: 0, title: '循行路径与症状性质' })
            this.Field({ label: '起于', text: this.doc.trace.from, placeholder: '症状起始部位', onChange: (v: string) => {
              const d = this.doc; d.trace.from = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '循行', text: this.doc.trace.along, placeholder: '沿什么路线', onChange: (v: string) => {
              const d = this.doc; d.trace.along = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '止于', text: this.doc.trace.to, placeholder: '到达哪里', onChange: (v: string) => {
              const d = this.doc; d.trace.to = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '症状性质', options: this.qualityNames, selected: this.doc.trace.qualities, onToggle: (v: string) => {
              const d = this.doc; d.trace.qualities = this.toggleIn(d.trace.qualities, v); this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '其他', text: this.doc.trace.other, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.trace.other = v; this.doc = this.cloneDoc(d);
            } })
          }

          if (this.step === 1) {
            // ===== 第 2 步：察经（exam）
            this.Head({ n: 1, title: '察经 · 阳性反应' })
            ForEach(this.findings, (f: CaseFinding, i: number) => {
              Column() {
                Row() {
                  Text(`反应点 ${i + 1}`).fontSize(13).fontColor(TEXT_SUB).layoutWeight(1)
                  Text('删除').fontSize(13).fontColor(CLAY).onClick(() => {
                    const arr = this.cloneFindings(); arr.splice(i, 1); this.findings = arr;
                    const ks = this.findingKeys.slice(); ks.splice(i, 1); this.findingKeys = ks;
                  })
                }.width('100%')
                TextInput({ text: f.point, placeholder: '穴名或部位' })
                  .fontSize(15).width('100%').height(40)
                  .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
                  .margin({ bottom: 4 })
                  .onChange((v: string) => {
                    const arr = this.cloneFindings();
                    if (arr[i].point === v) {
                      return;
                    }
                    arr[i].point = v;
                    // 归经与桌面 CaseForm 同口径：规范名/别名查表命中才覆盖，否则仍是 EX（部位）
                    const m = this.pointMetaByName(v);
                    arr[i].mer = m !== undefined ? m.mer : 'EX';
                    this.findings = arr;
                  })
                this.Chips({ label: '反应类型', options: F_TYPES, selected: f.types, onToggle: (v: string) => {
                  const arr = this.cloneFindings();
                  arr[i].types = this.toggleIn(arr[i].types, v);
                  this.findings = arr;
                } })
                TextInput({ text: f.note, placeholder: '备注' })
                  .fontSize(14).width('100%').height(36)
                  .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
                  .onChange((v: string) => {
                    const arr = this.cloneFindings();
                    if (arr[i].note === v) {
                      return;
                    }
                    arr[i].note = v; this.findings = arr;
                  })
              }
              .width('100%').padding(8).backgroundColor(CARD).borderRadius(8).margin({ bottom: 8 })
              .alignItems(HorizontalAlign.Start)
            }, (f: CaseFinding, i: number) => this.findingRowKey(f, i))
            Text('+ 添加反应点').fontSize(14).fontColor(INK)
              .padding(8).onClick(() => {
                const row: CaseFinding = { point: '', mer: 'EX', types: [], note: '' };
                this.findings = this.findings.concat([row]);
                this.findingKeys = this.findingKeys.concat([this.nextKey('f')]);
              })

            this.Picker({ label: '左右对比', options: COMPARES, current: this.doc.exam.compare, onPick: (v: string) => {
              const d = this.doc; d.exam.compare = v; this.doc = this.cloneDoc(d);
            } })
            this.Area({ label: '整体望诊', text: this.doc.exam.general, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.exam.general = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '舌象', text: this.doc.exam.tongue, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.exam.tongue = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '脉象', text: this.doc.exam.pulse, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.exam.pulse = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '禁忌与风险', options: CONTRA, selected: this.doc.exam.contra, onToggle: (v: string) => {
              const d = this.doc; d.exam.contra = this.toggleIn(d.exam.contra, v); this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '禁忌调整', text: this.doc.exam.contraAdjust, placeholder: '有禁忌时如何调整', onChange: (v: string) => {
              const d = this.doc; d.exam.contraAdjust = v; this.doc = this.cloneDoc(d);
            } })
          }

          if (this.step === 2) {
            // ===== 第 3 步：辨证（diff + dx）
            this.Head({ n: 2, title: '辨证' })
            this.MerChips({ label: '主病经（单选）', selected: this.doc.diff.primary === '' ? [] : [this.doc.diff.primary], onToggle: (v: string) => {
              const d = this.doc; d.diff.primary = v; this.doc = this.cloneDoc(d);
            } })
            this.MerChips({ label: '兼病经（多选）', selected: this.doc.diff.secondary, onToggle: (v: string) => {
              const d = this.doc; d.diff.secondary = this.toggleIn(d.diff.secondary, v); this.doc = this.cloneDoc(d);
            } })
            this.Picker({ label: '经间关系', options: RELATIONS, current: this.doc.diff.relation, onPick: (v: string) => {
              const d = this.doc; d.diff.relation = v; this.doc = this.cloneDoc(d);
            } })
            this.Picker({ label: '病变层次', options: LAYERS, current: this.doc.diff.layer, onPick: (v: string) => {
              const d = this.doc; d.diff.layer = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '病性', options: NATURES, selected: this.doc.diff.natures, onToggle: (v: string) => {
              const d = this.doc; d.diff.natures = this.toggleIn(d.diff.natures, v); this.doc = this.cloneDoc(d);
            } })
            this.Area({ label: '病机', text: this.doc.diff.mechanism, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.diff.mechanism = v; this.doc = this.cloneDoc(d);
            } })
            this.Head({ n: 2, title: '诊断' })
            this.Field({ label: '中医诊断', text: this.doc.dx.tcm, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.dx.tcm = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '西医诊断', text: this.doc.dx.west, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.dx.west = v; this.doc = this.cloneDoc(d);
            } })
          }

          if (this.step === 3) {
            // ===== 第 4 步：处方（tx + rx）
            this.Head({ n: 3, title: '治则' })
            this.Field({ label: '治则总纲', text: this.doc.tx.principle, placeholder: '如 疏经通络，化瘀止痛', onChange: (v: string) => {
              const d = this.doc; d.tx.principle = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '经典治则', options: RULES, selected: this.doc.tx.rules, onToggle: (v: string) => {
              const d = this.doc; d.tx.rules = this.toggleIn(d.tx.rules, v); this.doc = this.cloneDoc(d);
            } })

            this.Head({ n: 3, title: '处方' })
            // ★ 候选条必须放在 ForEach 之外：稳定 key 下行节点被复用，
            //   行内 `if (suggestFor === i)` 这类 @State 条件不会再求值
            //   （2026-12-05 真机：处方页输入 zusan 候选不显示）。
            if (this.suggestFor >= 0 && this.suggests.length > 0) {
              Column() {
                Text(`穴 ${this.suggestFor + 1} · 联想候选`).fontSize(11).fontColor(TEXT_SUB).width('100%')
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.suggests, (s: string) => {
                    Text(s)
                      .fontSize(13).fontColor(INK)
                      .backgroundColor(PAPER).borderColor(LINE).borderWidth(1)
                      .borderRadius(12).padding({ left: 10, right: 10, top: 3, bottom: 3 })
                      .margin({ right: 6, bottom: 4 })
                      .onClick(() => {
                        const k = this.suggestFor;
                        if (k < 0 || k >= this.points.length) {
                          return;
                        }
                        const arr = this.clonePoints();
                        const np = NATIONAL_INDEX[s];
                        arr[k].name = s;
                        if (np !== undefined) {
                          arr[k].code = np.code;
                          arr[k].mer = np.mer;
                        }
                        this.points = arr;
                        this.suggestFor = -1;
                        this.suggests = [];
                      })
                  }, (s: string) => s)
                }.width('100%')
              }
              .width('100%').padding(8).backgroundColor(CARD).borderRadius(8).margin({ bottom: 8 })
              .alignItems(HorizontalAlign.Start)
            }

            ForEach(this.points, (p: CasePoint, i: number) => {
              Column() {
                Row() {
                  Text(`穴 ${i + 1}`).fontSize(13).fontColor(TEXT_SUB).layoutWeight(1)
                  Text('删除').fontSize(13).fontColor(CLAY).onClick(() => {
                    const arr = this.clonePoints(); arr.splice(i, 1); this.points = arr;
                    const ks = this.pointKeys.slice(); ks.splice(i, 1); this.pointKeys = ks;
                  })
                }.width('100%')
                TextInput({ text: p.name, placeholder: '穴名（汉字/全拼/简拼均可）' })
                  .fontSize(15).width('100%').height(40)
                  .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
                  .onChange((v: string) => {
                    // ★ echo 守卫：TextInput({text:}) 程序化更新（点选候选回填/ForEach 重渲染）
                    //   也会触发 onChange —— 不拦住就会把刚回填的 code 重置为空、并再生同名
                    //   候选 chip（自反馈循环；真机实测小海/少海的 SI8/HT3 被清掉）。
                    const cur = this.points[i];
                    if (cur !== undefined && cur.name === v) {
                      return;
                    }
                    const arr = this.clonePoints();
                    arr[i].name = v;
                    arr[i].code = '';
                    arr[i].mer = 'EX';
                    // 国标表规范名解析：唯一精确命中即回填 code/mer
                    const res = resolvePointName(v, NATIONAL_NAMES);
                    if (res.resolved) {
                      const np = NATIONAL_INDEX[res.name];
                      if (np !== undefined) {
                        arr[i].name = np.name;
                        arr[i].code = np.code;
                        arr[i].mer = np.mer;
                      }
                      this.suggestFor = -1;
                      this.suggests = [];
                    } else if (this.pointMetaByName(v) !== undefined) {
                      // ★ 汉字规范名直查（与桌面 CaseForm pointMeta 同口径）：
                      //   resolvePointName 对纯汉字故意不解析（只认拉丁拼音），
                      //   但用户直接打「阴陵泉」这种标准名必须能回填 SP9 —— 2026-12-05 真机缺口。
                      const np = this.pointMetaByName(v)!;
                      arr[i].name = np.name;
                      arr[i].code = np.code;
                      arr[i].mer = np.mer;
                      this.suggestFor = -1;
                      this.suggests = [];
                    } else if (v.trim() !== '') {
                      // 联想候选：汉字包含 / 全拼 / 简拼（与桌面 CaseForm 同源 point-search）
                      this.suggests = searchPoints(v, NATIONAL_NAMES, 6);
                      this.suggestFor = this.suggests.length > 0 ? i : -1;
                    } else {
                      this.suggestFor = -1;
                      this.suggests = [];
                    }
                    this.points = arr;
                  })
                Text(p.code === '' ? '（输入规范穴名后自动解析国标码）' : `${p.code} · ${this.merName(p.mer)}`)
                  .fontSize(12).fontColor(TEXT_SUB).width('100%').margin({ bottom: 4 })
                Row() {
                  ForEach(ROLES, (role: string) => {
                    Text(role)
                      .fontSize(13)
                      .fontColor(p.role === role ? Color.White : TEXT_MAIN)
                      .backgroundColor(p.role === role ? INK : CARD)
                      .borderRadius(12).padding({ left: 10, right: 10, top: 3, bottom: 3 })
                      .margin({ right: 6 })
                      .onClick(() => {
                        const arr = this.clonePoints(); arr[i].role = role; this.points = arr;
                      })
                  }, (role: string) => role + (p.role === role ? '·on' : ''))
                }.width('100%')
                TextInput({ text: p.rationale, placeholder: '方义（归经与配穴依据）' })
                  .fontSize(14).width('100%').height(36)
                  .backgroundColor(CARD).borderColor(LINE).borderRadius(6)
                  .margin({ top: 4 })
                  .onChange((v: string) => {
                    const arr = this.clonePoints();
                    if (arr[i].rationale === v) {
                      return;
                    }
                    arr[i].rationale = v; this.points = arr;
                  })
              }
              .width('100%').padding(8).backgroundColor(CARD).borderRadius(8).margin({ bottom: 8 })
              .alignItems(HorizontalAlign.Start)
            }, (p: CasePoint, i: number) => this.pointRowKey(p, i))
            Text('+ 添加穴位').fontSize(14).fontColor(INK).padding(8).onClick(() => {
              const row: CasePoint = { name: '', code: '', mer: 'EX', role: '配穴', rationale: '' };
              this.points = this.points.concat([row]);
              this.pointKeys = this.pointKeys.concat([this.nextKey('p')]);
            })
            this.Chips({ label: '配穴法', options: COMBOS, selected: this.doc.rx.combos, onToggle: (v: string) => {
              const d = this.doc; d.rx.combos = this.toggleIn(d.rx.combos, v); this.doc = this.cloneDoc(d);
            } })
          }

          if (this.step === 4) {
            // ===== 第 5 步：操作（op）+ 附图
            this.Head({ n: 4, title: '操作' })
            this.Picker({ label: '体位', options: POSITIONS, current: this.doc.op.position, onPick: (v: string) => {
              const d = this.doc; d.op.position = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '补泻手法', options: TECHS, selected: this.doc.op.techniques, onToggle: (v: string) => {
              const d = this.doc; d.op.techniques = this.toggleIn(d.op.techniques, v); this.doc = this.cloneDoc(d);
            } })
            Row() {
              Text('留针(分)').fontSize(13).fontColor(TEXT_MAIN).layoutWeight(1)
              Counter() {
                Text(String(this.doc.op.retention))
              }
              .onInc(() => {
                const d = this.doc;
                d.op.retention = Math.min(180, d.op.retention + 5); this.doc = this.cloneDoc(d);
              })
              .onDec(() => {
                const d = this.doc;
                d.op.retention = Math.max(0, d.op.retention - 5); this.doc = this.cloneDoc(d);
              })
            }.width('100%').margin({ bottom: 8 })
            Row() {
              Text('行针(轮)').fontSize(13).fontColor(TEXT_MAIN).layoutWeight(1)
              Counter() {
                Text(String(this.doc.op.rounds))
              }
              .onInc(() => {
                const d = this.doc;
                d.op.rounds = Math.min(20, d.op.rounds + 1); this.doc = this.cloneDoc(d);
              })
              .onDec(() => {
                const d = this.doc;
                d.op.rounds = Math.max(0, d.op.rounds - 1); this.doc = this.cloneDoc(d);
              })
            }.width('100%').margin({ bottom: 8 })
            this.Picker({ label: '灸法', options: MOXA, current: this.doc.op.moxa, onPick: (v: string) => {
              const d = this.doc; d.op.moxa = v; this.doc = this.cloneDoc(d);
            } })
            if (this.doc.op.moxa !== '无') {
              this.Field({ label: '灸量', text: this.doc.op.moxaDose, placeholder: '如 每穴 10 分钟', onChange: (v: string) => {
                const d = this.doc; d.op.moxaDose = v; this.doc = this.cloneDoc(d);
              } })
              this.Chips({ label: '灸感', options: MOXA_FEEL, selected: this.doc.op.moxaFeel, onToggle: (v: string) => {
                const d = this.doc; d.op.moxaFeel = this.toggleIn(d.op.moxaFeel, v); this.doc = this.cloneDoc(d);
              } })
            }
            this.Chips({ label: '其他疗法', options: OTHERS, selected: this.doc.op.others, onToggle: (v: string) => {
              const d = this.doc; d.op.others = this.toggleIn(d.op.others, v); this.doc = this.cloneDoc(d);
            } })
            if (this.doc.op.others.length > 0) {
              this.Field({ label: '其他说明', text: this.doc.op.otherNote, placeholder: '可空', onChange: (v: string) => {
                const d = this.doc; d.op.otherNote = v; this.doc = this.cloneDoc(d);
              } })
            }
            this.Field({ label: '意外/晕针', text: this.doc.op.incident, placeholder: '无 / 描述', onChange: (v: string) => {
              const d = this.doc; d.op.incident = v; this.doc = this.cloneDoc(d);
            } })

            this.Head({ n: 4, title: '附图（建篇后可加）' })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.photos, (p: CasePhoto, i: number) => {
                Column() {
                  Text(p.entry.substring(p.entry.lastIndexOf('/') + 1))
                    .fontSize(11).fontColor(TEXT_MAIN).maxLines(1)
                  TextInput({ text: p.caption, placeholder: '图注（舌象 / 局部 / 操作…）' })
                    .fontSize(12).width('100%').height(32)
                    .backgroundColor(PAPER).borderColor(LINE).borderRadius(6)
                    .margin({ top: 2 })
                    .onChange((v: string) => {
                      const arr = this.photos.slice();
                      if (arr[i].caption === v) {
                        return;
                      }
                      arr[i].caption = v;
                      this.photos = arr;
                      this.doc.photos = arr;
                    })
                  Row() {
                    Text('摘除（不删包内文件）').fontSize(11).fontColor(CLAY).onClick(() => {
                      // 铁律：删除只摘引用，包内 index_files/ 文件保留
                      const arr = this.photos.slice(); arr.splice(i, 1); this.photos = arr;
                      this.doc.photos = arr;
                    })
                  }.width('100%').margin({ top: 2 })
                }
                .padding(6).backgroundColor(CARD).borderRadius(6).margin(4)
                .alignItems(HorizontalAlign.Start)
              }, (p: CasePhoto) => p.entry)
            }.width('100%')
            Text('+ 添加附图').fontSize(14).fontColor(INK).padding(8).onClick(() => this.addPhoto())
          }

          if (this.step === 5) {
            // ===== 第 6 步：疗效（out + plan）
            this.Head({ n: 5, title: '疗效' })
            Row() {
              Text('VAS 针前').fontSize(13).fontColor(TEXT_MAIN).layoutWeight(1)
              Counter() {
                Text(String(this.doc.out.before))
              }
              .onInc(() => {
                const d = this.doc;
                d.out.before = Math.min(10, d.out.before + 1); this.doc = this.cloneDoc(d);
              })
              .onDec(() => {
                const d = this.doc;
                d.out.before = Math.max(0, d.out.before - 1); this.doc = this.cloneDoc(d);
              })
            }.width('100%').margin({ bottom: 8 })
            Row() {
              Text('VAS 针后').fontSize(13).fontColor(TEXT_MAIN).layoutWeight(1)
              Counter() {
                Text(String(this.doc.out.after))
              }
              .onInc(() => {
                const d = this.doc;
                d.out.after = Math.min(10, d.out.after + 1); this.doc = this.cloneDoc(d);
              })
              .onDec(() => {
                const d = this.doc;
                d.out.after = Math.max(0, d.out.after - 1); this.doc = this.cloneDoc(d);
              })
            }.width('100%').margin({ bottom: 8 })
            this.Area({ label: '察经变化', text: this.doc.out.examChange, placeholder: '针后阳性反应的变化', onChange: (v: string) => {
              const d = this.doc; d.out.examChange = v; this.doc = this.cloneDoc(d);
            } })
            this.Head({ n: 5, title: '医嘱与计划' })
            this.Picker({ label: '频次', options: FREQ, current: this.doc.plan.freq, onPick: (v: string) => {
              const d = this.doc; d.plan.freq = v; this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '疗程', text: this.doc.plan.course, placeholder: '如 10次/疗程', onChange: (v: string) => {
              const d = this.doc; d.plan.course = v; this.doc = this.cloneDoc(d);
            } })
            this.Chips({ label: '医嘱', options: ADVICE, selected: this.doc.plan.advice, onToggle: (v: string) => {
              const d = this.doc; d.plan.advice = this.toggleIn(d.plan.advice, v); this.doc = this.cloneDoc(d);
            } })
            this.Field({ label: '医嘱补充', text: this.doc.plan.adviceNote, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.plan.adviceNote = v; this.doc = this.cloneDoc(d);
            } })
            this.Area({ label: '下次重点', text: this.doc.plan.nextFocus, placeholder: '可空', onChange: (v: string) => {
              const d = this.doc; d.plan.nextFocus = v; this.doc = this.cloneDoc(d);
            } })
          }

          Text('　').height(24)
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
      // 内容比视口短时 Scroll 默认把子组件**垂直居中** ⇒ 步骤条与正文之间出现大片空白
      // （2026-12-05 真机：处方/操作页标题被顶到屏幕正中）。强制顶对齐。
      .align(Alignment.Top)

      this.NavBar()
    }
    .width('100%').height('100%')
    .backgroundColor(PAPER)
  }
}
