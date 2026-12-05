// S4 骨架：只负责把窗口装起来，不含任何业务逻辑。
// P2 真机验过 NAPI 桥之后，才在这里注入 SecretStore / filesDir / 阅读 Web 组件。
import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';

export default class EntryAbility extends UIAbility {
  /// 「待上行」标记必须在页面构造前注册：页面里的 @StorageLink 先建同名默认值后，
  /// persistProp 就不再从磁盘取值（真机实测）。医师姓名不走这里，改用 preferences 显式读写
  /// （见 `Index.loadDoctorPref` 注释）。
  onCreate(): void {
    PersistentStorage.persistProp<number>('zhiluo_pending_uplink', 0);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        console.error('[知络] loadContent failed: ' + JSON.stringify(err));
      }
    });
  }
}
