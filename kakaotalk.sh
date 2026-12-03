#!/bin/bash
# KakaoTalk 실행 스크립트 (한글 입력 + 한국어 로케일 + 안정화)
#
# 안정화 요점
#   - 중복 실행 방지: flock 잠금 + 실제 프로세스 확인 (pgrep -f 오탐 제거)
#   - 기동 직후 크래시(c0000409) 자동 재시도 — 로그상 가장 잦은 실패 패턴
#   - Wine fixme 로그 억제(err는 유지) + 로그 자동 회전 (20MB까지 불어나던 문제)
#   - 창 감시 데몬을 1개로 통합하고 창을 매번 다시 찾음
#     (기존에는 로그인창 ID를 붙잡고 있다가 메인창 전환 후 조용히 죽었음)
#   - 카카오톡 종료 시 트레이/감시 데몬을 확실히 정리 (좀비 데몬 방지)
#
# 경로는 스크립트 위치 기준으로 자동 계산되며, 아래 환경변수로 덮어쓸 수 있다:
#   WINEPREFIX WINE_BIN WINESERVER_BIN KAKAO_EXE KAKAO_LOG TRAY_SCRIPT KAKAO_LOCK
#   KAKAO_LOG_MAX_BYTES KAKAO_EARLY_CRASH_SEC KAKAO_MAX_ATTEMPTS

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- 설정 ----
export WINEPREFIX="${WINEPREFIX:-$SCRIPT_DIR/.wine}"
WINE_BIN="${WINE_BIN:-/opt/wine-stable/bin/wine}"
WINESERVER_BIN="${WINESERVER_BIN:-$(dirname "$WINE_BIN")/wineserver}"
KAKAO_EXE="${KAKAO_EXE:-$WINEPREFIX/drive_c/Program Files/Kakao/KakaoTalk/KakaoTalk.exe}"
KAKAO_LOG="${KAKAO_LOG:-$SCRIPT_DIR/kakaotalk-wine.log}"
TRAY_SCRIPT="${TRAY_SCRIPT:-$SCRIPT_DIR/kakaotalk-tray.py}"
LOCK_FILE="${KAKAO_LOCK:-${XDG_RUNTIME_DIR:-/tmp}/kakaotalk-launcher.lock}"
LOG_MAX_BYTES="${KAKAO_LOG_MAX_BYTES:-5242880}"    # 5MB 넘으면 .log.1 로 회전
EARLY_CRASH_SEC="${KAKAO_EARLY_CRASH_SEC:-20}"     # 이 시간 안에 죽으면 기동 실패로 간주
MAX_ATTEMPTS="${KAKAO_MAX_ATTEMPTS:-3}"            # 기동 실패 시 최대 시도 횟수
# 상단바 트레이 아이콘:
#   on(기본)   — 보조 트레이 데몬(AppIndicator) 아이콘 1개만 쓴다. 우클릭 메뉴가
#                동작한다. 카카오톡 자체 아이콘은 Wine 설정(NoTrayItemsDisplay)으로
#                숨겨 아이콘이 2개가 되지 않게 한다.
#   off        — 데몬 없이 카카오톡 자체 아이콘만 쓴다. 이 아이콘은 Wine
#                explorer.exe가 XEmbed로 띄우고 ubuntu-appindicators 확장이
#                상단바에 그리는데, 왼쪽 클릭(창 열기)은 되지만 우클릭 메뉴는
#                뜨지 않는다. 우클릭이 카카오톡까지 전달되는데도 카카오톡이
#                Wine에서 메뉴를 띄우지 않는다(메뉴 창 생성 자체가 없음).
#   auto       — 자체 아이콘을 두고 데몬도 켜되, 자체 아이콘이 보이면 데몬
#                아이콘을 숨긴다.
#   always     — 자체 아이콘과 데몬 아이콘을 모두 표시한다.
KAKAO_TRAY="${KAKAO_TRAY:-on}"
# 창 감시 데몬(최대화 방지 + 채팅창 크기 조정):
#   off(기본) — 런처가 창을 전혀 건드리지 않는다. 카카오톡 창이 검게 멈추는
#               현상이 반복돼, 창 기하를 조작하는 이 기능을 기본에서 뺐다.
#               (원본 주석도 "창 크기 조작 시 렌더링 문제"를 경고하고 있었다)
#   on        — 두 기능을 켠다.
KAKAO_WINDOW_DAEMON="${KAKAO_WINDOW_DAEMON:-off}"

