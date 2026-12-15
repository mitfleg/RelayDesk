#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
case "${1:-}" in
    ""|--migrate) ;;
    *) print -u2 'Использование: ./install.command [--migrate]'; exit 2 ;;
esac
typeset -a apps=("RelayDesk.app" "Antigravity via RelayDesk.app" "BB via RelayDesk.app" "Claude via RelayDesk.app")
for name in "${apps[@]}"; do
    if [[ ! -d "$PWD/dist/$name" ]]; then
        "$PWD/scripts/build.zsh" --native
        break
    fi
done
for name in "${apps[@]}"; do
    /usr/bin/codesign --verify --deep --strict "$PWD/dist/$name"
done
source_app="$PWD/dist/RelayDesk.app"
if [[ "${1:-}" = --migrate ]]; then
    "$source_app/Contents/MacOS/RelayDesk" --check-migration --profiles-only
fi
target="$HOME/Applications/RelayDesk.app"
if /usr/bin/pgrep -fx "$target/Contents/MacOS/RelayDesk" >/dev/null; then
    print -u2 'Выйдите из RelayDesk перед обновлением.'
    exit 1
fi
/bin/mkdir -p "$HOME/Applications"
stage=$(/usr/bin/mktemp -d "$HOME/Applications/.relaydesk.XXXXXX")
trap '/bin/rm -rf -- "$stage"' EXIT
for name in "${apps[@]}"; do
    /usr/bin/ditto "$PWD/dist/$name" "$stage/$name"
    /usr/bin/codesign --verify --deep --strict "$stage/$name"
done
for name in "${apps[@]}"; do
    if [[ -e "$HOME/Applications/$name" ]]; then
        /bin/mv "$HOME/Applications/$name" "$stage/prev-$name"
    fi
done
restore_previous() {
    for name in "${apps[@]}"; do
        if [[ -e "$stage/prev-$name" ]]; then
            /bin/rm -rf -- "$HOME/Applications/$name"
            /bin/mv "$stage/prev-$name" "$HOME/Applications/$name"
        fi
    done
}
for name in "${apps[@]}"; do
    if ! /bin/mv "$stage/$name" "$HOME/Applications/$name"; then
        restore_previous
        exit 1
    fi
done
if ! /usr/bin/open "$target"; then
    restore_previous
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
printf 'Запуск Claude: %s\n' "$HOME/Applications/Claude via RelayDesk.app"
printf 'Запуск Antigravity: %s\n' "$HOME/Applications/Antigravity via RelayDesk.app"
printf 'Запуск BB: %s\n' "$HOME/Applications/BB via RelayDesk.app"
