#!/bin/bash
# Railway entrypoint for FreeScout: checks the variables, the volume and the database, then
# installs (or migrates) the database and creates the administrator before Apache opens, so
# no visitor ever meets the web installer. Starts the scheduler (mail fetching, the queue
# worker, cleanups) next to Apache. Anything that would crash-loop shows a page saying what
# to fix instead, and the deploy stays up.
set -uo pipefail
log() { echo "railway: $*"; }
notice() { stop_placeholder; exec railway-notice "$@"; }
# Values shown on the page are escaped for HTML.
esc() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
as_app() { setpriv --reuid=www-data --regid=www-data --init-groups env HOME=/var/www "$@"; }

placeholder=
stop_placeholder() {
	if [ -n "$placeholder" ]; then
		kill "$placeholder" 2>/dev/null
		wait "$placeholder" 2>/dev/null
		placeholder=
		# The placeholder must have let go of the port before the next server binds it.
		sleep 1
	fi
}
# placeholder TITLE BODY: a page that reloads itself, served while this script works. It
# answers Railway's health check with 503, so a deploy only counts as healthy once FreeScout
# itself (or a final notice) answers.
placeholder() {
	stop_placeholder
	NOTICE_WAITING=1 NOTICE_FOOTER="This page reloads itself." railway-notice "$1" "$2<script>setTimeout(()=>location.reload(),15000)</script>" >/dev/null &
	placeholder=$!
}
# Railway stops the old container with SIGTERM, also while it is still installing.
trap 'stop_placeholder; log "stopped"; exit 0' TERM INT

app=/var/www/html
data=/data

# Railway's image unpacking can bring back files that a later layer deleted: the php:apache
# image disables mpm_event that way, and Apache would then refuse to start ("More than one
# MPM loaded"). mod_php needs prefork.
rm -f /etc/apache2/mods-enabled/mpm_event.* /etc/apache2/mods-enabled/mpm_worker.*

case "${PORT:-}" in
'' | *[!0-9]*) export PORT=8080 ;;
esac

mem=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
floor=${FREESCOUT_MEMORY_FLOOR:-250000000}
if [ "$mem" != max ] && [ "$mem" -lt "$floor" ]; then
	notice "FreeScout needs more memory" "This service may use $((mem / 1000000)) MB, and FreeScout needs at least $((floor / 1000000)) MB: fetching a large email or several agents working at once would run it out of memory. Raise the service's memory limit to 0.5 GB or more (Settings, Resource limits) and redeploy. (<code>FREESCOUT_MEMORY_FLOOR</code> changes this check.)"
fi

if [ -n "${RAILWAY_ENVIRONMENT:-}" ] && [ "${VOLUME_CHECK:-true}" != false ] \
	&& ! awk -v d="$data" '$2 == d { found = 1 } END { exit !found }' /proc/self/mounts; then
	notice "Attach a volume at $data" "FreeScout keeps attachments, photos, installed modules, its settings file and sessions in <code>$data</code>, and this service has no volume there, so they would be lost at the next redeploy. Right-click the service on the Railway canvas, choose <b>Attach volume</b>, set the mount path to <code>$data</code>, and redeploy. (<code>VOLUME_CHECK=false</code> skips this check.)"
fi