# 한국어 로케일
export LANG=ko_KR.utf8
export LC_ALL=ko_KR.utf8

# 한글 입력기 (IBus Hangul)
export XMODIFIERS="@im=ibus"
export GTK_IM_MODULE=ibus
export QT_IM_MODULE=ibus
export WINE_IM_MODULE=ibus

# Wine IME: msctf(텍스트 서비스)를 비활성화해 조합 문자 깨짐 방지
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-msctf=n}"

# Wine 디버그 출력: fixme 억제, err는 유지(크래시 진단용).
# FlashWindowEx fixme 하나만 3만 줄 넘게 쌓여 로그가 20MB까지 커지던 것을 막는다.
export WINEDEBUG="${WINEDEBUG:-fixme-all}"

# 창 제어용 DISPLAY. Wayland 세션에서도 XWayland 디스플레이를 그대로 쓴다.
export DISPLAY="${DISPLAY:-:0}"

# ---- 유틸 ----
log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$KAKAO_LOG" 2>/dev/null
}

say() {
    echo "$*"
    log "$*"
}

fatal() {
    echo "오류: $*" >&2
    log "오류: $*"
    exit 1
}

# 카카오톡 프로세스 목록.
# pgrep -x(프로세스명 완전일치)를 먼저 쓴다. 예전 pgrep -f 'KakaoTalk.exe'는
# 명령줄에 그 문자열이 들어간 무관한 프로세스까지 잡아 실행을 막는 오탐이 있었다.
kakao_pids() {
    pgrep -x 'KakaoTalk.exe' 2>/dev/null && return 0
    pgrep -f 'KakaoTalk\\KakaoTalk\.exe' 2>/dev/null
}

kakao_running() {
    [ -n "$(kakao_pids)" ]
}

# 메인 창을 앞으로 가져온다(트레이로 숨겨진 경우 복원 포함).
# 트레이로 숨긴 창(WM_STATE Withdrawn)은 xdotool windowmap으로 띄우면 안 된다.
# Wine은 Win32 쪽에서 숨김인 창의 상태 변화를 무시하고 다시 숨김으로 되돌린다
# (winex11 window_update_client_state). 대신 KakaoTalk.exe를 한 번 더 실행하면
# 새 프로세스가 기존 인스턴스의 창을 띄우고 스스로 종료한다(약 6초).
activate_window() {
    local wid
    for wid in $(xdotool search --name '^(카카오톡|KakaoTalk)$' 2>/dev/null); do
        case "$(xprop -id "$wid" WM_STATE 2>/dev/null)" in
            *"window state: Normal"*|*"window state: Iconic"*)
                xdotool windowactivate "$wid" 2>/dev/null
                return 0 ;;
        esac
    done
    kakao_running || return 1
    "$WINE_BIN" "$KAKAO_EXE" >>"$KAKAO_LOG" 2>&1 9>&-
}

