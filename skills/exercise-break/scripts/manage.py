#!/usr/bin/env python3
"""Install and manage the macOS exercise-break scheduler."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_CONFIG = {
    "intervalMinutes": 30,
    "durationSeconds": 120,
    "postponeSeconds": 300,
    "checkIntervalSeconds": 15,
    "skipWhenMicrophoneActive": True,
    "skipWeChatVoiceCall": True,
    "skipWhenCameraActive": True,
    "skipWhenLiveOrRecordingAppRunning": True,
    "skipIfMeetingAppRunning": False,
    "additionalBusyApps": [],
    "exerciseSuggestions": [
        "蛙跳 15–20 次",
        "俯卧撑 8–15 个",
        "徒手深蹲 15–20 次",
        "开合跳 30 秒",
        "高抬腿 30 秒",
        "弓步左右各 10 次",
        "平板支撑 30–45 秒",
        "肩颈拉伸与原地快走",
    ],
}

LABEL = os.environ.get("EXERCISE_BREAK_LABEL", "com.cindy.exercise-break")
UID = os.getuid() if hasattr(os, "getuid") else 0
DOMAIN = f"gui/{UID}"
HOME = Path.home()
DATA_DIR = Path(os.environ.get("EXERCISE_BREAK_DATA_DIR", HOME / "Library/Application Support/ExerciseBreak"))
BINARY = DATA_DIR / "exercise-break"
CONFIG = DATA_DIR / "config.json"
STATE = DATA_DIR / "state.json"
LOG_DIR = DATA_DIR / "logs"
LAUNCH_AGENTS = HOME / "Library/LaunchAgents"
PLIST = LAUNCH_AGENTS / f"{LABEL}.plist"
SOURCE = Path(__file__).resolve().with_name("exercise_break.swift")
LAUNCHCTL = shutil.which("launchctl") or "/bin/launchctl"


def iso_now(seconds_offset: float = 0) -> str:
    value = dt.datetime.now(dt.timezone.utc) + dt.timedelta(seconds=seconds_offset)
    return value.isoformat(timespec="seconds").replace("+00:00", "Z")


def read_json(path: Path, fallback: dict) -> dict:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else dict(fallback)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return dict(fallback)


def write_json_atomic(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def run_launchctl(arguments: list[str], check: bool = False) -> subprocess.CompletedProcess:
    result = subprocess.run(
        [LAUNCHCTL, *arguments],
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        message = (result.stderr or result.stdout).strip()
        raise RuntimeError(f"launchctl {' '.join(arguments)} 失败：{message}")
    return result


def service_print() -> tuple[bool, str]:
    result = run_launchctl(["print", f"{DOMAIN}/{LABEL}"])
    return result.returncode == 0, result.stdout + result.stderr


def service_disabled() -> bool:
    result = run_launchctl(["print-disabled", DOMAIN])
    if result.returncode != 0:
        return False
    match = re.search(rf'"{re.escape(LABEL)}"\s*=>\s*([a-z]+)', result.stdout)
    return bool(match and match.group(1) == "disabled")


def stop_service() -> None:
    run_launchctl(["bootout", f"{DOMAIN}/{LABEL}"])
    dismiss_break_windows()


def dismiss_break_windows() -> None:
    """Terminate only this installation's visible break child, not other processes."""
    try:
        output = subprocess.check_output(["/bin/ps", "-axo", "pid=,command="], text=True)
    except (OSError, subprocess.CalledProcessError):
        return
    prefix = f"{BINARY} break"
    for line in output.splitlines():
        line = line.strip()
        if not line:
            continue
        pid_text, _, command = line.partition(" ")
        if command.strip().startswith(prefix):
            try:
                os.kill(int(pid_text), signal.SIGTERM)
            except (ProcessLookupError, ValueError, PermissionError):
                pass


