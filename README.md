# 知络 · 鸿蒙端（zhiluo-mobile）

知络（ZhiLuo）的 HarmonyOS 客户端——一个面向个人针灸病例和通用笔记的**知识库**，支持向导式病例编辑与打印。

与桌面端共享同一 Rust 核心（`zhiluo/src-tauri`），交叉编译为 `libwiz_ohos.so` 后通过 NAPI 桥接，ArkTS 侧只做 UI 与交互。

## 功能

- 笔记库浏览与阅读（对接桌面端「一篇笔记 = 一个目录」的库格式）
- 病例结构化编辑（13 节结构 + 穴位表 + 拼音检索）
- 对象存储云同步（S3 兼容，密钥只在运行时输入，不落盘）
- 笔记图片查看、打印导出

## 目录结构

```
harmony/
├── AppScope/                  # 应用级配置（bundleName、图标）
├── entry/
│   ├── libs/arm64-v8a/        # libwiz_ohos.so（构建时从 src-tauri 拷入，不入库）
│   └── src/main/
│       ├── ets/
│       │   ├── common/        # Bridge（NAPI 桥）、Models、StorageDir
│       │   ├── case/          # 病例数据模型、字典、穴位表（生成勿手改）
│       │   ├── entryability/  # EntryAbility
│       │   └── pages/         # Index（主页/设置）、CaseEditor、NoteEditor
│       ├── cpp/types/         # so 的 d.ts 声明
│       └── resources/         # 图标、文案
├── build-profile.json5        # 工程/签名配置
└── hvigor/                    # hvigor 版本配置
```

## 构建环境

- DevEco Studio 26（hvigor 6.x，modelVersion 6.0.0，API 26）

- Rust 侧交叉编译（首次构建）：
  
  ```bash
  # 在 zhiluo/src-tauri 中
  cargo build --target aarch64-unknown-linux-ohos --release
  # 将产物拷入：
  #   harmony/entry/libs/arm64-v8a/libwiz_ohos.so
  ```

- 用 DevEco Studio 打开 `harmony/` 目录，配置调试签名（File → Signing Configs，自动签名即可），构建产物为 `entry-default-signed.hap`，`hdc app install -r` 安装到真机。

> 首次构建：`build-profile.json5`（含签名配置）不入库，先执行
> `cp build-profile.json5.example build-profile.json5`，再在 DevEco 中配置自动签名。

## 权限说明

应用仅申请 4 项权限，均为核心功能所必需：

| 权限                                        | 用途                 |
| ----------------------------------------- | ------------------ |
| `ohos.permission.INTERNET`                | 云同步下行              |
| `ohos.permission.GET_NETWORK_INFO`        | 「使用流量下载」开关判断网络类型   |
| `ohos.permission.FILE_ACCESS_PERSIST`     | 首启选择外部笔记目录后持久化读写授权 |
| `ohos.permission.KEEP_BACKGROUND_RUNNING` | 下载期间长时任务保活         |

## 隐私说明

- **无遥测、无埋点、不上传任何数据**：所有笔记、病例、图片均存储在用户选择的本地目录。
- 云同步仅在用户自行配置对象存储（endpoint / bucket / AK / SK）后启用；**Secret Key 只在运行时输入，不写入任何配置文件，用完即清**。
- 病例数据（患者姓名、医师姓名等）仅保存在设备本地。
