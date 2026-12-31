#!/bin/bash
# README의 배너와 움직이는 그림을 실제 앱 화면으로 다시 만든다. 사용자의 창 뒤에서 앱을 네 번 켰다 끈다.
# 사용: Scripts/render-readme.sh <디버그로 빌드한 AgentUsage.app>. Google Chrome과 ffmpeg가 필요하다.
set -euo pipefail
app="$(cd "${1:?디버그로 빌드한 AgentUsage.app의 자리}" && pwd)"
root="$(cd "$(dirname "$0")/.." && pwd)"
images="$root/docs/images"
work="$(mktemp -d "${TMPDIR:-/tmp}/agentusage-readme.XXXXXX")"
trap '/usr/bin/trash "$work"' EXIT
mkdir -p "$images"

for language in en ko; do
    for purpose in readme readmeClaude; do
        folder="$work/$purpose-$language"
        mkdir "$folder"
        AGENTUSAGE_CAPTURE=$purpose "$app/Contents/MacOS/AgentUsage" -AppleLanguages "($language)" 2>/dev/null |
            while read -r kind name window; do
                case $kind in
                    capture) screencapture -x -o -l "$window" "$folder/$name.png" ;;
                    menubar-*)
                        base64 -d <<< "$name" > "$folder/$kind.tiff"
                        sips -s format png "$folder/$kind.tiff" --out "$folder/$kind.png" > /dev/null
                        ;;
                esac
            done
    done
done

# render <주소> <나올 파일> <폭,높이> <배율>
render() {
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars \
        --user-data-dir="$(mktemp -d "$work/chrome.XXXXXX")" --no-first-run --allow-file-access-from-files \
        --virtual-time-budget=1500 --default-background-color=00000000 --force-device-scale-factor="$4" \
        --window-size="$3" --screenshot="$2" "file://$root/Scripts/readme/$1" > /dev/null 2>&1
}

# 장면마다 보이는 시간(초)
seconds=(0.9 0.05 0.05 0.05 0.05 0.05 0.05 0.05 0.16 1.7 1.7 1.7 1.7)
for language in en ko; do
    for theme in light dark; do
        about="screens=$work&language=$language&theme=$theme"
        name="$language-$theme"
        render "banner.html?$about" "$images/banner-$name.png" 1280,480 2 &
        for frame in "${!seconds[@]}"; do
            render "motion.html?$about&frame=$frame" "$work/$name-$frame.png" 860,560 1.5 &
        done
        wait
        # 움직이지 않는 곳에서도 앱이 보이게 마지막 모양에서 시작한다.
        for frame in 12 {0..11}; do
            printf "file '%s'\nduration %s\n" "$name-$frame.png" "${seconds[$frame]}"
        done > "$work/$name.txt"
        echo "file '$name-11.png'" >> "$work/$name.txt"
        ffmpeg -v error -y -f concat -i "$work/$name.txt" \
            -vf "split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
            -loop 0 "$images/popover-styles-$name.gif"
    done
done
ls -l "$images"
