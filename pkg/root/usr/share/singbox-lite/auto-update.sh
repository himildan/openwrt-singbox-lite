#!/bin/sh
# Daily check; updates only when the unified auto-update switch is on
# (main.auto_update, applying to all subscriptions) and the configured
# interval (auto_update_days, default 1) has elapsed.
enabled=$(uci -q get singbox-lite.@main[0].auto_update)
if [ -z "$enabled" ]; then
	# pre-v0.2.1 installs had a per-subscription flag
	uci -q show singbox-lite 2>/dev/null | grep -q "@subscription\[[0-9]*\]\.auto_update='1'" && enabled=1
fi
[ "$enabled" = "1" ] || exit 0
days=$(uci -q get singbox-lite.@main[0].auto_update_days)
case "$days" in ''|*[!0-9]*|0) days=1 ;; esac
dir=/etc/singbox-lite
stamp="${dir%/}/last-auto-update"
now=$(date +%s)
last=0
[ -f "$stamp" ] && last=$(cat "$stamp" 2>/dev/null)
case "$last" in ''|*[!0-9]*) last=0 ;; esac
[ $((now - last)) -ge $((days * 86400)) ] || exit 0
if ucode /usr/share/singbox-lite/main.uc update-sub && \
   ucode /usr/share/singbox-lite/main.uc gen; then
	mkdir -p "${dir%/}"
	echo "$now" > "$stamp"
	[ "$(uci -q get singbox-lite.@main[0].mode)" = "off" ] || \
		/etc/init.d/singbox-lite restart >/dev/null 2>&1
fi
