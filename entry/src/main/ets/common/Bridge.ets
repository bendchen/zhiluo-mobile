// NAPI 桥封装：所有业务代码只经过这里，统一把 {"ok":…} / {"err":…} 拆成结构化结果。
// P2 真机已验（2026-11-06）：import 名必须是 libwiz_ohos.so，nm_modname=wiz_ohos。
import wiz from 'libwiz_ohos.so';

export interface BridgeError {
  code: string;
  message: string;
}

export interface BridgeEnvelope {
  ok?: Object;
  err?: BridgeError;
}

export class BridgeResult {
  ok: boolean = false;
  data: Object = new Object();
  code: string = '';
  message: string = '';
}

export class WizBridge {
  static call(method: string, args: Object): BridgeResult {
    const r: BridgeResult = new BridgeResult();
    try {
      const raw: string = wiz.wizCall(method, JSON.stringify(args));
      const env: BridgeEnvelope = JSON.parse(raw) as BridgeEnvelope;
      const err: BridgeError | undefined = env.err;
      if (err !== undefined) {
        r.ok = false;
        r.code = err.code;
        r.message = err.message;
      } else {
        r.ok = true;
        const data: Object | undefined = env.ok;
        if (data !== undefined) {
          r.data = data;
        }
      }
    } catch (e) {
      r.ok = false;
      r.code = 'BRIDGE_EXCEPTION';
      r.message = '桥调用异常（方法 ' + method + '）';
    }
    return r;
  }

  static blob(guid: string, path: string): ArrayBuffer {
    return wiz.wizBlob(guid, path);
  }
}

export function emptyArgs(): Object {
  return new Object();
}

export function strArgs(items: Record<string, string>): Object {
  return items;
}