# prefix에 저장된 NoTrayItemsDisplay 값(1이면 카카오톡 자체 트레이 아이콘 숨김).
# wine reg query는 느리므로 user.reg를 직접 읽는다.
native_tray_hidden() {
    KEY='[Software\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer]' awk '
        /^\[/ { insec = (index($0, ENVIRON["KEY"]) == 1) }
        insec && /^"NoTrayItemsDisplay"=dword:/ { v = substr($0, index($0, ":") + 1) }
        END { print (v != "" && v != "00000000") ? 1 : 0 }
    ' "$WINEPREFIX/user.reg" 2>/dev/null
}

# 카카오톡 자체 트레이 아이콘 숨김(1)/표시(0). 값이 이미 같으면 아무것도 안 한다.
# explorer.exe는 시작할 때만 이 값을 읽으므로, reg.exe가 띄운 wineserver와
# explorer가 완전히 내려간 뒤에 카카오톡을 띄워야 새 값이 적용된다.
set_native_tray_hidden() {
    [ "$(native_tray_hidden)" = "$1" ] && return 0
    say "카카오톡 자체 트레이 아이콘 설정 변경 중 (NoTrayItemsDisplay=$1)..."
    "$WINE_BIN" reg add 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' \
        /v NoTrayItemsDisplay /t REG_DWORD /d "$1" /f >>"$KAKAO_LOG" 2>&1 9>&-
    timeout 20 "$WINESERVER_BIN" -w 9>&- 2>/dev/null
}

# 이 prefix의 Wine 데스크톱 프로세스(explorer.exe /desktop)가 지금과 다른
# 화면 세션에 붙어 있으면 0을 반환한다.
# GNOME Shell이 크래시해 Xwayland가 재시작되면(XAUTHORITY 파일명이 바뀜) 예전
# wineserver/explorer가 옛 세션에 묶인 채 살아남는다. 그 위에서 카카오톡을 띄우면
# explorer가 2개 겹치고 클립보드(붙여넣기)·창 닫기가 제대로 동작하지 않았다.
stale_wine_session() {
    local p env auth disp
    [ -n "$XAUTHORITY$DISPLAY" ] || return 1
    for p in $(pgrep -u "$(id -u)" -f 'explorer\.exe /desktop'); do
        env=$(tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null) || continue
        grep -qxF "WINEPREFIX=$WINEPREFIX" <<<"$env" || continue
        auth=$(sed -n 's/^XAUTHORITY=//p' <<<"$env")
        disp=$(sed -n 's/^DISPLAY=//p' <<<"$env")
        if [ "$auth" != "$XAUTHORITY" ] || [ "$disp" != "$DISPLAY" ]; then
            return 0
        fi
    done
    return 1
}

tray_daemon_usable() {
    [ -f "$TRAY_SCRIPT" ] && command -v python3 >/dev/null 2>&1 &&
        python3 -c "import gi; gi.require_version('Gtk', '3.0'); gi.require_version('AyatanaAppIndicator3', '0.1')" 2>/dev/null
}

# ---- 창 감시 데몬 (최대화 방지 + 채팅창 크기 조정 통합) ----
# 기존에는 데몬 2개가 각각 시작 시점의 창 ID를 붙잡고 있었기 때문에,
# 로그인창이 메인창으로 바뀌는 순간 루프 조건이 깨져 둘 다 조용히 종료됐다.
# 이제는 매 주기마다 창을 다시 찾고, 종료 조건은 감독 프로세스 생존 여부로 본다.
window_daemon() {
    local sup_pid=$1
    local chat_w=390 chat_h=700 max_tries=0
    local started=$SECONDS shown=0
    local wid desk x y w h cls host title main_wid key dec
    declare -A handled
    local -a seen

    while kill -0 "$sup_pid" 2>/dev/null; do
        main_wid=""
        seen=()

        # wmctrl -lGx 한 번 호출로 관리 대상 창의 id/크기/클래스/제목을 모두 얻는다.
        # (창마다 xdotool getwindowname을 돌리던 방식은 카카오톡 창이 30개가 넘어
        #  초당 수십 개 프로세스를 띄웠고 CPU를 1.8% 상시 소모했다)
        while read -r wid desk x y w h cls host title; do
            case "$cls" in *kakaotalk.exe*) ;; *) continue ;; esac
            seen+=("$wid")

            if [ "$title" = "카카오톡" ]; then
                main_wid="$wid"
                if [ "$shown" = 0 ]; then
                    # 런처 지연과 카카오톡 자체 로딩을 구분하기 위한 기록
                    log "메인창 표시됨 (실행 요청 후 $(( SECONDS - started ))초)"
                    shown=1
                fi
                # 채팅창 기준 크기 = 현재 메인창 크기
                [ "$w" -ge 200 ] 2>/dev/null && chat_w="$w"
                [ "$h" -ge 200 ] 2>/dev/null && chat_h="$h"
                continue
            fi

            # 새 채팅창만 한 번 크기를 맞춘다
            [ "${handled[$wid]:-}" = 1 ] && continue
            sleep 0.3
            wmctrl -ir "$wid" -e "0,-1,-1,$chat_w,$chat_h" 2>/dev/null
            sleep 0.2
            wmctrl -ir "$wid" -e "0,-1,-1,$chat_w,$chat_h" 2>/dev/null
            handled[$wid]=1
        done < <(wmctrl -lGx 2>/dev/null)

        # 닫힌 창만 기록에서 지운다. 살아 있는 창을 지우면 사용자가 조절한
        # 채팅창 크기를 다음 주기에 다시 강제로 되돌리게 된다.
        for key in "${!handled[@]}"; do
            case " ${seen[*]:-} " in
                *" $key "*) ;;
                *) unset 'handled[$key]' ;;
            esac
        done

        # 메인창이 최대화되면 해제
        if [ -n "$main_wid" ]; then
            if xprop -id "$main_wid" _NET_WM_STATE 2>/dev/null | grep -q MAXIMIZED; then
                if [ "$max_tries" -lt 2 ]; then
                    # WM에 un-maximize 요청. 포커스를 뺏지 않아 입력 중에도 안전하다.
                    wmctrl -ir "$main_wid" -b remove,maximized_vert,maximized_horz 2>/dev/null
                    max_tries=$(( max_tries + 1 ))
                else
                    # 그래도 안 풀리면 GNOME 단축키로 해제 (xdotool은 10진수 ID)
                    dec=$(( main_wid ))
                    xdotool windowactivate --sync "$dec" 2>/dev/null
                    sleep 0.1
                    xdotool key super+Down 2>/dev/null
                fi
            else
                max_tries=0
            fi
        fi

        sleep 1
    done
}

