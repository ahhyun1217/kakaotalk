# KakaoTalk on Linux (Wine)

Ubuntu + GNOME 환경에서 KakaoTalk을 Wine으로 실행하기 위한 런처 스크립트입니다.

> **참고:** `.wine/` 폴더(Wine prefix)는 용량이 크기 때문에 git에 포함되지 않습니다.
> 새 환경에서는 아래 설치 단계를 직접 진행해야 합니다.

## 환경

- OS: Ubuntu (GNOME, Wayland)
- Wine: wine-stable 10.0+ (현재 wine-11.0에서 사용 중)
- 한글 입력기: IBus Hangul

## 기능

- 한국어 로케일 및 IBus 한글 입력 자동 설정
- 조합 문자 깨짐 방지 (`msctf` 비활성화)
- 최대화 방지 / 채팅창 크기 자동 조정 — **기본 꺼짐** (`KAKAO_WINDOW_DAEMON=on`).
  창 기하를 조작하면 카카오톡 창이 검게 멈추는 현상이 관찰돼 기본에서 뺐다
- 시스템 트레이 아이콘은 **카카오톡 자체 아이콘**을 사용 (Wine explorer.exe가
  XEmbed로 띄우고 `ubuntu-appindicators` 확장이 상단바에 렌더링). 보조 트레이
  데몬(`kakaotalk-tray.py`)은 기본적으로 실행하지 않아 아이콘이 1개만 뜬다
- **기동 직후 크래시 자동 재시도** (최대 3회)
- **중복 실행 방지** (파일 잠금 + 프로세스 확인, 기존 창 활성화)
- **Wine 로그 자동 회전** (5MB 초과 시 `.log.1`로 회전, fixme 메시지 억제)

## 설치

### 1. 의존성

```bash
sudo apt install wine-stable winetricks ibus-hangul xdotool wmctrl x11-utils
```

`x11-utils`는 최대화 감지에 쓰는 `xprop`을 포함합니다.
`xdotool`/`wmctrl`/`xprop`이 없으면 창 관리 기능만 비활성화되고 실행 자체는 됩니다.

### 2. Wine prefix 초기화

```bash
WINEPREFIX=~/projects/kakaotalk/.wine wineboot
```

### 3. 한국어 폰트 및 런타임 설치

```bash
WINEPREFIX=~/projects/kakaotalk/.wine winetricks malgun gulim batang
WINEPREFIX=~/projects/kakaotalk/.wine winetricks vcredist2013 vcredist2022
```

### 4. KakaoTalk 설치

KakaoTalk Windows 설치파일을 Wine으로 실행:

```bash
WINEPREFIX=~/projects/kakaotalk/.wine wine KakaoTalk_Setup.exe
```

### 5. desktop 파일 등록

```bash
cp kakaotalk.desktop ~/.local/share/applications/
```

`kakaotalk.desktop` 예시 (`Exec` 경로만 자기 환경에 맞게 수정):

```ini
[Desktop Entry]
Name=KakaoTalk
Name[ko]=카카오톡
Exec=/home/yourname/projects/kakaotalk/kakaotalk.sh
Icon=DDB7_KakaoTalk.0
Terminal=false
Type=Application
Categories=Network;InstantMessaging;
StartupWMClass=kakaotalk.exe
StartupNotify=true
```

### 6. 실행

```bash
bash kakaotalk.sh
```

## 설정

경로는 스크립트 위치를 기준으로 자동 계산되므로 스크립트를 고칠 필요가 없습니다.
다르게 쓰려면 환경변수로 덮어씁니다.

| 환경변수 | 기본값 | 설명 |
|---|---|---|
| `WINEPREFIX` | `<스크립트 폴더>/.wine` | Wine prefix |
| `WINE_BIN` | `/opt/wine-stable/bin/wine` | wine 실행 파일 |
| `KAKAO_EXE` | `$WINEPREFIX/drive_c/Program Files/Kakao/KakaoTalk/KakaoTalk.exe` | 실행할 exe |
| `KAKAO_LOG` | `<스크립트 폴더>/kakaotalk-wine.log` | 로그 파일 |
| `KAKAO_LOG_MAX_BYTES` | `5242880` | 이 크기를 넘으면 로그 회전 |
| `KAKAO_EARLY_CRASH_SEC` | `20` | 이 시간 안에 죽으면 기동 실패로 간주 |
| `KAKAO_MAX_ATTEMPTS` | `3` | 기동 실패 시 최대 시도 횟수 |
| `WINEDEBUG` | `fixme-all` | Wine 디버그 출력 (fixme 억제, err 유지) |
| `KAKAO_WINDOW_DAEMON` | `off` | 최대화 방지 + 채팅창 크기 조정 데몬. `on`으로 켬 |
| `KAKAO_TRAY` | `off` | 보조 트레이 데몬: `off`(미실행 — 카카오톡 자체 아이콘만) / `auto`(실행하되 자체 아이콘이 있으면 숨김) / `always`(항상 데몬 아이콘 표시) |

