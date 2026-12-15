#!/bin/zsh
set -euo pipefail
app="$HOME/Applications/RelayDesk.app"
if /usr/bin/pgrep -fx "$app/Contents/MacOS/RelayDesk" >/dev/null; then
    print -u2 'Отключите запуск при входе в настройках и выйдите из RelayDesk.'
    exit 1
fi
installed=$(/usr/bin/profiles list -type configuration)
removed=false
for profile in app.relaydesk.mac.local-claude-code app.relaydesk.mac.client-routing; do
    if print -r -- "$installed" | /usr/bin/awk -v id="$profile" '$NF == id { found=1 } END { exit !found }'; then
        /usr/bin/profiles remove -type configuration -identifier "$profile"
        removed=true
    fi
done
if [[ "$removed" = true ]]; then
    print 'Перезапустите открытые Chrome и Claude Desktop для восстановления обычного маршрута.'
fi
/bin/rm -rf -- "$app" \
    "$HOME/Applications/Claude via RelayDesk.app" \
    "$HOME/Applications/Antigravity via RelayDesk.app" \
    "$HOME/Applications/BB via RelayDesk.app"
print 'RelayDesk и лаунчеры удалены. Туннель SSH, PAC, профили и ключи сохранены.'
