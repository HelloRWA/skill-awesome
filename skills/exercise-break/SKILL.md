---
name: exercise-break
description: 在 macOS 上开启和管理久坐锻炼提醒：每 30 分钟显示 2 分钟全屏倒计时，检测到会议、微信语音、麦克风、摄像头、直播或录屏软件活动则顺延。用于安装、暂停、恢复、预览、调整、诊断或卸载；不支持 Windows/Linux，也不是安全锁屏或密码锁。
---

# Exercise Break

通过独立的 `launchd` 用户服务运行，不依赖 Cindy 会话保持开启。默认配置：

- 每 30 分钟尝试一次，全屏倒计时 120 秒。
- 检测到任何应用正在使用麦克风、微信正在语音/视频通话、任一摄像头正在采集、会议软件正在播放声音，或常见直播/录屏软件正在运行时，顺延 5 分钟。
- 屏幕锁定、显示器休眠或不在本地图形会话时不弹窗，1 分钟后重试。
- 倒计时期间会议或麦克风开始活动，窗口自动结束并顺延。
- 倒计时正常结束后才计算下一个 30 分钟；被提前退出则顺延 5 分钟，避免连续弹窗。

会议判断基于 CoreAudio 活动、CoreMediaIO 摄像头状态和应用身份，不读取会议内容、不录音、不读取摄像头画面，也不查询日历。微信只在使用麦克风时按通话跳过，避免把播放语音消息误判为通话。

macOS 没有公开的统一“某应用正在录屏/推流”接口，因此直播/录屏采用保守规则：OBS、Screen Studio、QuickTime Player、抖音/小红书直播伴侣、ScreenFlow、Camtasia、CleanShot、Loom 等常见软件运行期间就跳过，即使尚未开始录制。用户可通过 `additionalBusyApps` 补充应用。若会议完全静音、没有使用麦克风或摄像头，且不属于已知会议软件，可能无法识别；此时可开启“会议软件运行即跳过”。

## 操作

以下 `scripts/manage.py` 均指本技能目录下的脚本；执行时替换为实际绝对路径。

```bash
# 查看服务、下次提醒时间和当前会议判断
python3 scripts/manage.py status
python3 scripts/manage.py status --json

# 安装或更新，并立即启动（重复执行安全，保留已有配置与计时状态）
python3 scripts/manage.py install

# 调整间隔、时长、会议顺延秒数；install 也可用于更新这些设置
python3 scripts/manage.py install --interval 30 --duration 120 --postpone 300

# 更保守：会议软件只要在运行就跳过（可能因软件闲置而减少提醒）
python3 scripts/manage.py install --skip-if-meeting-app-running

# 这些开关默认开启；仅在用户明确要求放宽时关闭
python3 scripts/manage.py install --no-skip-wechat-voice-call
python3 scripts/manage.py install --no-skip-when-camera-active
python3 scripts/manage.py install --no-skip-when-live-or-recording-app-running

# 补充用户实际使用的直播/录屏软件；可重复传入，按名称或 Bundle ID 匹配
python3 scripts/manage.py install --add-busy-app "eViacam" --add-busy-app "com.example.recorder"

# 只把真实麦克风活动视为忙碌；关闭后微信通话、摄像头和录屏规则仍独立生效
python3 scripts/manage.py install --no-skip-when-microphone-active

# 暂停并关闭当前倒计时；恢复时默认重新计时一个完整间隔
python3 scripts/manage.py pause
python3 scripts/manage.py resume
python3 scripts/manage.py resume --now

# 全屏预览 8 秒，不修改调度状态；执行期间会遮挡屏幕
python3 scripts/manage.py preview --seconds 8

# 仅检测当前音频/会议活动、查看日志
python3 scripts/manage.py check
python3 scripts/manage.py logs --lines 80

# 移除服务；默认保留配置和状态。只有用户明确要求删除数据时才加 --purge
python3 scripts/manage.py uninstall
```

修改设置后无需另行重启，`install` 会重新编译（如有必要）并重启服务。`pause` 也是远程帮用户解除当前遮挡的首选命令；不要通过结束 Cindy 任务来处理。

## 边界与排障

- 这是“锻炼提醒全屏倒计时”，不是不可绕过的安全锁。不提供提前关闭按钮，并拦截常见的 `Cmd+Q/W/M/H` 和 Esc，但用户仍可通过系统强制退出、终端或 `pause` 离开。不要声称它必须等满两分钟才能以任何方式解锁。
- 不要用 `CGSession -suspend` 或系统锁屏实现倒计时：那会要求用户密码，也无法在两分钟后自动恢复。
- 支持当前 macOS 图形会话，编译需要 Xcode 或 Xcode Command Line Tools（`swiftc`）。配置、状态、日志和编译产物位于 `~/Library/Application Support/ExerciseBreak/`。
- 若服务未弹窗，先运行 `status` 和 `logs`，再运行 `check`。手动执行 `preview` 可区分界面问题和调度/会议判断问题。
- 测试调度逻辑时设置 `EXERCISE_BREAK_DATA_DIR` 到临时目录，避免污染真实计时；不要为了测试而把真实服务改成高频弹窗。
- 卸载只移除本技能的 `com.cindy.exercise-break` 服务及其 plist，不修改其他 LaunchAgent，也不删除技能源码。