# ---- 사전 점검 ----
[ -x "$WINE_BIN" ] || fatal "wine 실행 파일이 없습니다: $WINE_BIN (WINE_BIN 으로 지정 가능)"
[ -f "$KAKAO_EXE" ] || fatal "KakaoTalk.exe를 찾을 수 없습니다: $KAKAO_EXE (KAKAO_EXE 로 지정 가능)"

HAVE_WM_TOOLS=1
for c in xdotool wmctrl xprop; do
    if ! command -v "$c" >/dev/null 2>&1; then
        HAVE_WM_TOOLS=0
        echo "경고: $c 가 없어 창 관리 기능이 비활성화됩니다."
    fi
done

# ---- 중복 실행 방지 ----
if command -v flock >/dev/null 2>&1; then
    if exec 9>"$LOCK_FILE" 2>/dev/null; then
        # -w 3: 직전 세션이 정리 중일 수 있으므로 최대 3초 기다린다.
        # (-n 으로 즉시 실패시키면 "껐다가 바로 켜기"가 거부되는 문제가 있었다)
        if ! flock -w 3 9; then
            say "KakaoTalk 런처가 이미 실행 중입니다. 기존 창을 활성화합니다."
            activate_window
            exit 0
        fi
    fi
fi

# 런처만 죽고 카카오톡은 살아 있는 경우도 중복 실행으로 처리
if kakao_running; then
    say "KakaoTalk이 이미 실행 중입니다. 기존 창을 활성화합니다."
    if stale_wine_session; then
        log "경고: 카카오톡이 이전 화면 세션의 Wine 위에서 실행 중입니다(붙여넣기/창 닫기 오동작 가능). 카카오톡을 종료한 뒤 다시 실행하세요."
    fi
    activate_window
    exit 0
fi

# ---- 이전 화면 세션에 묶인 Wine 정리 ----
# 카카오톡은 안 떠 있으므로 wineserver를 내려도 잃을 것이 없다.
if stale_wine_session; then
    log "이전 화면 세션의 Wine 프로세스가 남아 있어 wineserver를 재시작합니다."
    timeout 10 "$WINESERVER_BIN" -k 9>&- 2>/dev/null
    timeout 20 "$WINESERVER_BIN" -w 9>&- 2>/dev/null
fi

# ---- IBus ----
if command -v ibus-daemon >/dev/null 2>&1 && ! pgrep -x ibus-daemon >/dev/null 2>&1; then
    say "IBus 시작 중..."
    ibus-daemon -drx 2>/dev/null
    sleep 1
fi

# ---- 로그 회전 ----
if [ -f "$KAKAO_LOG" ]; then
    log_size=$(stat -c%s "$KAKAO_LOG" 2>/dev/null || echo 0)
    if [ "$log_size" -gt "$LOG_MAX_BYTES" ]; then
        mv -f "$KAKAO_LOG" "$KAKAO_LOG.1" 2>/dev/null
    fi
fi

# ---- GNOME이 이 프로세스를 kakaotalk.desktop과 연결하도록 힌트 제공 ----
DESKTOP_FILE="${KAKAO_DESKTOP_FILE:-$HOME/.local/share/applications/kakaotalk.desktop}"
[ -f "$DESKTOP_FILE" ] && export GIO_LAUNCHED_DESKTOP_FILE="$DESKTOP_FILE"
export GIO_LAUNCHED_DESKTOP_FILE_PID=$$

