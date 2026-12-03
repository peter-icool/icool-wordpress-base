ARG COMPOSER_IMAGE="composer:2.10.2@sha256:5946476338742b200bb9ff88f8be56275ddae4b3949c72305cb0dbf10cfcb760"
ARG WORDPRESS_IMAGE="wordpress:7.1.5-php8.4-fpm@sha256:d2b9f1bb7d3cba936a4512f5ce239aa2f64a522314a9875b03171c9a04cfae6f"

FROM ${COMPOSER_IMAGE} AS composer

FROM ${WORDPRESS_IMAGE}

ARG PLATFORM_VERSION="0.6.0"
ARG PHP_LINE="8.4"
ARG WP_CLI_VERSION="2.12.0"
ARG PHPREDIS_VERSION="6.3.0"

LABEL org.opencontainers.image.title="iCool WordPress Base" \
      org.opencontainers.image.description="Nginx + PHP-FPM WordPress runtime for iCool Tech hosting" \
      org.opencontainers.image.version="${PLATFORM_VERSION}-php${PHP_LINE}" \
      org.opencontainers.image.vendor="iCool Tech" \
      io.icool.wordpress.php-line="${PHP_LINE}"

RUN set -eux; \
    apt-get update; \
    # Upstream tags are rebuilt only occasionally, so apply pending Debian security updates here.
    apt-get upgrade -y --no-install-recommends; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        less \
        logrotate \
        mariadb-client \
        nginx \
        tini \
        unzip \
        ${PHPIZE_DEPS}; \
    pecl install "redis-${PHPREDIS_VERSION}"; \
    docker-php-ext-enable redis; \
    wp_cli_url="https://github.com/wp-cli/wp-cli/releases/download/v${WP_CLI_VERSION}/wp-cli-${WP_CLI_VERSION}.phar"; \
    curl -fsSL "$wp_cli_url" -o /usr/local/bin/wp; \
    expected="$(curl -fsSL "${wp_cli_url}.sha256")"; \
    echo "${expected%% *}  /usr/local/bin/wp" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/wp; \
    apt-get purge -y --auto-remove ${PHPIZE_DEPS}; \
    rm -rf /var/lib/apt/lists/* /tmp/pear ~/.pearrc

COPY --from=composer /usr/bin/composer /usr/local/bin/composer

COPY php.ini /usr/local/etc/php/conf.d/zz-icool-php.ini
COPY opcache.ini /usr/local/etc/php/conf.d/zz-icool-opcache.ini
COPY opcache-runtime.ini.template /usr/local/share/icool/opcache-runtime.ini.template
COPY php-fpm.conf.template /usr/local/etc/php-fpm.d/zz-icool.conf.template
COPY nginx.conf /etc/nginx/nginx.conf
COPY wordpress.conf.template /etc/nginx/templates/wordpress.conf.template
COPY logrotate.conf.template /etc/logrotate.d/icool-wordpress.template
COPY ready.php /usr/local/share/icool/ready.php
COPY php-health.php /usr/local/share/icool/php-health.php
COPY wp-config.php /usr/local/share/icool/wp-config.php
COPY wp-config-platform.php /usr/local/share/icool/wp-config-platform.php
COPY startup.sh /usr/local/bin/icool-startup
COPY docker-entrypoint-compat.sh /usr/local/bin/docker-entrypoint.sh
COPY healthcheck.sh /usr/local/bin/icool-healthcheck
COPY VERSION /usr/local/share/icool/VERSION

RUN set -eux; \
    rm -rf /etc/nginx/sites-enabled /etc/nginx/sites-available /var/www/html; \
    sed -i 's/fastcgi_param[[:space:]]*HTTP_HOST[[:space:]]*\$host;/fastcgi_param HTTP_HOST \$icool_http_host;/' /etc/nginx/fastcgi_params; \
    grep -q 'HTTP_HOST \$icool_http_host;' /etc/nginx/fastcgi_params; \
    mkdir -p /etc/nginx/templates; \
    sed 's/__PORT__/8080/g' /etc/nginx/templates/wordpress.conf.template > /etc/nginx/conf.d/default.conf; \
    mkdir -p /opt/icool/wordpress /var/www/site-data/wp-content /var/www/site-data/wpmh-private \
        /usr/local/share/icool-wordpress-core-seed /usr/local/share/icool-wp-content-seed /docker-entrypoint.d \
        /var/log/icool/nginx /var/log/icool/php /run/php /run/icool; \
    chown www-data:www-data /var/www/site-data/wp-content /var/www/site-data/wpmh-private; \
    chmod 0700 /var/www/site-data/wpmh-private; \
    touch /var/log/icool/nginx/access.log /var/log/icool/nginx/error.log \
        /var/log/icool/php/access.log /var/log/icool/php/error.log /var/log/icool/php/slow.log; \
    chown -R www-data:www-data /var/log/icool; \
    chmod 0750 /var/log/icool /var/log/icool/nginx /var/log/icool/php; \
    chmod 0640 /var/log/icool/nginx/*.log /var/log/icool/php/*.log; \
    cp -a /usr/src/wordpress/. /usr/local/share/icool-wordpress-core-seed/; \
    cp -a /usr/src/wordpress/wp-content/. /usr/local/share/icool-wp-content-seed/; \
    rm -rf /usr/local/share/icool-wordpress-core-seed/wp-content \
        /usr/local/share/icool-wordpress-core-seed/wp-config.php \
        /usr/local/share/icool-wordpress-core-seed/wp-config-docker.php; \
    cp -a /usr/local/share/icool-wordpress-core-seed/. /opt/icool/wordpress/; \
    ln -s /var/www/site-data/wp-content /opt/icool/wordpress/wp-content; \
    touch /opt/icool/wordpress/.icool-core-volume-v1; \
    chown -R root:root /usr/local/share/icool /usr/local/share/icool-wordpress-core-seed \
        /usr/local/share/icool-wp-content-seed; \
    chown -R www-data:www-data /opt/icool/wordpress; \
    install -m 0644 -o root -g root /usr/local/share/icool/wp-config.php /opt/icool/wordpress/wp-config.php; \
    find /opt/icool/wordpress -type d -exec chmod 0755 {} +; \
    find /opt/icool/wordpress -type f -exec chmod 0644 {} +; \
    chmod 0755 /usr/local/bin/icool-startup /usr/local/bin/docker-entrypoint.sh \
        /usr/local/bin/icool-healthcheck; \
    php -m | grep -qx 'imagick'; \
    php -m | grep -qx 'redis'; \
    php -m | grep -qx 'Zend OPcache'; \
    wp --allow-root --info; \
    composer --version

ENV PORT="8080" \
    ICOOL_READY_CHECK_DB="1" \
    ICOOL_READY_CHECK_REDIS="auto" \
    ICOOL_READY_CHECK_CORE="1" \
    ICOOL_READY_CHECK_CONTENT="1" \
    ICOOL_FIX_CORE_PERMISSIONS="0" \
    ICOOL_FIX_CONTENT_PERMISSIONS="0" \
    ICOOL_WP_CONFIG_WRITABLE="0" \
    ICOOL_LOG_RETENTION_DAYS="35" \
    ICOOL_LOGROTATE_INTERVAL_SECONDS="3600" \
    WORDPRESS_AUTO_UPDATE_CORE="minor" \
    WORDPRESS_FS_METHOD="direct" \
    WP_ENVIRONMENT_TYPE="production"

WORKDIR /opt/icool/wordpress

VOLUME ["/opt/icool/wordpress", "/var/www/site-data", "/var/log/icool"]
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 CMD ["/usr/local/bin/icool-healthcheck"]

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/usr/local/bin/icool-startup"]
