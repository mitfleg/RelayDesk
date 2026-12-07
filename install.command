#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
case "${1:-}" in
    ""|--migrate) ;;
    *) print -u2 'Использование: ./install.command [--migrate]'; exit 2 ;;
esac
source_app="$PWD/dist/RelayDesk.app"
source_launcher="$PWD/dist/Antigravity via RelayDesk.app"
[[ -d "$source_app" && -d "$source_launcher" ]] || "$PWD/scripts/build.zsh" --native
/usr/bin/codesign --verify --deep --strict "$source_app"
/usr/bin/codesign --verify --deep --strict "$source_launcher"
if [[ "${1:-}" = --migrate ]]; then
    "$source_app/Contents/MacOS/RelayDesk" --check-migration --profiles-only
fi
target="$HOME/Applications/RelayDesk.app"
target_launcher="$HOME/Applications/Antigravity via RelayDesk.app"
if /usr/bin/pgrep -fx "$target/Contents/MacOS/RelayDesk" >/dev/null; then
    print -u2 'Выйдите из RelayDesk перед обновлением.'
    exit 1
fi
/bin/mkdir -p "$HOME/Applications"
stage=$(/usr/bin/mktemp -d "$HOME/Applications/.relaydesk.XXXXXX")
trap '/bin/rm -rf -- "$stage"' EXIT
/usr/bin/ditto "$source_app" "$stage/RelayDesk.app"
/usr/bin/ditto "$source_launcher" "$stage/Antigravity via RelayDesk.app"
/usr/bin/codesign --verify --deep --strict "$stage/RelayDesk.app"
/usr/bin/codesign --verify --deep --strict "$stage/Antigravity via RelayDesk.app"
if [[ -e "$target" ]]; then /bin/mv "$target" "$stage/previous.app"; fi
if [[ -e "$target_launcher" ]]; then /bin/mv "$target_launcher" "$stage/previous-launcher.app"; fi
if ! /bin/mv "$stage/RelayDesk.app" "$target"; then
    if [[ -e "$stage/previous.app" ]]; then /bin/mv "$stage/previous.app" "$target"; fi
    if [[ -e "$stage/previous-launcher.app" ]]; then /bin/mv "$stage/previous-launcher.app" "$target_launcher"; fi
    exit 1
fi
if ! /bin/mv "$stage/Antigravity via RelayDesk.app" "$target_launcher"; then
    /bin/mv "$target" "$stage/failed.app"
    if [[ -e "$stage/previous.app" ]]; then /bin/mv "$stage/previous.app" "$target"; fi
    if [[ -e "$stage/previous-launcher.app" ]]; then /bin/mv "$stage/previous-launcher.app" "$target_launcher"; fi
    exit 1
fi
if ! /usr/bin/open "$target"; then
    /bin/mv "$target" "$stage/failed.app"
    /bin/mv "$target_launcher" "$stage/failed-launcher.app"
    if [[ -e "$stage/previous.app" ]]; then /bin/mv "$stage/previous.app" "$target"; fi
    if [[ -e "$stage/previous-launcher.app" ]]; then /bin/mv "$stage/previous-launcher.app" "$target_launcher"; fi
    print -u2 'Не удалось запустить новую сборку.'
    exit 1
fi
if [[ "${1:-}" = --migrate ]]; then
    running=0
    for _ in {1..20}; do
        if /usr/bin/pgrep -fx "$target/Contents/MacOS/RelayDesk" >/dev/null; then
            running=1; break
        fi
        /bin/sleep 0.25
    done
    if (( ! running )); then
        print -u2 'RelayDesk скопирован, но его запуск не удалось подтвердить. Старая версия оставлена включённой.'
        exit 1
    fi
    # Stop only the old UI. Its app, plist and configuration remain for rollback.
    old="gui/$(id -u)/com.mitfleg.claudeproxymonitor"
    if /bin/launchctl print "$old" >/dev/null 2>&1; then /bin/launchctl bootout "$old"; fi
    if [[ -f "$HOME/Library/LaunchAgents/com.mitfleg.claudeproxymonitor.plist" ]]; then
        /bin/launchctl disable "$old"
    fi
fi
printf 'Установлено: %s\n' "$target"
printf 'Запуск Antigravity: %s\n' "$target_launcher"
