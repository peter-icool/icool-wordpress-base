<?php
declare(strict_types=1);

function icool_env(string $name, ?string $default = null): ?string
{
    $value = getenv($name);
    return ($value === false || $value === '') ? $default : $value;
}

if (!defined('WP_AUTO_UPDATE_CORE')) {
    $coreUpdateMode = strtolower((string) icool_env('WORDPRESS_AUTO_UPDATE_CORE', 'minor'));
    $coreUpdateValue = match ($coreUpdateMode) {
        'minor' => 'minor',
        'true', '1', 'yes', 'on' => true,
        'false', '0', 'no', 'off' => false,
        default => throw new RuntimeException('WORDPRESS_AUTO_UPDATE_CORE must be minor, true or false.'),
    };
    define('WP_AUTO_UPDATE_CORE', $coreUpdateValue);
}
defined('DISALLOW_FILE_EDIT') || define('DISALLOW_FILE_EDIT', true);
defined('WP_ENVIRONMENT_TYPE') || define('WP_ENVIRONMENT_TYPE', icool_env('WP_ENVIRONMENT_TYPE', 'production'));
defined('WP_MEMORY_LIMIT') || define('WP_MEMORY_LIMIT', icool_env('WP_MEMORY_LIMIT', '256M'));
defined('WP_MAX_MEMORY_LIMIT') || define('WP_MAX_MEMORY_LIMIT', icool_env('WP_MAX_MEMORY_LIMIT', '512M'));
defined('WP_DEBUG_DISPLAY') || define('WP_DEBUG_DISPLAY', false);

if (!defined('FS_METHOD')) {
    $filesystemMethod = strtolower((string) icool_env('WORDPRESS_FS_METHOD', 'direct'));
    $supportedFilesystemMethods = ['direct', 'ssh2', 'ftpext', 'ftpsockets'];
    if (!in_array($filesystemMethod, $supportedFilesystemMethods, true)) {
        throw new RuntimeException('WORDPRESS_FS_METHOD must be direct, ssh2, ftpext or ftpsockets.');
    }
    define('FS_METHOD', $filesystemMethod);
}

if ($home = icool_env('WORDPRESS_HOME')) {
    defined('WP_HOME') || define('WP_HOME', $home);
}
if ($siteUrl = icool_env('WORDPRESS_SITEURL')) {
    defined('WP_SITEURL') || define('WP_SITEURL', $siteUrl);
}
if (filter_var(icool_env('WORDPRESS_FORCE_SSL_ADMIN', '1'), FILTER_VALIDATE_BOOLEAN)) {
    defined('FORCE_SSL_ADMIN') || define('FORCE_SSL_ADMIN', true);
}

if ($redisHost = icool_env('WORDPRESS_REDIS_HOST')) {
    defined('WP_CACHE') || define('WP_CACHE', true);
    defined('WP_REDIS_CLIENT') || define('WP_REDIS_CLIENT', 'phpredis');
    defined('WP_REDIS_HOST') || define('WP_REDIS_HOST', $redisHost);
    defined('WP_REDIS_PORT') || define('WP_REDIS_PORT', (int) icool_env('WORDPRESS_REDIS_PORT', '6379'));
    defined('WP_REDIS_DATABASE') || define('WP_REDIS_DATABASE', (int) icool_env('WORDPRESS_REDIS_DATABASE', '0'));
    defined('WP_REDIS_TIMEOUT') || define('WP_REDIS_TIMEOUT', (float) icool_env('WORDPRESS_REDIS_TIMEOUT', '1'));
    defined('WP_REDIS_READ_TIMEOUT') || define('WP_REDIS_READ_TIMEOUT', (float) icool_env('WORDPRESS_REDIS_READ_TIMEOUT', '1'));

    foreach ([
        'WORDPRESS_REDIS_USERNAME' => 'WP_REDIS_USERNAME',
        'WORDPRESS_REDIS_PASSWORD' => 'WP_REDIS_PASSWORD',
        'WORDPRESS_REDIS_PREFIX' => 'WP_REDIS_PREFIX',
    ] as $environmentName => $constantName) {
        if ($value = icool_env($environmentName)) {
            defined($constantName) || define($constantName, $value);
        }
    }
}

// Effective PHP-FPM request limit in whole seconds, written by the startup
// script. The file is authoritative; the constant mirrors it for PHP code.
$fpmRuntimeFile = '/run/icool/fpm-runtime.json';
if (!defined('ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC') && is_file($fpmRuntimeFile) && is_readable($fpmRuntimeFile)) {
    $fpmRuntime = json_decode((string) file_get_contents($fpmRuntimeFile), true);
    $fpmTerminateTimeout = is_array($fpmRuntime) ? ($fpmRuntime['request_terminate_timeout_sec'] ?? null) : null;
    if (is_int($fpmTerminateTimeout) && $fpmTerminateTimeout >= 0) {
        define('ICOOL_FPM_REQUEST_TERMINATE_TIMEOUT_SEC', $fpmTerminateTimeout);
    }
}

// Optional WordPress Maintenance Hub agent settings. Nothing is defined unless
// the site sets the variable; the image ships no value for any of them.
if (($wpmhPrivateStorage = icool_env('WPMH_PRIVATE_STORAGE_DIR')) !== null) {
    defined('WPMH_PRIVATE_STORAGE_DIR') || define('WPMH_PRIVATE_STORAGE_DIR', $wpmhPrivateStorage);
}
if (($wpmhAllowedHubIp = icool_env('WPMH_ALLOWED_HUB_IP')) !== null) {
    defined('WPMH_ALLOWED_HUB_IP') || define('WPMH_ALLOWED_HUB_IP', $wpmhAllowedHubIp);
}
if (!defined('WPMH_AGENT_SECRET')) {
    // A secret file takes precedence and is never mixed with the plain variable.
    $wpmhSecretFile = icool_env('WPMH_AGENT_SECRET_FILE');
    if ($wpmhSecretFile !== null) {
        $wpmhSecret = (is_file($wpmhSecretFile) && is_readable($wpmhSecretFile))
            ? trim((string) file_get_contents($wpmhSecretFile))
            : '';
        // An unusable file is reported once by startup.sh, not on every request.
    } else {
        $wpmhSecret = (string) icool_env('WPMH_AGENT_SECRET', '');
    }
    if ($wpmhSecret !== '') {
        define('WPMH_AGENT_SECRET', $wpmhSecret);
    }
    unset($wpmhSecret, $wpmhSecretFile);
}
