# PaperTodo Android 伴侣端

当前产品版本与 Windows 统一为 0.0.4，源码版本为 0.0.4+11。`+11` 是 Android 内部安装编号，继续递增以支持覆盖升级；测试包保留 `-dev` 或 `-validation` 标记。支持离线待办与笔记、书签/列表/简洁卡片浏览、WebDAV/S3/独立服务同步、桌面待办小部件、纸片导入导出与到期提醒。手机界面目前以中文为主，固定浅色；原生小部件支持系统深浅色。

## 使用与数据保护

本仓库发布的 PaperTodo 使用独立应用 ID `com.zzzzzzzzzyh.papertodo` 和发布证书，可与原版并存。两个应用保留各自的本机数据和桌面组件。需要迁移纸片时，在原版导出备份，再到本应用导入。同步连接需单独设置。

首次进入后在设置中配置与 Windows 相同的远端位置。同步文件仅包含纸片、待办和删除记录，不包含密码或桌面几何。“打开应用时同步”和“修改内容后同步”默认开启，分别控制启动或回到前台、内容编辑及组件勾选触发的同步。关闭它们仍保留定时同步和手动刷新。前台默认每 5 分钟检查一次，可设为 30～3600 秒。支持 ETag 条件请求时，同一会话中可跳过未变化文件的下载。后台默认每 15 分钟同步，可设为 15～120 分钟，实际执行时间由 Android 系统调度。

书签和卡片模式均可点击左上角打开纸片目录，拖动纸片右侧手柄排序。顺序自动保存，开启同步后可同步到其他设备。

从系统桌面的小部件列表添加“PaperTodo 待办”。勾选操作先持久化，随后由后台任务写入本地数据并同步；离线操作也会保留。点击组件顶部的切换按钮，或在应用设置中打开“桌面组件关联纸片”，可从系统桌面多次添加组件，并为每个组件单独选择全部待办、单张待办纸片或笔记预览，也可调整配色和背景不透明度。笔记只读，最多预览前 600 个字符。点击标题打开应用。点刷新时短暂转圈表示已收到请求，同步结果以应用内状态为准。

截止时间面板使用内嵌中文月历与 24 小时时分滚轮。展开月历后可翻月、直接跳转年份和月份，或回到今天；今天以描边标记，所选日期显示蓝底。选好日期后点击“选择时间”返回滚轮，原时分保持不变。底部摘要与保存按钮固定，小屏或大字体下可滚动浏览；点击保存后应用选择，关闭面板则取消。

开启系统通知权限后可接收到期提醒。提醒由原生闹钟调度，重启、时区/时间变化后重新安排；不申请精确闹钟权限，系统休眠、强行停止、厂商后台限制可能延迟或阻止执行。强行停止后需重新打开应用。

本地主文件保存使用串行队列、跨引擎锁、原子替换和验证过的备份。主文件损坏时保留原文件；存在有效备份则恢复并提示，否则显示读取失败，停止写入并允许重试。

读取失败页也可以从外部纸片备份恢复。选择有效文件并确认后，当前主文件和备份会另存保留，再恢复所选纸片；同步连接需要重新配置。

设置中的“导出纸片”通过系统文件选择器保存内容备份，不导出同步密码；“导入纸片”按同步规则合并。更换安装签名或卸载前先导出并确认备份能读取。导入不是对当前数据的强制历史回滚。

## 构建与签名

使用 Flutter 3.44.4 / Dart 3.12.2、Java 17、Android SDK。普通开发包使用独立包名 `com.zzzzzzzzzyh.papertodo.dev`，不会覆盖正式应用的数据：

```powershell
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub
```

正式构建必须配置已有的正式证书。复制 `android/key.properties.example` 为被 Git 忽略的 `android/key.properties`，或设置以下环境变量：

- `PAPERTODO_KEYSTORE_PATH`：证书完整路径。
- `PAPERTODO_KEY_ALIAS`：证书别名。
- `PAPERTODO_KEYSTORE_PASSWORD`、`PAPERTODO_KEY_PASSWORD`：密码。

```powershell
flutter build apk --release --no-pub
```

缺失正式签名时构建会失败，绝不自动回退到调试证书。CI 的显式 `-PpapertodoUnsignedValidation=true` 仅验证 Release 编译，产物不能交付安装。GitHub 发布读取 `PAPERTODO_KEYSTORE_BASE64` 等同名 repository secrets，也兼容迁移仓库已有的 `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEY_ALIAS`、`ANDROID_STORE_PASSWORD`、`ANDROID_KEY_PASSWORD`；任何 keystore、密码、`key.properties` 不得提交。

需要在真机测试 AOT 后台入口时，可显式使用 `-PpapertodoReleaseValidation=true`。它采用 `.dev` 独立包名、调试证书和 `-validation` 版本后缀，仅用于验证，不能发布为正式包。

旧 0.0.1 APK 使用调试签名。若正式证书不同，不能直接覆盖安装，也不能先卸载而丢数据。可在持有原调试证书的环境显式构建迁移版本：

```powershell
$env:ORG_GRADLE_PROJECT_papertodoLegacyMigration = 'true'
flutter build apk --release --no-pub
Remove-Item Env:ORG_GRADLE_PROJECT_papertodoLegacyMigration
```

先用 `apksigner verify --print-certs` 确认迁移包与已安装旧包签名相同，再覆盖安装并导出备份。确认备份后由用户决定卸载旧签名应用、安装正式版并导入。迁移包必须标注“旧证书迁移包”，不作为正式 Release 资产。

## 回归验证

- `test/sync_reliability_test.dart`：保存/恢复、字段保留、引用身份、上传失败、凭据隔离、删除和冲突。
- `test/widget_test.dart`：实际首页读取与损坏文件界面；这不是 Android 桌面小部件测试。
- `src/androidTest/.../CompanionTestRunner.kt`：仅允许 `.integration` 自动化专用应用，运行实际原生队列和 Dart 后台入口。普通 `.dev` 新版试用端可能存有真实内容，禁止在其中注入验收样例。
- 自动化包显式使用 `-PpapertodoAutomationTest=true` 构建，显示为“PaperTodo 自动化测试”；它的样例、地址与 Token 不得交给用户继续使用。
- `test/custom_connection_test.dart`：验证旧服务端公开 `/ping` 时错误 Token 仍被拒绝，登录 HTML 页面不会被误认为有效同步数据。
- 仓库 `tests/phone_sync_server.py` 提供仅监听本机的测试服务，主动制造一次 ETag 冲突；配合 `adb reverse` 和隔离测试包使用。严禁用用户的真实数据目录运行故障测试。

正式交付前仍需在目标手机验证系统桌面排版、通知权限拒绝/恢复、熄屏/省电/重启及升级保留数据。代码测试通过不等于所有厂商后台策略都已验收。
