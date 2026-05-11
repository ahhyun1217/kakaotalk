# KakaoTalk on Linux (Wine)

Ubuntu + GNOME 환경에서 KakaoTalk을 Wine으로 실행하기 위한 런처 스크립트입니다.

> **참고:** `.wine/` 폴더(Wine prefix)는 용량이 크기 때문에 git에 포함되지 않습니다.
> 새 환경에서는 아래 설치 단계를 직접 진행해야 합니다.

## 환경

- OS: Ubuntu (GNOME, Wayland)
- Wine: wine-stable 10.0+
- 한글 입력기: IBus Hangul

## 기능

- 한국어 로케일 및 IBus 한글 입력 자동 설정
- 조합 문자 깨짐 방지 (`msctf` 비활성화)
- 최대화 방지 데몬 (최대화 시 자동 복원)
- 채팅창 크기 자동 조정 (메인창 크기 기준)
- 시스템 트레이 아이콘 우클릭 메뉴 (Wine 10.0 SNI 네이티브 지원)

## 설치

### 1. 의존성

```bash
sudo apt install wine-stable winetricks ibus-hangul xdotool wmctrl
```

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

### 5. 스크립트 경로 수정

`kakaotalk.sh` 내 사용자명 경로를 환경에 맞게 수정:

```bash
# WINEPREFIX 경로
export WINEPREFIX=/home/yourname/projects/kakaotalk/.wine

# Wine 바이너리 경로 (wine-stable 기준)
/opt/wine-stable/bin/wine "/home/yourname/projects/kakaotalk/.wine/drive_c/Program Files/Kakao/KakaoTalk/KakaoTalk.exe"

# desktop 파일 경로
export GIO_LAUNCHED_DESKTOP_FILE=/home/yourname/.local/share/applications/kakaotalk.desktop
```

### 6. desktop 파일 등록

```bash
cp kakaotalk.desktop ~/.local/share/applications/
```

`kakaotalk.desktop` 예시:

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

### 7. 실행

```bash
bash kakaotalk.sh
```

## 한글 입력

- `한/영` 키 또는 `Shift+Space`로 전환

## 파일

| 파일 | 설명 |
|---|---|
| `kakaotalk.sh` | 메인 런처 스크립트 |
