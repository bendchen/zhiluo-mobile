构建时把 src-tauri/target/aarch64-unknown-linux-ohos/release/libwiz_ohos.so
拷到本目录（文件名保持 libwiz_ohos.so）。
ArkTS 侧 import wiz from 'libwiz_ohos.so'。
⚠️ P2 真机验证未做：NAPI 注册走 .init_array，需确认加载器确实调用。