# ---- 트레이 아이콘 방식 결정 ----
# TRAY_DAEMON_MODE: 데몬에 넘길 모드(비어 있으면 데몬 미실행)
TRAY_DAEMON_MODE=""
case "$KAKAO_TRAY" in
    on)
        if tray_daemon_usable; then
            TRAY_DAEMON_MODE=always
        else
            # 데몬을 못 띄우는데 자체 아이콘까지 숨기면 트레이 아이콘이 아예 사라진다
            log "보조 트레이를 쓸 수 없어(python3-gi, gir1.2-ayatanaappindicator3-0.1 필요) 카카오톡 자체 아이콘을 씁니다."
        fi
        ;;
    auto|always)
        TRAY_DAEMON_MODE="$KAKAO_TRAY"
        ;;
esac
if [ "$KAKAO_TRAY" = on ] && [ -n "$TRAY_DAEMON_MODE" ]; then
    set_native_tray_hidden 1
else
    set_native_tray_hidden 0
fi

WINE_VERSION=$("$WINE_BIN" --version 2>/dev/null)

say "KakaoTalk 실행 중..."

# ---- 감독 프로세스 ----
# 카카오톡을 실행하고, 기동 직후 죽으면 재시도하며, 종료되면 데몬을 정리한다.
# flock FD(9)를 물려받으므로 이 프로세스가 사는 동안 중복 실행이 막힌다.
(
    trap '' HUP
    SUP_PID=$BASHPID
    helpers=()

    cleanup() {
        local p
        if [ "${#helpers[@]}" -gt 0 ]; then
            for p in "${helpers[@]}"; do
                kill "$p" 2>/dev/null
            done
        fi
    }
    trap cleanup EXIT INT TERM

    # 트레이 아이콘 데몬 (AppIndicator). 위 KAKAO_TRAY 설명 참고.
    if [ -n "$TRAY_DAEMON_MODE" ] && [ -f "$TRAY_SCRIPT" ] && command -v python3 >/dev/null 2>&1; then
        KAKAO_SUPERVISOR_PID="$SUP_PID" KAKAO_TRAY="$TRAY_DAEMON_MODE" \
            WINE_BIN="$WINE_BIN" KAKAO_EXE="$KAKAO_EXE" \
            python3 "$TRAY_SCRIPT" >>"$KAKAO_LOG" 2>&1 9>&- &
        helpers+=("$!")
    fi

    if [ "$KAKAO_WINDOW_DAEMON" = "on" ] && [ "$HAVE_WM_TOOLS" = 1 ]; then
        window_daemon "$SUP_PID" 9>&- &
        helpers+=("$!")
    fi

    attempt=1
    while :; do
        log "===== 실행 시작 (시도 $attempt/$MAX_ATTEMPTS, wine $WINE_VERSION) ====="

        "$WINE_BIN" "$KAKAO_EXE" >>"$KAKAO_LOG" 2>&1 9>&- &
        wine_pid=$!
        started=$SECONDS
        wait "$wine_pid"
        rc=$?
        ran=$(( SECONDS - started ))

        # 메인 프로세스만 빠지고 다른 카카오톡 프로세스가 남은 경우
        # (앱 자체 업데이트/재시작 등) — 재실행하면 중복 인스턴스가 되므로 대기만 한다.
        if kakao_running; then
            log "메인 프로세스 종료(코드 $rc)되었으나 다른 KakaoTalk 프로세스가 살아 있어 재시도하지 않습니다."
            while kakao_running; do sleep 2; done
            log "KakaoTalk 종료됨."
            break
        fi

        if [ "$rc" -ne 0 ] && [ "$ran" -lt "$EARLY_CRASH_SEC" ] && [ "$attempt" -lt "$MAX_ATTEMPTS" ]; then
            log "기동 ${ran}초 만에 비정상 종료(코드 $rc) → 재시도합니다."
            attempt=$(( attempt + 1 ))
            sleep 1
            continue
        fi

        if [ "$rc" -ne 0 ]; then
            log "KakaoTalk이 코드 $rc 로 종료되었습니다 (실행 ${ran}초, 시도 $attempt회)."
        else
            log "KakaoTalk 종료됨 (실행 ${ran}초)."
        fi
        break
    done
) &

say "KakaoTalk이 시작되었습니다."
echo "한글 입력: 한/영 키 또는 Shift+Space 로 전환하세요."
echo "로그: $KAKAO_LOG"
