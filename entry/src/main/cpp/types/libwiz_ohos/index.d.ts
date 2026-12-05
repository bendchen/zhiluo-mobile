// wiz-ohos NAPI 模块的类型声明。
// ArkTS 侧：import wiz from 'libwiz_ohos.so'; wiz.wizCall(method, argsJson)
// ⚠️ 与 ohos/src/lib.rs 的 init_exports 保持一致：只暴露 2 个方法，wiz_free 不进 JS。
export const wizCall: (method: string, argsJson: string) => string;
export const wizBlob: (guid: string, path: string) => ArrayBuffer;
