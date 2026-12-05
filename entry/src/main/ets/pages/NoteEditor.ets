// 笔记编辑页（V3.11 写路径，2026-12-02）：新建 + 编辑正文（Markdown 源码）。
// 判据全在 core：save_note_source / create_note（写三律/清单事务/索引增量在 library.rs）。
// 保存成功后触发 obj_sync 上行（同一判定表，与桌面互不特殊）。
import router from '@ohos.router';
import { BridgeResult, WizBridge, emptyArgs } from '../common/Bridge';
import { PAPER, INK, CLAY, TEXT_MAIN, TEXT_SUB, LINE, CARD, ErrorText } from '../common/Models';

interface EditorParams {
  mode: string;      // 'edit' | 'create'
  guid: string;      // edit 必填
  title: string;     // 页头显示
  location: string;  // create 用
}

@Entry
@Component
struct NoteEditor {
  @State mode: string = 'edit';
  @State guid: string = '';
  @State noteTitle: string = '';
  @State location: string = '';
  @State body: string = '';
  @State newTitle: string = '';
  @State newLocation: string = '';
  @State loaded: boolean = false;
  @State busy: boolean = false;
  @State errText: string = '';
  @State okText: string = '';
  private dirty: boolean = false;

  onPageShow(): void {
    if (this.loaded) {
      return;
    }
    const p = router.getParams() as EditorParams;
    if (p !== undefined && p !== null) {
      this.mode = p.mode;
      this.guid = p.guid;
      this.noteTitle = p.title;
      this.location = p.location;
      this.newTitle = p.title;
      this.newLocation = p.location;
    }
    if (this.mode === 'edit' && this.guid !== '') {
      this.loadSource();
    } else {
      this.loaded = true;
    }
  }

  private loadSource(): void {
    const args: Record<string, string> = { 'guid': this.guid };
    const r = WizBridge.call('note_source', args);
    if (!r.ok) {
      this.errText = ErrorText.title(r.code) + ' · ' + r.code + '：' + r.message;
      this.loaded = true;
      return;
    }
    const d = r.data as Record<string, string>;
    this.body = d.text !== undefined ? d.text : '';
    this.loaded = true;
  }

  /// 保存正文。edit → save_note_source；create → create_note（title/location/md）。
  private save(): void {
    if (this.busy) {
      return;
    }
    if (this.mode === 'create' && this.newTitle.trim() === '') {
      this.errText = '请先填写标题';
      return;
    }
    this.busy = true;
    this.errText = '';
    this.okText = '';
    let r: BridgeResult;
    if (this.mode === 'edit') {
      const args: Record<string, string> = { 'guid': this.guid, 'text': this.body };
      r = WizBridge.call('save_note_source', args);
    } else {
      const args: Record<string, string> = {
        'title': this.newTitle.trim(),
        'location': this.newLocation.trim(),
        'md': this.body,
      };
      r = WizBridge.call('create_note', args);
    }
    if (!r.ok) {
      this.busy = false;
      this.errText = ErrorText.title(r.code) + ' · ' + r.code + '：' + r.message;
      return;
    }
    this.dirty = false;
    this.uplink();
  }

  /// 写后上行：obj_sync 全量（A→fold→B→相位 C）。失败不阻断（本地已落盘，
  /// 下次手动同步会补上行），只提示。
  private uplink(): void {
    const r = WizBridge.call('obj_sync', emptyArgs());
    this.busy = false;
    if (!r.ok) {
      this.okText = '已保存到本机；上行未完成：' + ErrorText.title(r.code) + ' · ' + r.code;
      return;
    }
    this.okText = '已保存并上行云端';
    // 让 Index 在返回后刷新列表/书架
    AppStorage.setOrCreate('zhiluo_library_dirty', Date.now());
    setTimeout(() => {
      router.back();
    }, 600);
  }

  build() {
    Column() {
      // 页头
      Row() {
        Text('返回').fontSize(16).fontColor(INK).onClick(() => {
          router.back();
        })
        Blank()
        Text(this.mode === 'edit' ? '编辑正文' : '新建笔记')
          .fontSize(18).fontWeight(FontWeight.Bold).fontColor(TEXT_MAIN)
        Blank()
        Text('保存').fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium)
          .onClick(() => this.save())
      }
      .width('100%').padding({ left: 16, right: 16, top: 12, bottom: 8 })

      if (this.errText !== '') {
        Text(this.errText).fontSize(13).fontColor(CLAY)
          .width('100%').padding({ left: 16, right: 16, bottom: 4 })
      }
      if (this.okText !== '') {
        Text(this.okText).fontSize(13).fontColor(INK)
          .width('100%').padding({ left: 16, right: 16, bottom: 4 })
      }

      if (this.mode === 'create') {
        Column() {
          Text('标题').fontSize(12).fontColor(TEXT_SUB).width('100%')
          TextInput({ text: this.newTitle, placeholder: '笔记标题' })
            .fontSize(15).width('100%').height(42)
            .backgroundColor(CARD).borderColor(LINE)
            .onChange((v: string) => { this.newTitle = v; })
          Text('目录（如 /针灸病例/张三/ 或 /）').fontSize(12).fontColor(TEXT_SUB)
            .width('100%').margin({ top: 6 })
          TextInput({ text: this.newLocation, placeholder: '/' })
            .fontSize(15).width('100%').height(42)
            .backgroundColor(CARD).borderColor(LINE)
            .onChange((v: string) => { this.newLocation = v; })
        }
        .width('100%').padding({ left: 16, right: 16, top: 4, bottom: 8 })
      } else {
        Text(this.noteTitle).fontSize(15).fontWeight(FontWeight.Medium).fontColor(TEXT_MAIN)
          .width('100%').padding({ left: 16, right: 16, bottom: 6 })
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      TextArea({ text: this.body, placeholder: this.loaded ? '正文（Markdown）' : '正在读取…' })
        .fontSize(15).width('100%').layoutWeight(1)
        .backgroundColor(Color.White).padding(12)
        .onChange((v: string) => { this.body = v; this.dirty = true; })
        .enabled(this.loaded && !this.busy)
    }
    .width('100%').height('100%')
    .backgroundColor(PAPER)
  }
}
