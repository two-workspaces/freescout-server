# FreeScout has no official image. This one is built from the pinned upstream release (its
# tags ship the PHP dependencies, so the code is exactly upstream's) on the official PHP image
# with Apache. The wrapper adds what Railway needs: the database migrated and the
# administrator created before Apache opens, so the web installer is never offered to a
# visitor; the scheduler that fetches mail and runs the queue; data on one volume; and a page
# that says what to fix instead of a crash loop.
FROM php:8.4.29-apache-trixie

# upgrade: github freescout-help-desk/freescout
ARG FREESCOUT_VERSION=1.8.257

# ps: FreeScout's scheduler looks for its own queue worker with it. tini reaps the processes
# the scheduler leaves behind (-s: on Railway it isn't PID 1).
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends procps tini \
		libfreetype6 libjpeg62-turbo libpng16-16t64 libwebp7 libzip5 libicu76 \
		libfreetype-dev libjpeg62-turbo-dev libpng-dev libwebp-dev libzip-dev libicu-dev; \
	docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp; \
	docker-php-ext-install -j"$(nproc)" gd zip intl pdo_mysql pcntl exif opcache; \
	apt-get purge -y --auto-remove libfreetype-dev libjpeg62-turbo-dev libpng-dev libwebp-dev libzip-dev libicu-dev; \
	rm -rf /var/lib/apt/lists/*; \
	php -m | grep -qx gd; php -m | grep -qx intl; php -m | grep -qx pdo_mysql; php -m | grep -qx pcntl

# The release, with its storage, modules and .env moved out of the code: they live on the
# volume (/data), and the image's copies seed a new volume.
RUN set -eux; \
	cd /var/www/html; \
	curl -fsSL "https://github.com/freescout-help-desk/freescout/archive/refs/tags/${FREESCOUT_VERSION}.tar.gz" \
		| tar -xz --strip-components=1; \
	grep -q "'version' => '${FREESCOUT_VERSION}'" config/app.php; \
	test -f vendor/autoload.php; \
	# 1.8.257's new migration can't be run again after it was cut short (a redeploy at the wrong
	# moment), and the site would stay down. This is upstream's fix for it (#6043), which is not
	# in a release yet; the next version has it, and the check below then asks to drop this.
	m=database/migrations/2026_12_24_010101_add_index_to_notifications_conversation_id.php; \
	if grep -q indexExists "$m"; then echo "the release has this fix now: remove the patch"; exit 1; fi; \
	curl -fsSL "https://raw.githubusercontent.com/freescout-help-desk/freescout/20da4a3e2d9866e676feb3ddebd1bb21cd4800ee/$m" -o "$m"; \
	echo "c894d35207b78ca5e1d8859999e90c94af2da7912b6fdda50d0225bc0686d87d  $m" | sha256sum -c -; \
	rm -rf tests .github .editorconfig .env.travis .gitattributes .gitignore .htaccess phpcs.xml phpunit.xml; \
	# The web installer and the maintenance page are never needed: the entrypoint installs, and
	# Railway's logs and variables replace the page.
	rm public/install.php public/tools.php; \
	mkdir -p /usr/local/share/freescout; \
	mv storage /usr/local/share/freescout/storage; \
	mv Modules /usr/local/share/freescout/Modules; \
	mv public/modules /usr/local/share/freescout/public-modules; \
	# The php image leaves this folder world-writable with the sticky bit, and the kernel then
	# won't let the web server's user follow root's links in it to the volume.
	chown root:root /var/www/html; \
	chmod 0755 /var/www/html; \
	ln -s /data/storage storage; \
	ln -s /data/Modules Modules; \
	ln -s /data/public-modules public/modules; \
	ln -s /data/.env .env; \
	ln -s /data/storage/app/public public/storage; \
	mkdir -p public/css/builds public/js/builds; \
	chown -R www-data:www-data bootstrap/cache public/css/builds public/js/builds; \
	a2enmod rewrite remoteip headers >/dev/null; \
	sed -i 's#^\(\s*CustomLog .*access.log combined\)$#\1 env=!quiet#' /etc/apache2/sites-available/000-default.conf; \
	sed -i 's#DocumentRoot /var/www/html$#DocumentRoot /var/www/html/public#' /etc/apache2/sites-available/000-default.conf; \
	grep -q 'DocumentRoot /var/www/html/public$' /etc/apache2/sites-available/000-default.conf; \
	grep -q 'env=!quiet' /etc/apache2/sites-available/000-default.conf; \
	mkdir -p /usr/local/share/railway; \
	echo ok >/usr/local/share/railway/healthz

COPY railway/apache.conf /etc/apache2/conf-enabled/zz-railway.conf
COPY railway/php.ini /usr/local/etc/php/conf.d/zz-railway.ini
COPY railway/db.php railway/bootstrap.php railway/notice.php /usr/local/share/railway/
COPY --chmod=0755 railway/railway-notice railway/railway-scheduler railway/entrypoint.sh /usr/local/bin/

# Settings that are the same for every deploy; the template's variables hold the rest.
#   APP_DISABLE_UPDATING   upgrades come as a new image (Railway offers them as an update);
#                          the in-app updater would change files a redeploy brings back
ENV FREESCOUT_VERSION=${FREESCOUT_VERSION} \
    APP_ENV=production \
    APP_DISABLE_UPDATING=true \
    SESSION_SECURE_COOKIE=true
ENTRYPOINT ["tini", "-s", "--", "/usr/local/bin/entrypoint.sh"]
CMD []