# Links in emails and pages, and the host FreeScout answers for, all come from APP_URL.
url=${APP_URL:-}
url=${url%/}
if ! [[ $url =~ ^https://[A-Za-z0-9.-]+\.[A-Za-z0-9-]+$ ]]; then
	notice "Fix APP_URL" "The service variable <b>APP_URL</b> (<code>$(esc "${APP_URL:-}")</code>) must be the site's public HTTPS address, like <code>https://help.example.com</code>, without a path. The template sets it to <code>https://\${{RAILWAY_PUBLIC_DOMAIN}}</code>; for a custom domain, enter that domain instead. Set it and redeploy."
fi
export APP_URL=$url

# APP_KEY encrypts the mailboxes' IMAP and SMTP passwords and signs sessions.
if ! php -r '$k = getenv("APP_KEY"); exit(str_starts_with($k, "base64:") && strlen((string) base64_decode(substr($k, 7), true)) === 32 ? 0 : 1);'; then
	notice "Fix APP_KEY" "The service variable <b>APP_KEY</b> is missing or isn't a Laravel key: the text <code>base64:</code> followed by 32 random bytes in base64 (44 characters). FreeScout encrypts the mailboxes' passwords with it. If this site already has data, put its old key back; a new site can use one from <code>echo base64:\$(openssl rand -base64 32)</code>. Set it and redeploy."
fi
fingerprint=$(printf 'freescout:%s' "$APP_KEY" | sha256sum | cut -c1-32)
if [ -s "$data/.railway/app-key" ] && [ "$(cat "$data/.railway/app-key")" != "$fingerprint" ] \
	&& [ "${APP_KEY_CHANGED:-}" != true ]; then
	notice "APP_KEY has changed" "The service variable <b>APP_KEY</b> is not the key this site was installed with. With another key FreeScout can't read the mailboxes' stored IMAP and SMTP passwords, so fetching and sending stop. Put the old key back and redeploy. If the change is meant, set <code>APP_KEY_CHANGED</code> to <code>true</code>, redeploy once, enter every mailbox's passwords again, then remove the variable."
fi

for v in DB_HOST DB_DATABASE DB_USERNAME DB_PASSWORD; do
	if [ -z "${!v:-}" ]; then
		notice "Connect the database" "The service variable <b>$v</b> is empty. The template wires <code>DB_HOST</code>, <code>DB_DATABASE</code>, <code>DB_USERNAME</code> and <code>DB_PASSWORD</code> to its MariaDB service (<code>\${{MariaDB.MARIADB_PASSWORD}}</code> and so on). Set them back and redeploy."
	fi
done
export DB_PORT=${DB_PORT:-3306}
if ! [[ $DB_PORT =~ ^[0-9]{1,5}$ ]]; then
	notice "Fix DB_PORT" "The service variable <b>DB_PORT</b> (<code>$(esc "$DB_PORT")</code>) is not a port number. Leave it at 3306 for the bundled MariaDB and redeploy."
fi
# FreeScout's settings page refuses database passwords over 50 characters (upstream's .env note).
if [ "$(printf '%s' "$DB_PASSWORD" | wc -m)" -gt 50 ]; then
	notice "DB_PASSWORD is too long" "FreeScout handles database passwords of up to 50 characters. Set a shorter one on the MariaDB service before its first deploy, or change it in MariaDB, and redeploy."
fi

# PHP stops on an unknown time zone before it can show anything. Without the variable the
# time zone chosen in FreeScout's settings (kept in .env on the volume) applies.
if [ -n "${APP_TIMEZONE:-}" ] && ! php -r 'exit(in_array(getenv("APP_TIMEZONE"), timezone_identifiers_list(DateTimeZone::ALL_WITH_BC), true) ? 0 : 1);'; then
	notice "Fix APP_TIMEZONE" "The service variable <b>APP_TIMEZONE</b> (<code>$(esc "$APP_TIMEZONE")</code>) is not a time zone name. Use one like <code>Europe/Berlin</code> or <code>America/New_York</code>, or delete the variable and choose the time zone in FreeScout under Manage, Settings, and redeploy."
fi
if ! [[ ${PHP_UPLOAD_LIMIT:=32} =~ ^[1-9][0-9]{0,4}$ ]]; then
	notice "Fix PHP_UPLOAD_LIMIT" "The service variable <b>PHP_UPLOAD_LIMIT</b> (<code>$(esc "$PHP_UPLOAD_LIMIT")</code>) must be a number of megabytes, like <code>32</code>. Set it and redeploy."
fi
printf 'upload_max_filesize = %sM\npost_max_size = %sM\n' "$PHP_UPLOAD_LIMIT" "$((PHP_UPLOAD_LIMIT + 8))" \
	>/usr/local/etc/php/conf.d/zz-upload.ini

# The volume: storage (attachments, photos, sessions, cache, logs), installed modules and
# their public files, and the .env file where FreeScout saves some of its settings. The
# image's copies fill in whatever is missing, also folders a new release adds.
mkdir -p "$data/storage" "$data/Modules" "$data/public-modules" "$data/.railway"
cp -an /usr/local/share/freescout/storage/. "$data/storage/"
cp -an /usr/local/share/freescout/Modules/. "$data/Modules/"
cp -an /usr/local/share/freescout/public-modules/. "$data/public-modules/"
if [ ! -e "$data/.env" ]; then
	cat >"$data/.env" <<'ENV'
# FreeScout saves the settings it manages itself here (Manage, Settings). Service
# variables on Railway take precedence over this file.
ENV
fi
chown -R www-data:www-data "$data/storage" "$data/Modules" "$data/public-modules" "$data/.env"
chown www-data:www-data "$data/.railway"
chmod 700 "$data/.railway"
chmod 600 "$data/.env"

# On a fresh deploy MariaDB may still be initializing: show a page meanwhile. Credentials
# the server refuses get a page that stays until the variables are fixed.
for i in $(seq 100000); do
	out=$(php /usr/local/share/railway/db.php check 2>&1)
	rc=$?
	[ $rc = 0 ] && break
	if [ $rc = 2 ]; then
		notice "The database refused the credentials" "MariaDB at <code>$(esc "$DB_HOST")</code> answered: <code>$(esc "$out")</code>. Check <b>DB_USERNAME</b>, <b>DB_PASSWORD</b> and <b>DB_DATABASE</b> against the MariaDB service's variables (the template wires them as <code>\${{MariaDB.MARIADB_PASSWORD}}</code> and so on), then redeploy."
	fi
	if [ "$i" = 1 ] || [ $((i % 20)) = 0 ]; then log "waiting for the database at $DB_HOST: $out"; fi
	if [ -z "$placeholder" ] && [ "$i" -ge 3 ]; then
		placeholder "Waiting for the database" "FreeScout is waiting for MariaDB at <code>$(esc "$DB_HOST")</code> (<code>$(esc "$out")</code>). On a first deploy this takes a minute; if it lasts, check that the MariaDB service is running."
	fi
	if [ "$i" -lt 60 ]; then sleep 5; else sleep 30; fi
done

read -r state marked <<<"$out"

# An install that was begun here and never finished: a redeploy or a restart cut it short.
# The migrations can't carry on from a half-made database (they stop at the first table
# that already exists), so the tables are dropped and the install starts over. The
# administrator is created last, so nobody can have signed in yet; db.php checks that again
# and drops nothing from a database with users, mailboxes or conversations. The same state
# without the marker was not begun here, so it is left alone unless the owner asks.
if [ "$state" = unfinished ]; then
	if [ "$marked" != marked ] && [ "${FREESCOUT_RESET_UNFINISHED_INSTALL:-}" != true ]; then
		notice "The database holds an unfinished install" "The database <code>$(esc "$DB_DATABASE")</code> has tables in it but no FreeScout user, and this service did not begin an install there, so it was left as it is. If it is a first install that was cut short, set the service variable <b>FREESCOUT_RESET_UNFINISHED_INSTALL</b> to <code>true</code> and redeploy: every table in that database is deleted and FreeScout installs again. Remove the variable afterwards."
	fi
	if ! dropped=$(php /usr/local/share/railway/db.php reset 2>&1); then
		notice "The unfinished install was not cleared" "The database <code>$(esc "$DB_DATABASE")</code> holds a FreeScout install that never finished, but nothing was deleted because $(esc "$dropped"). If none of it is needed, empty the database yourself and redeploy."
	fi
	log "an earlier install did not finish: dropped its $dropped tables to start over"
	state=empty
fi

if [ "$state" = empty ]; then
	# These replace the web installer, which would give the site to the first visitor.
	if [ "$(printf '%s' "${ADMIN_PASSWORD:-}" | wc -m)" -lt 12 ]; then
		notice "Set ADMIN_PASSWORD" "The service variable <b>ADMIN_PASSWORD</b> is empty or shorter than 12 characters. It becomes the password of the administrator when FreeScout installs. Set a long one (the template generates one) and redeploy."
	fi
	if ! php -r 'exit(filter_var(getenv("ADMIN_EMAIL"), FILTER_VALIDATE_EMAIL) ? 0 : 1);'; then
		notice "Fix ADMIN_EMAIL" "The service variable <b>ADMIN_EMAIL</b> (<code>$(esc "${ADMIN_EMAIL:-}")</code>) must be an email address: you sign in with it. Set it and redeploy."
	fi
	# Marks the database before the first table is made, so a later boot can tell an install
	# that was cut short from a database it must not touch.
	if [ "$marked" != marked ] && ! out=$(php /usr/local/share/railway/db.php begin 2>&1); then
		notice "The database could not be written to" "MariaDB at <code>$(esc "$DB_HOST")</code> answered: <code>$(esc "$out")</code>. The database user needs all rights on <code>$(esc "$DB_DATABASE")</code>. Fix that and redeploy."
	fi
	marked=marked
	rm -f "$data/storage/.installed"
	log "first boot: installing FreeScout $FREESCOUT_VERSION into an empty database"
	placeholder "Installing FreeScout" "FreeScout is creating its database. On a first deploy this takes a minute."
else
	placeholder "Starting FreeScout" "FreeScout is checking its database after a deploy. This takes a few seconds, or a minute after an update."
fi

# run COMMAND...: one install step as the web server's user, with its output kept for the
# page. In the background, so that SIGTERM is handled at once instead of after the step.
step_log=/tmp/install.log
run() {
	(cd "$app" && exec setpriv --reuid=www-data --regid=www-data --init-groups env HOME=/var/www "$@") >"$step_log" 2>&1 &
	wait $!
}
# A configuration cached by an earlier boot of this container would hide changed variables.
rm -f "$app"/bootstrap/cache/*.php
if ! run php artisan migrate --force; then
	tail -n 60 "$step_log"
	notice "The database could not be migrated" "FreeScout's database migrations stopped: <code>$(esc "$(grep -v '^\s*$' "$step_log" | grep -iE 'SQLSTATE|exception|error|fail' | head -n 3 | cut -c1-600)")</code>. The deploy logs have the details. Fix the cause and redeploy."
fi
log "database migrations: $(grep -c '^Migrated:' "$step_log") run"
if ! run php /usr/local/share/railway/bootstrap.php admin; then
	cat "$step_log"
	notice "FreeScout could not be installed" "The administrator could not be created or updated: <code>$(esc "$(grep -v '^\s*$' "$step_log" | head -n 3 | cut -c1-600)")</code>. The deploy logs have the details. Fix the cause and redeploy."
fi
[ -s "$step_log" ] && sed 's/^/railway: /' "$step_log"
# The install finished: from here on the database is a site and is never cleared.
if [ "$marked" = marked ] && ! out=$(php /usr/local/share/railway/db.php finish 2>&1); then
	notice "FreeScout could not be installed" "FreeScout installed, but the database refused the last step: <code>$(esc "$out")</code>. Redeploy the service."
fi
as_app touch "$data/storage/.installed"
printf '%s\n' "$fingerprint" >"$data/.railway/app-key"

# What FreeScout runs after every update: caches cleared and rebuilt from the current
# variables (APP_URL goes into the scripts the pages load), modules told about the update,
# the queue worker asked to restart.
if ! run php artisan freescout:after-app-update; then
	cat "$step_log"
	notice "FreeScout could not be prepared" "FreeScout's update step stopped: <code>$(esc "$(grep -v '^\s*$' "$step_log" | grep -iE 'exception|error|fail' | head -n 3 | cut -c1-600)")</code>. The deploy logs have the details. Fix the cause and redeploy."
fi

# Prefork runs one process per concurrent request, so the count follows the plan's memory
# limit (Railway sets the cgroup limit to it), never the host's CPUs. The scheduler, the
# queue worker and mail fetching need about 150 MB next to it.
[ "$mem" = max ] && mem=$((8 << 30))
workers=$(((mem / 1048576 - 200) / 48))
workers=${FREESCOUT_APACHE_WORKERS:-$((workers < 3 ? 3 : workers > 40 ? 40 : workers))}
printf '<IfModule mpm_prefork_module>\n\tServerLimit %s\n\tMaxRequestWorkers %s\n\tStartServers 2\n\tMinSpareServers 1\n\tMaxSpareServers 3\n\tMaxConnectionsPerChild 500\n</IfModule>\n' "$workers" "$workers" \
	>/etc/apache2/conf-enabled/zz-workers.conf
sed -i "s/^Listen .*/Listen $PORT/" /etc/apache2/ports.conf
sed -i "s/<VirtualHost \*:[0-9]*>/<VirtualHost *:$PORT>/" /etc/apache2/sites-available/000-default.conf

# The password is in the database now; nothing that runs from here on needs it.
unset ADMIN_PASSWORD

# FREESCOUT_MEMORY_LOG=SECONDS: the container's memory in the deploy logs every so often
# (anonymous memory, the peak, and how often the limit throttled or killed), for sizing.
if [[ ${FREESCOUT_MEMORY_LOG:-} =~ ^[1-9][0-9]*$ ]]; then
	(while sleep "$FREESCOUT_MEMORY_LOG"; do
		echo "memory: anon=$(($(awk '$1 == "anon" { print $2 }' /sys/fs/cgroup/memory.stat) >> 20))MB" \
			"peak=$(($(cat /sys/fs/cgroup/memory.peak 2>/dev/null || echo 0) >> 20))MB" \
			"high=$(cat /sys/fs/cgroup/memory.high) max=$(cat /sys/fs/cgroup/memory.max)" \
			"$(grep -E '^(high|max|oom_kill) ' /sys/fs/cgroup/memory.events | tr ' \n' '= ')" \
			"apache=$(pgrep -c apache2) php_cli=$(pgrep -c -x php)"
	done) &
fi

stop_placeholder
railway-scheduler &
log "FreeScout $FREESCOUT_VERSION is up at $APP_URL with up to $workers Apache workers"
exec apache2-foreground
