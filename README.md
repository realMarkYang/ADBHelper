<p align="center">
  <img src="./asset/ADBHelper.png" alt="ADBHelper" width="660">
</p>

# ADBHelper

Windows x64 原生ADB快速安装工具，使用 Odin、Win32 和 ADB。推荐 Windows 10/11 x64。

## 使用

运行 `build\release\ADBHelper.exe`。测试电脑无需安装 Odin 或 Android SDK。首次运行会把工具解包到当前用户目录。

1. 手机开启 USB 调试，使用支持数据传输的 USB 线连接，解锁并同意授权。Windows 可能需要设备厂商的 USB 驱动。
2. 核对 设备列表中的型号和序列号。列表约每两秒刷新一次，安装或录制时锁定目标。
3. 拖入单个 APK 或点 选择安装包。选择后使用 `adb -s SERIAL install --no-streaming -r APK_PATH` 先传输再覆盖安装，保留数据。界面显示实际等待时间，手机可能没有弹窗。取消安装 可停止本次 ADB 客户端，若手机已开始安装，请先确认结果再重试。签名不一致、版本过低时不会自动卸载。
4. 日志筛选 默认选择 全部应用，采集全部日志。展开下拉框时只查询当前手机的前台应用，最多显示一个包名。切换应用后重新展开即可刷新，原包不再位于前台时恢复全部采集。选回 全部应用 可取消过滤。切换设备或重启后恢复默认。每次开始前重新查询当前用户下的应用 UID。过滤模式保留 main、system 和 crash 缓冲区中该 UID 的记录。其他 UID 代写的崩溃信息可能遗漏，共用 UID 的应用可能混入。
5. 开始采集 在包名验证通过后开始写入新日志。使用手机当前时间作为 logcat -T 起点，不回放历史缓冲，也不清空手机日志。每秒有新数据时刷盘。停止采集 停止采集，写完管道中剩余数据并关闭文件。
6. 保存成功后，点击 日志路径即可在资源管理器中选中日志文件。日志目录 打开 `%LOCALAPPDATA%\AndroidTestTool\Logs`。生成日志后，可在录制中或结束后定位本次运行最近一次创建的日志。若文件已移动或删除，则打开日志目录。文件名含型号、UTC 时间和防重名序号。日志可能包含敏感信息，分享前请检查。录制不会自动轮转，长时间使用请关注磁盘空间。
7. 截屏 将所选手机的屏幕保存为 PNG，录制日志期间也可截屏。截图目录 直接打开 `%LOCALAPPDATA%\AndroidTestTool\Image`，不选中文件。
8. 点击“开始录屏”录制无声 MP4，最长 180 秒。点击“停止录屏”提前结束，视频自动保存到 %LOCALAPPDATA%\AndroidTestTool\Video，点击“视频目录”打开。下载并检查成功后才删除手机临时视频。 “原生码率”默认不勾选，以约 650 kbps 录制。勾选后使用 ADB 的默认码率。两种模式均使用设备默认分辨率。
9. 连接或切换设备时自动读取当前安卓用户的“显示触点”设置。仅手动勾选或取消勾选才会修改手机，录屏、断开和退出均不改动。查询失败时可点击“重新查询”。
10. 底部状态栏以灰色表示未连接、绿色表示已连接或操作成功、橙黄色表示异常，并显示原因。

不清空日志，不修改 PATH，不执行 kill-server。关窗会终止本工具的 ADB 客户端。若安装期间退出，请在设备上确认最终结果。

## 构建

本机验证使用 Odin `dev-2026-12-nightly:709b1cf` 和 Windows x64 工具链。在项目根目录运行。

| 命令 | 输出 |
| --- | --- |
| `odin run .` | 编译并启动 Debug 版 |
| `odin run . -- debug` | `build\debug\ADBHelper.exe` |
| `odin run . -- release` | `build\release\ADBHelper.exe` |
| `odin run . -- debug external` | `build\debug-external\ADBHelper.exe` |
| `odin run . -- release external` | `build\release-external\ADBHelper.exe` |

构建入口为 `first.odin`。默认编译并启动内嵌 ADB 的 Debug 版，控制台显示运行日志。显式指定构建模式时只编译，不启动。应用源码在 `src/`，可用 `odin check src` 单独检查。

Debug 控制台按电脑本地时间（HH:mm:ss.SSS）记录操作。观察 `[task]` 可追踪安装、包名查询和 logcat 命令，`[scan]` 是后台设备扫描。每次执行显示命令、退出码和耗时，设备列表仅在变化时打印。手机日志正文写入日志文件。分享控制台输出前请检查设备序列号、包名和本地路径。

### ADB 准备与分发

嵌入构建使用 Platform-Tools 32.0.0，ADB 1.0.41

主程序为 x64。该版官方 ADB 和两个 DLL 为 x86，依赖 Windows 的 WoW64、UCRT、WinUSB 等系统组件。已用 objdump 检查导入表，并用这三份二进制文件运行设备枚举。更换版本时需重新检查依赖、许可和版本目录。

`#load` 嵌入这五个文件。首次启动先写入独立暂存目录，再整体重命名为 `%LOCALAPPDATA%\AndroidTestTool\platform-tools-32.0.0-8006631`。启动时逐字节核对，发现不一致会停止调用。修复时先退出程序，重命名该版本目录再重启，保留 Logs 目录。

## 自动更新

版本号和更新地址统一写在项目根目录的 `UPDATE`，格式为 INI：

```ini
[update]
version = 0.1.1.2
base_url = https://updates.example.com/adbhelper
```

`base_url` 是服务器上存放 `latest.json` 和新版 EXE 的目录地址。留空时，普通构建不会检查更新。配置在构建时嵌入 EXE，改配置后需要重新构建客户端。

### 本地联调

1. 在旧版的 `UPDATE` 中把 `base_url` 设为 `http://127.0.0.1:8000`，运行 `odin run . -- release`，将旧版 EXE 复制到单独的测试目录。
2. 修改代码并提高 `UPDATE` 中的版本号，保留同一个地址。运行 `odin run . -- publish`。
3. 把 `build/update` 中的 `ADBHelper.exe` 和 `latest.json` 复制到服务器目录，在该目录运行 `python -m http.server 8000 --bind 127.0.0.1`。
4. 启动测试目录中的旧版，确认更新并检查重启后的版本号。保留一份原始旧版 EXE，方便重复测试。

此前按带版本号文件名下载的客户端需要先手动换成支持固定文件名的构建。

### 正式发布

在 `UPDATE` 中填好 HTTP 或 HTTPS 地址，发新版时修改 `version`，然后运行：

```powershell
odin run . -- publish
```

将 `build/update` 中的 `ADBHelper.exe` 先上传，再上传 `latest.json`。客户端需要先安装配置了相同地址的构建，并能写入安装目录。更新使用 SHA-256 校验文件。HTTP 下清单和文件都以明文传输，校验不能防止两者同时被篡改。
