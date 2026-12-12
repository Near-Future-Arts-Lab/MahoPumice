#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app_name="MahoPumice"
app="$PWD/build/Build/Products/Debug/$app_name.app"
binary="$app/Contents/MacOS/$app_name"

# /Applications の常駐版は終了せず、このプロジェクトの開発版だけを再起動する。
stop_debug_app() {
    while read -r pid path; do
        if [[ "$path" == "$binary" ]]; then kill -TERM "$pid"; fi
    done < <(ps -axo pid=,comm=)
}
stop_debug_app
xcodegen generate
xcodebuild -quiet -project MahoPumice.xcodeproj -scheme MahoPumice -configuration Debug \
    -derivedDataPath build -destination "platform=macOS,arch=$(uname -m)" build

case "$mode" in
    run) open -n "$app" ;;
    --debug) lldb -- "$binary" ;;
    --logs|--telemetry)
        open -n "$app"
        predicate="process == \"$app_name\""
        if [[ "$mode" == --telemetry ]]; then predicate='subsystem == "com.dtsuka.MahoPumice"'; fi
        /usr/bin/log stream --info --style compact --predicate "$predicate"
        ;;
    --verify)
        open -n -g "$app" --args --verify-memory
        sleep 2
        pgrep -x "$app_name" >/dev/null
        ps -axo pid=,comm= | awk -v exe="$binary" -v name="$app_name" 'index($0,exe) { print name, "Debug PID", $1; found=1 } END { exit !found }'
        ;;
    *) echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