def build_binary() -> None:
    if sys.platform != "darwin":
        raise RuntimeError("这个技能只支持 macOS。")
    if not SOURCE.exists():
        raise RuntimeError(f"找不到 Swift 源码：{SOURCE}")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    fd, temporary_name = tempfile.mkstemp(prefix=".exercise-break-build-", dir=DATA_DIR)
    os.close(fd)
    temporary = Path(temporary_name)
    try:
        result = subprocess.run(
            [
                "swiftc", "-O", str(SOURCE), "-o", str(temporary),
                "-framework", "AppKit", "-framework", "CoreAudio",
                "-framework", "CoreGraphics", "-framework", "CoreMediaIO",
            ],
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if result.returncode != 0:
            sys.stderr.write(result.stdout)
            sys.stderr.write(result.stderr)
            raise RuntimeError("Swift 编译失败；请确认已安装 Xcode 或 Xcode Command Line Tools。")
        os.chmod(temporary, 0o755)
        os.replace(temporary, BINARY)
    finally:
        if temporary.exists():
            temporary.unlink()


def normalize_options(args: argparse.Namespace, current: dict) -> dict:
    config = dict(DEFAULT_CONFIG)
    config.update(current)
    for key in ("interval", "duration", "postpone"):
        value = getattr(args, key, None)
        if value is not None:
            config[{"interval": "intervalMinutes", "duration": "durationSeconds", "postpone": "postponeSeconds"}[key]] = value
    if getattr(args, "skip_when_microphone_active", None) is not None:
        config["skipWhenMicrophoneActive"] = args.skip_when_microphone_active
    for attribute, key in (
        ("skip_wechat_voice_call", "skipWeChatVoiceCall"),
        ("skip_when_camera_active", "skipWhenCameraActive"),
        ("skip_when_live_or_recording_app_running", "skipWhenLiveOrRecordingAppRunning"),
    ):
        value = getattr(args, attribute, None)
        if value is not None:
            config[key] = value
    added_apps = getattr(args, "add_busy_app", None) or []
    if added_apps:
        apps = list(config.get("additionalBusyApps") or [])
        seen = {str(app).casefold() for app in apps}
        for app in added_apps:
            if app.casefold() not in seen:
                apps.append(app)
                seen.add(app.casefold())
        config["additionalBusyApps"] = apps
    if getattr(args, "skip_if_meeting_app_running", None) is not None:
        config["skipIfMeetingAppRunning"] = args.skip_if_meeting_app_running
    if not (0.05 <= float(config["intervalMinutes"]) <= 1440):
        raise ValueError("间隔必须在 0.05–1440 分钟之间。")
    if not (3 <= int(config["durationSeconds"]) <= 3600):
        raise ValueError("倒计时必须在 3–3600 秒之间。")
    if not (15 <= int(config["postponeSeconds"]) <= 86400):
        raise ValueError("会议顺延时间必须在 15–86400 秒之间。")
    return config


def write_plist() -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    LAUNCH_AGENTS.mkdir(parents=True, exist_ok=True)
    value = {
        "Label": LABEL,
        "ProgramArguments": [str(BINARY), "run"],
        "RunAtLoad": True,
        "KeepAlive": True,
        "ThrottleInterval": 10,
        "LimitLoadToSessionType": "Aqua",
        "StandardOutPath": str(LOG_DIR / "scheduler.out.log"),
        "StandardErrorPath": str(LOG_DIR / "scheduler.err.log"),
        "EnvironmentVariables": {"EXERCISE_BREAK_DATA_DIR": str(DATA_DIR)},
    }
    with PLIST.open("wb") as handle:
        plistlib.dump(value, handle, sort_keys=True)


def install(args: argparse.Namespace) -> int:
    current = read_json(CONFIG, DEFAULT_CONFIG)
    config = normalize_options(args, current)
    print("正在编译 macOS 全屏提醒程序……", flush=True)
    build_binary()
    write_json_atomic(CONFIG, config)

    if not STATE.exists():
        write_json_atomic(STATE, {
            "nextBreakAt": iso_now(float(config["intervalMinutes"]) * 60),
            "status": "waiting",
            "detail": "服务已安装",
            "updatedAt": iso_now(),
        })

    stop_service()
    write_plist()
    run_launchctl(["enable", f"{DOMAIN}/{LABEL}"])
    result = run_launchctl(["bootstrap", DOMAIN, str(PLIST)])
    if result.returncode != 0 and "already bootstrapped" not in (result.stderr + result.stdout).lower():
        raise RuntimeError(f"启用 launchd 服务失败：{(result.stderr or result.stdout).strip()}")
    run_launchctl(["kickstart", "-k", f"{DOMAIN}/{LABEL}"], check=True)
    print(
        f"已启用：每 {config['intervalMinutes']:g} 分钟检查一次，"
        f"全屏锻炼 {config['durationSeconds']} 秒；"
        f"会议或麦克风活动会顺延 {config['postponeSeconds']} 秒。"
    )
    print(f"配置与状态：{DATA_DIR}")
    print(f"服务标签：{LABEL}")
    return 0


def pause(args: argparse.Namespace) -> int:
    stop_service()
    state = read_json(STATE, {})
    state.update({"status": "paused", "detail": "已暂停；恢复后重新计时", "updatedAt": iso_now()})
    write_json_atomic(STATE, state)
    run_launchctl(["disable", f"{DOMAIN}/{LABEL}"])
    print("已暂停，当前锻炼窗口也已关闭。使用 resume 恢复。")
    return 0


def resume(args: argparse.Namespace) -> int:
    if not PLIST.exists() or not BINARY.exists():
        raise RuntimeError("尚未安装；请先运行 install。")
    config = read_json(CONFIG, DEFAULT_CONFIG)
    delay = 0 if args.now else float(config.get("intervalMinutes", 30)) * 60
    state = read_json(STATE, {})
    state.update({
        "nextBreakAt": iso_now(delay),
        "status": "waiting",
        "detail": "已恢复，立即提醒" if args.now else "已恢复，重新开始计时",
        "updatedAt": iso_now(),
    })
    write_json_atomic(STATE, state)
    run_launchctl(["enable", f"{DOMAIN}/{LABEL}"], check=True)
    loaded, _ = service_print()
    if not loaded:
        run_launchctl(["bootstrap", DOMAIN, str(PLIST)], check=True)
    run_launchctl(["kickstart", "-k", f"{DOMAIN}/{LABEL}"], check=True)
    print("已恢复：" + ("将立即进入锻炼倒计时。" if args.now else f"{config['intervalMinutes']:g} 分钟后再次提醒。"))
    return 0


def preview(args: argparse.Namespace) -> int:
    if not BINARY.exists():
        build_binary()
    command = [str(BINARY), "break", "--seconds", str(args.seconds), "--preview"]
    env = os.environ.copy()
    env["EXERCISE_BREAK_DATA_DIR"] = str(DATA_DIR)
    try:
        result = subprocess.run(command, env=env)
    except KeyboardInterrupt:
        return 130
    if result.returncode == 2:
        print("检测到会议或麦克风活动，预览已自动结束。")
    elif result.returncode != 0:
        print(f"预览提前结束（退出码 {result.returncode}）。")
    return result.returncode


def check(args: argparse.Namespace) -> int:
    if not BINARY.exists():
        raise RuntimeError("尚未编译；请先运行 install。")
    env = os.environ.copy()
    env["EXERCISE_BREAK_DATA_DIR"] = str(DATA_DIR)
    result = subprocess.run([str(BINARY), "meeting"], env=env)
    if result.returncode == 10:
        return 0
    return result.returncode


def parse_iso(value: object) -> dt.datetime | None:
    if not isinstance(value, str):
        return None
    try:
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def status(args: argparse.Namespace) -> int:
    config = read_json(CONFIG, DEFAULT_CONFIG)
    state = read_json(STATE, {})
    loaded, service_output = service_print()
    pid_match = re.search(r"^\s*pid\s*=\s*(\d+)", service_output, re.MULTILINE)
    service_state_match = re.search(r"^\s*state\s*=\s*([^\s]+)", service_output, re.MULTILINE)
    disabled = service_disabled()

    meeting = None
    if not args.no_meeting_check and BINARY.exists():
        env = os.environ.copy()
        env["EXERCISE_BREAK_DATA_DIR"] = str(DATA_DIR)
        checked = subprocess.run(
            [str(BINARY), "meeting"], env=env,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        try:
            meeting = json.loads(checked.stdout)
        except json.JSONDecodeError:
            meeting = {"meeting": None, "reason": checked.stderr.strip() or "检测失败"}

    next_at = parse_iso(state.get("nextBreakAt"))
    seconds_left = max(0, int((next_at - dt.datetime.now(dt.timezone.utc)).total_seconds())) if next_at else None
    result = {
        "installed": PLIST.exists() and BINARY.exists(),
        "loaded": loaded,
        "disabled": disabled,
        "pid": int(pid_match.group(1)) if pid_match else None,
        "service_state": service_state_match.group(1) if service_state_match else None,
        "config": config,
        "state": state,
        "seconds_until_next": seconds_left,
        "meeting_check": meeting,
        "data_dir": str(DATA_DIR),
    }
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0

    if not result["installed"]:
        print("尚未安装。运行 manage.py install 启用。")
        return 0
    if state.get("status") == "paused" or (disabled and not loaded):
        service_text = "已暂停"
    elif loaded:
        service_text = f"运行中（PID {result['pid'] or '未知'}）"
    else:
        service_text = "未运行"
    print(f"服务：{service_text}")
    print(f"状态：{state.get('status', 'unknown')} — {state.get('detail') or '无附加说明'}")
    if seconds_left is not None and state.get("status") != "paused":
        minutes, seconds = divmod(seconds_left, 60)
        print(f"距下次尝试：{minutes} 分 {seconds} 秒")
    completed = parse_iso(state.get("lastCompletedAt"))
    if completed:
        print(f"上次完成：{completed.astimezone().strftime('%Y-%m-%d %H:%M:%S')}")
    if meeting:
        print(f"当前会议判断：{'会跳过' if meeting.get('meeting') else '未检测到会议活动'}")
        if meeting.get("reason"):
            print(f"依据：{meeting['reason']}")
    print(f"配置：每 {config.get('intervalMinutes')} 分钟 / 倒计时 {config.get('durationSeconds')} 秒")
    print(f"目录：{DATA_DIR}")
    return 0


def logs(args: argparse.Namespace) -> int:
    for name in ("scheduler.out.log", "scheduler.err.log"):
        path = LOG_DIR / name
        if not path.exists():
            continue
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        print(f"== {name} ==")
        print("\n".join(lines[-args.lines:]))
    if not any((LOG_DIR / name).exists() for name in ("scheduler.out.log", "scheduler.err.log")):
        print("还没有日志。")
    return 0


def uninstall(args: argparse.Namespace) -> int:
    stop_service()
    run_launchctl(["disable", f"{DOMAIN}/{LABEL}"])
    run_launchctl(["enable", f"{DOMAIN}/{LABEL}"])
    try:
        PLIST.unlink()
    except FileNotFoundError:
        pass
    if args.purge:
        shutil.rmtree(DATA_DIR, ignore_errors=True)
        print("已停止并卸载服务，同时删除了配置、状态和编译程序。")
    else:
        print("已停止并卸载服务；配置和状态仍保留，重新 install 可继续使用。")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    install_parser = sub.add_parser("install", help="编译、安装并启动定时服务")
    install_parser.add_argument("--interval", type=float, help="提醒间隔分钟数，默认 30")
    install_parser.add_argument("--duration", type=int, help="锻炼倒计时秒数，默认 120")
    install_parser.add_argument("--postpone", type=int, help="检测到会议后顺延秒数，默认 300")
    install_parser.add_argument(
        "--skip-when-microphone-active",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="任何应用使用麦克风时都跳过，默认开启",
    )
    install_parser.add_argument(
        "--skip-wechat-voice-call",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="微信使用麦克风时跳过，默认开启",
    )
    install_parser.add_argument(
        "--skip-when-camera-active",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="任一摄像头正在采集时跳过，默认开启",
    )
    install_parser.add_argument(
        "--skip-when-live-or-recording-app-running",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="常见直播/录屏软件运行期间跳过，默认开启",
    )
    install_parser.add_argument(
        "--add-busy-app",
        action="append",
        metavar="名称或 Bundle ID",
        default=[],
        help="补充需要在运行期间跳过的应用，可重复传入",
    )
    install_parser.add_argument(
        "--skip-if-meeting-app-running",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="会议软件只要在运行就跳过（更保守）",
    )
    install_parser.set_defaults(func=install)

    pause_parser = sub.add_parser("pause", help="暂停服务并关闭当前倒计时")
    pause_parser.set_defaults(func=pause)

    resume_parser = sub.add_parser("resume", help="恢复服务；默认重新计算一个完整间隔")
    resume_parser.add_argument("--now", action="store_true", help="恢复后立即开始一次锻炼倒计时")
    resume_parser.set_defaults(func=resume)

    preview_parser = sub.add_parser("preview", help="显示一次全屏预览，不修改调度状态")
    preview_parser.add_argument("--seconds", type=int, default=10, help="预览时长，默认 10 秒")
    preview_parser.set_defaults(func=preview)

    check_parser = sub.add_parser("check", help="只检查当前会议/麦克风活动")
    check_parser.set_defaults(func=check)

    status_parser = sub.add_parser("status", help="查看服务、下次提醒和会议判断")
    status_parser.add_argument("--json", action="store_true", help="输出 JSON")
    status_parser.add_argument("--no-meeting-check", action="store_true", help="不额外检测当前音频活动")
    status_parser.set_defaults(func=status)

    logs_parser = sub.add_parser("logs", help="查看最近的调度日志")
    logs_parser.add_argument("--lines", type=int, default=80)
    logs_parser.set_defaults(func=logs)

    uninstall_parser = sub.add_parser("uninstall", help="停止并移除 launchd 服务")
    uninstall_parser.add_argument("--purge", action="store_true", help="同时删除配置、状态和二进制")
    uninstall_parser.set_defaults(func=uninstall)
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    try:
        return int(args.func(args))
    except (RuntimeError, ValueError) as error:
        print(f"错误：{error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
