<p align="center">
  <img src="./ADBHelper.png" alt="ADBHelper" width="660">
</p>

# ADBHelper

Windows x64 原生ADB快速安装工具，使用 Odin、Win32 和 ADB。推荐 Windows 10/11 x64。

## 使用

运行 `build\release\ADBHelper.exe`。测试电脑无需安装 Odin 或 Android SDK。首次运行会把工具解包到当前用户目录。

1. 手机开启 USB 调试，使用支持数据传输的 USB 线连接，解锁并同意授权。Windows 可能需要设备厂商的 USB 驱动。
2. 核对 Device 中的型号和序列号。列表约每两秒刷新一次，安装或录制时锁定目标。
3. 拖入单个 APK 或点 Browse。选择后使用 `adb -s SERIAL install --no-streaming -r APK_PATH` 先传输再覆盖安装，保留数据。界面显示实际等待时间，手机可能没有弹窗。Cancel 可停止本次 ADB 客户端，若手机已开始安装，请先确认结果再重试。签名不一致、版本过低时不会自动卸载。
4. Package filter 默认选择 All packages，采集全部日志。展开下拉框时只查询当前手机的前台应用，最多显示一个包名。切换应用后重新展开即可刷新，原包不再位于前台时恢复全部采集。选回 All packages 可取消过滤。切换设备或重启后恢复默认。每次开始前重新查询当前用户下的应用 UID。过滤模式保留 main、system 和 crash 缓冲区中该 UID 的记录。其他 UID 代写的崩溃信息可能遗漏，共用 UID 的应用可能混入。
5. Start Recording 在包名验证通过后开始写入新日志。使用手机当前时间作为 logcat -T 起点，不回放历史缓冲，也不清空手机日志。每秒有新数据时刷盘。Stop Recording 停止采集，写完管道中剩余数据并关闭文件。
6. 保存成功后，点击 Log saved 或下方路径即可在资源管理器中选中日志文件。Open Logs Folder 打开 `%LOCALAPPDATA%\AndroidTestTool\Logs`。生成日志后按钮变为 Show in Explorer，可在录制中或结束后定位本次运行最近一次创建的日志。若文件已移动或删除，则打开日志目录。文件名含型号、UTC 时间和防重名序号。日志可能包含敏感信息，分享前请检查。录制不会自动轮转，长时间使用请关注磁盘空间。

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

