#!/usr/bin/env python3
"""KakaoTalk 트레이 아이콘 (GNOME AppIndicator)

AppIndicator(=SNI)로 우클릭 메뉴(열기/종료)가 있는 트레이 아이콘을 등록한다.

카카오톡 자체 트레이 아이콘은 Wine explorer.exe가 XEmbed 창으로 띄우고
ubuntu-appindicators 확장이 상단바에 그린다. 왼쪽 클릭은 되지만 우클릭 메뉴는
뜨지 않는다(우클릭이 카카오톡까지 전달되는데도 메뉴 창을 만들지 않는다).
그래서 런처 기본값(KAKAO_TRAY=on)은 자체 아이콘을 Wine 설정
(NoTrayItemsDisplay)으로 숨기고 이 데몬을 KAKAO_TRAY=always 로 띄운다.

KAKAO_TRAY=auto 면 3초마다 카카오톡 자체 아이콘의 존재를 확인해서
  - SNI 아이템 또는 XEmbed 아이콘이 있으면 → 자기 아이콘 숨김(PASSIVE)
  - 없으면 → 자기 아이콘 표시(ACTIVE)
로 자동 전환하므로 아이콘은 항상 1개만 보인다.

안정화 요점
  - 중복 실행 방지를 flock 파일 잠금으로 변경. 예전 pgrep -f 'kakaotalk-tray.py'
    방식은 편집기/grep 등 무관한 프로세스에 오탐이 나 아이콘이 안 뜰 수 있었다.
  - xdotool 호출에 timeout을 걸어, 창 활성화가 막혀도 GTK 루프가 멈추지 않게 함.
  - 종료 조건을 런처 감독 프로세스(KAKAO_SUPERVISOR_PID) 기준으로 변경.
    카카오톡이 기동 실패 후 재시도되는 동안 트레이가 먼저 죽는 것을 막는다.
    (런처 없이 단독 실행하면 예전처럼 KakaoTalk 프로세스를 본다.)

※ 예전 버전에 있던 explorer.exe 종료 코드는 제거했다. explorer.exe를 죽이면
   카카오톡이 함께 종료되는 원인이 됐다.
"""
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('AyatanaAppIndicator3', '0.1')
from gi.repository import Gtk, AyatanaAppIndicator3, GLib, Gio
import fcntl
import subprocess
import signal
import sys
import os

ICON_PATH = os.path.expanduser(
    "~/.local/share/icons/hicolor/256x256/apps/DDB7_KakaoTalk.0.png")
LOCK_PATH = os.path.join(
    os.environ.get("XDG_RUNTIME_DIR") or "/tmp", "kakaotalk-tray.lock")
SUPERVISOR_PID = int(os.environ.get("KAKAO_SUPERVISOR_PID") or 0)
WINEPREFIX = os.environ.get("WINEPREFIX", "")
# auto: Wine이 자기 아이콘을 띄우면 숨김 / always: 항상 표시
TRAY_MODE = (os.environ.get("KAKAO_TRAY") or "auto").lower()
# 숨겨진 창을 복원할 때 KakaoTalk.exe를 한 번 더 실행하는 데 쓴다
WINE_BIN = os.environ.get("WINE_BIN") or "wine"
KAKAO_EXE = os.environ.get("KAKAO_EXE") or os.path.join(
    WINEPREFIX, "drive_c/Program Files/Kakao/KakaoTalk/KakaoTalk.exe")

_lock_fh = None  # 프로세스가 사는 동안 열어둬야 잠금이 유지된다