## 한글 입력

- `한/영` 키 또는 `Shift+Space`로 전환

## 문제 해결

로그: `kakaotalk-wine.log` (이전 로그는 `kakaotalk-wine.log.1`)

```bash
grep -E "실행 시작|메인창|종료|err:" kakaotalk-wine.log | tail -20
```

- **실행이 느리게 느껴질 때**: `메인창 표시됨 (실행 요청 후 N초)` 줄을 보면
  런처 지연과 카카오톡 자체 로딩 시간을 구분할 수 있습니다. 1차 시도가
  `c0000409`로 죽으면 재시도까지 약 4초(크래시 감지 3초 + 대기 1초)가 더 걸립니다.

- **창이 안 뜨고 바로 죽는 경우**: 런처가 최대 3회까지 자동 재시도합니다.
  로그에 `기동 N초 만에 비정상 종료(코드 ...) → 재시도합니다`가 남습니다.
  3회 모두 실패하면 KakaoTalk 자체 크래시(`err:seh ... c0000409`)일 가능성이 큽니다.
- **실행했는데 아무 반응이 없는 경우**: 이미 떠 있는 것으로 판단해 기존 창을
  활성화한 것입니다. `KakaoTalk 런처가 이미 실행 중입니다` 메시지를 확인하세요.
- **상단바에 트레이 아이콘이 2개 뜨는 경우**: 카카오톡 자체 아이콘(글자 없음,
  연결 전에는 회색)과 보조 데몬 아이콘(`TALK` 글자)이 겹친 것입니다.
  기본값 `KAKAO_TRAY=off`에서는 데몬을 띄우지 않으므로 1개만 보입니다.
  확인: 아래 명령으로 카카오톡 자체 아이콘 창을 찾을 수 있습니다.

  ```bash
  for w in $(xdotool search --class 'explorer\.exe'); do
      xprop -id $w _XEMBED_INFO | grep -q "not found" || echo "트레이 아이콘 창: $w"
  done
  ```
- **창이 까맣게 뜨고 반응이 없을 때**: 앱이 살아 있지만 아무것도 그리지 않는
  상태입니다. 아래로 확인할 수 있습니다(대화 내용을 열어보지 않고 픽셀 통계만 봄).

  ```bash
  WID=$(wmctrl -lGx | grep -i kakaotalk | awk '{print $1}' | head -1)
  xwd -id $WID -silent > /tmp/k.xwd
  python3 -c "
  import struct,numpy as np
  d=open('/tmp/k.xwd','rb').read(); h=struct.unpack('>25I',d[:100])
  off=h[0]+h[19]*12; w,ht,bpp=h[4],h[5],h[11]
  a=np.frombuffer(d[off:off+w*ht*(bpp//8)],dtype=np.uint8)[:w*ht*(bpp//8)].reshape(ht,w,bpp//8)[:,:,:3]
  print('평균 밝기',a.mean(),'/ 고유 색',len(np.unique(a.reshape(-1,3),axis=0)))"
  ```

  평균 밝기가 0이고 고유 색이 1이면 완전히 멈춘 것입니다. `kill <PID>` 후 재실행하세요
  (`WM_DELETE_WINDOW`에는 응답하지 않지만 `SIGTERM`에는 응답합니다).
- **크래시 원인을 자세히 보려면**: `WINEDEBUG= bash kakaotalk.sh` 로 실행해
  Wine의 fixme 메시지까지 남길 수 있습니다(로그가 매우 커집니다).

## 파일

| 파일 | 설명 |
|---|---|
| `kakaotalk.sh` | 메인 런처 스크립트 (실행 감독 + 창 관리 데몬) |
| `kakaotalk-tray.py` | 보조 트레이 데몬 (기본 미실행, `KAKAO_TRAY=auto`로 활성화) |
| `kakaotalk-wine.log` | Wine 실행 로그 (자동 생성, git 제외) |