def acquire_single_instance():
    """트레이 아이콘이 중복으로 뜨지 않도록 파일 잠금을 잡는다."""
    global _lock_fh
    try:
        _lock_fh = open(LOCK_PATH, "w")
        fcntl.flock(_lock_fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


def run(args, timeout=3):
    """외부 명령 실행. 멈춰도 GTK 루프를 막지 않도록 timeout을 건다."""
    try:
        return subprocess.run(args, capture_output=True, text=True,
                              timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None


# ---- Wine이 자기 트레이 아이콘을 띄웠는지 판별 (아이콘 중복 방지) ----

_bus = None
_pid_cache = {}
_last_items = None


def session_bus():
    global _bus
    if _bus is None:
        try:
            _bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        except GLib.Error:
            _bus = False
    return _bus or None


def dbus_call(dest, path, iface, method, params, reply_type):
    bus = session_bus()
    if bus is None:
        return None
    try:
        return bus.call_sync(dest, path, iface, method, params,
                             GLib.VariantType(reply_type),
                             Gio.DBusCallFlags.NO_AUTO_START, 800, None)
    except GLib.Error:
        return None


def sni_items():
    """StatusNotifierWatcher에 등록된 트레이 아이템 목록."""
    r = dbus_call('org.kde.StatusNotifierWatcher', '/StatusNotifierWatcher',
                  'org.freedesktop.DBus.Properties', 'Get',
                  GLib.Variant('(ss)', ('org.kde.StatusNotifierWatcher',
                                        'RegisteredStatusNotifierItems')),
                  '(v)')
    if r is None:
        return []
    try:
        return list(r.unpack()[0])
    except (IndexError, TypeError):
        return []


def bus_name_pid(bus_name):
    if bus_name not in _pid_cache:
        r = dbus_call('org.freedesktop.DBus', '/org/freedesktop/DBus',
                      'org.freedesktop.DBus', 'GetConnectionUnixProcessID',
                      GLib.Variant('(s)', (bus_name,)), '(u)')
        _pid_cache[bus_name] = r.unpack()[0] if r is not None else None
    return _pid_cache[bus_name]


def read_proc(pid, name):
    try:
        with open("/proc/%d/%s" % (pid, name), "rb") as f:
            return f.read().decode("utf-8", "replace")
    except OSError:
        return None


def is_wine_kakao(pid):
    """이 PID가 (우리 prefix의) Wine 카카오톡 / explorer.exe 인지."""
    cmdline = read_proc(pid, "cmdline")
    if not cmdline:
        return False
    if "explorer.exe" not in cmdline and "KakaoTalk.exe" not in cmdline:
        return False
    if not WINEPREFIX:
        return True
    env = read_proc(pid, "environ")
    if env is None:
        return True  # 확인 불가 — Wine 쪽 아이콘으로 간주(중복을 만들지 않는 쪽)
    return ("WINEPREFIX=" + WINEPREFIX) in env.split("\0")


def wine_tray_present():
    """Wine이 카카오톡 트레이 아이콘을 직접 등록했으면 True."""
    global _last_items
    items = sni_items()
    if items != _last_items:
        _pid_cache.clear()      # 목록이 바뀌면 PID 캐시 무효화
        _last_items = items
    mypid = os.getpid()
    for item in items:
        bus = item.split('@', 1)[0]
        pid = bus_name_pid(bus)
        if not pid or pid == mypid:
            continue
        if is_wine_kakao(pid):
            return True
    return False


_xembed_wid = None


def wine_xembed_tray_present():
    """Wine explorer.exe가 띄운 레거시 XEmbed 트레이 아이콘이 표시 중인지.

    ubuntu-appindicators 확장이 이 창을 상단바에 그리므로, 이게 있으면
    카카오톡 아이콘은 이미 화면에 하나 있는 것이다.
    """
    global _xembed_wid

    def is_tray_icon(wid):
        p = run(['xprop', '-id', wid, '_XEMBED_INFO'])
        if p is None or not p.stdout or 'not found' in p.stdout:
            return False
        i = run(['xwininfo', '-id', wid])
        if i is None or not i.stdout:
            return True   # xwininfo 없으면 속성 존재만으로 판단
        return 'IsViewable' in i.stdout

    if _xembed_wid and is_tray_icon(_xembed_wid):
        return True       # 이전에 찾은 창을 우선 재확인(호출 비용 절감)
    _xembed_wid = None

    r = run(['xdotool', 'search', '--class', r'explorer\.exe'])
    if r is None:
        return False
    for wid in r.stdout.split():
        if is_tray_icon(wid):
            _xembed_wid = wid
            return True
    return False


def native_tray_present():
    """카카오톡 자체 트레이 아이콘이 이미 떠 있는지 (SNI 또는 XEmbed)."""
    return wine_tray_present() or wine_xembed_tray_present()


def sync_visibility(indicator):
    """카카오톡 자체 아이콘이 있으면 우리 아이콘을 숨기고, 없으면 보여준다."""
    if TRAY_MODE == "always":
        return
    want = (AyatanaAppIndicator3.IndicatorStatus.PASSIVE if native_tray_present()
            else AyatanaAppIndicator3.IndicatorStatus.ACTIVE)
    if indicator.get_status() != want:
        indicator.set_status(want)


# ---- 창 제어 ----

def get_kakao_pids():
    # pgrep -x: 프로세스명 완전일치(무관한 명령줄 오탐 방지)
    r = run(['pgrep', '-x', 'KakaoTalk.exe'])
    if r is None:
        return []
    pids = [int(p) for p in r.stdout.split() if p.strip().isdigit()]
    if not pids:
        r = run(['pgrep', '-f', r'KakaoTalk\\KakaoTalk\.exe'])
        if r is not None:
            pids = [int(p) for p in r.stdout.split() if p.strip().isdigit()]
    return pids


_relaunch = None  # 창 복원용으로 띄운 두 번째 KakaoTalk.exe


def relaunch_running():
    """복원용 KakaoTalk.exe가 아직 실행 중인지. 끝났으면 회수(좀비 방지)."""
    return _relaunch is not None and _relaunch.poll() is None


def find_shown_window():
    """트레이로 숨겨지지 않은(WM_STATE Normal/Iconic) 메인 창."""
    r = run(['xdotool', 'search', '--name', '^(카카오톡|KakaoTalk)$'])
    if r is None:
        return None
    for wid in r.stdout.split():
        p = run(['xprop', '-id', wid, 'WM_STATE'])
        if p is not None and ('window state: Normal' in p.stdout or
                              'window state: Iconic' in p.stdout):
            return wid
    return None


def show_window(_source=None):
    """카카오톡 메인 창을 앞으로 가져온다(트레이로 숨겨진 경우 복원 포함).

    트레이로 숨긴 창은 xdotool windowmap으로 띄우면 안 된다. Wine은 Win32 쪽에서
    숨김인 창의 상태 변화를 무시하고 다시 숨긴다. 대신 KakaoTalk.exe를 한 번 더
    실행하면 기존 인스턴스가 창을 띄우고 새 프로세스는 스스로 종료한다(약 6초).
    """
    global _relaunch
    wid = find_shown_window()
    if wid:
        run(['xdotool', 'windowactivate', wid])
        return
    if relaunch_running() or not get_kakao_pids():
        return  # 이미 복원 중이거나, 띄울 카카오톡이 없음(중복 실행 방지)
    try:
        _relaunch = subprocess.Popen([WINE_BIN, KAKAO_EXE],
                                     stdin=subprocess.DEVNULL)
    except OSError:
        _relaunch = None


def quit_all(_source=None):
    for pid in get_kakao_pids():
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    Gtk.main_quit()


def launcher_alive():
    """런처 감독 프로세스 생존 여부. 단독 실행이면 None."""
    if not SUPERVISOR_PID:
        return None
    try:
        os.kill(SUPERVISOR_PID, 0)
        return True
    except OSError:
        return False


def tick(indicator):
    """3초마다: 아이콘 중복 여부 갱신 + 런처 종료 시 함께 종료."""
    alive = launcher_alive()
    if alive is None:
        alive = bool(get_kakao_pids())
    if not alive:
        Gtk.main_quit()
        return False
    relaunch_running()
    sync_visibility(indicator)
    return True


def main():
    if not acquire_single_instance():
        # 이미 트레이가 떠 있음 — 아이콘이 여러 개 뜨지 않도록 조용히 종료
        sys.exit(0)

    icon = ICON_PATH if os.path.exists(ICON_PATH) else "kakaotalk"

    indicator = AyatanaAppIndicator3.Indicator.new(
        "kakaotalk-tray",
        icon,
        AyatanaAppIndicator3.IndicatorCategory.APPLICATION_STATUS,
    )
    indicator.set_title("카카오톡")
    # Wine이 이미 아이콘을 띄웠으면 처음부터 숨긴 상태로 시작
    indicator.set_status(
        AyatanaAppIndicator3.IndicatorStatus.PASSIVE
        if TRAY_MODE != "always" and native_tray_present()
        else AyatanaAppIndicator3.IndicatorStatus.ACTIVE)

    menu = Gtk.Menu()

    item_show = Gtk.MenuItem(label="카카오톡 열기")
    item_show.connect("activate", show_window)
    menu.append(item_show)

    menu.append(Gtk.SeparatorMenuItem())

    item_quit = Gtk.MenuItem(label="카카오톡 종료")
    item_quit.connect("activate", quit_all)
    menu.append(item_quit)

    menu.show_all()
    indicator.set_menu(menu)
    # 가운데 클릭(휠 클릭)으로 바로 창 열기
    indicator.set_secondary_activate_target(item_show)

    GLib.timeout_add_seconds(3, tick, indicator)

    signal.signal(signal.SIGTERM, lambda s, f: Gtk.main_quit())
    signal.signal(signal.SIGINT, lambda s, f: Gtk.main_quit())

    Gtk.main()


if __name__ == "__main__":
    main()
