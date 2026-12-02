<?php
declare(strict_types=1);

header('Content-Type: text/plain; charset=utf-8');

function readyEnv(string $name, string $default = ''): string
{
    $fileName = getenv($name . '_FILE');
    if ($fileName !== false && $fileName !== '') {
        $value = @file_get_contents($fileName);
        return $value === false ? '' : rtrim($value, "\r\n");
    }

    $value = getenv($name);
    return $value === false ? $default : $value;
}

function readyFlag(string $name, bool $default): bool
{
    $value = readyEnv($name, $default ? '1' : '0');
    return filter_var($value, FILTER_VALIDATE_BOOLEAN);
}

function notReady(string $component): never
{
    error_log('[icool-ready] dependency unavailable: ' . $component);
    http_response_code(503);
    echo "not ready\n";
    exit;
}

function parseDatabaseEndpoint(string $endpoint): array
{
    $host = $endpoint;
    $port = 3306;
    $socket = null;

    if (preg_match('/^\[([^]]+)](?::([0-9]+))?$/', $endpoint, $matches) === 1) {
        $host = $matches[1];
        $port = isset($matches[2]) ? (int) $matches[2] : $port;
    } elseif (preg_match('/^([^:]+):([0-9]+)$/', $endpoint, $matches) === 1) {
        $host = $matches[1];
        $port = (int) $matches[2];
    } elseif (preg_match('#^([^:]+):(/.+)$#', $endpoint, $matches) === 1) {
        $host = $matches[1];
        $socket = $matches[2];
    }

    return [$host, $port, $socket];
}

if (readyFlag('ICOOL_READY_CHECK_CORE', true)) {
    $coreDirectory = '/opt/icool/wordpress';
    if (
        !is_dir($coreDirectory)
        || !is_writable($coreDirectory)
        || !is_dir($coreDirectory . '/wp-admin')
        || !is_writable($coreDirectory . '/wp-admin')
        || !is_file($coreDirectory . '/wp-config.php')
        || !is_readable($coreDirectory . '/wp-config.php')
    ) {
        notReady('wordpress-core');
    }
}

if (readyFlag('ICOOL_READY_CHECK_CONTENT', true)) {
    $contentDirectory = '/var/www/site-data/wp-content';
    if (!is_dir($contentDirectory) || !is_writable($contentDirectory)) {
        notReady('wp-content');
    }
}

if (readyFlag('ICOOL_READY_CHECK_DB', true)) {
    [$databaseHost, $databasePort, $databaseSocket] = parseDatabaseEndpoint(readyEnv('WORDPRESS_DB_HOST'));
    mysqli_report(MYSQLI_REPORT_OFF);
    $database = mysqli_init();
    if ($database === false) {
        notReady('database');
    }
    $database->options(MYSQLI_OPT_CONNECT_TIMEOUT, 2);
    $connected = @$database->real_connect(
        $databaseHost,
        readyEnv('WORDPRESS_DB_USER'),
        readyEnv('WORDPRESS_DB_PASSWORD'),
        readyEnv('WORDPRESS_DB_NAME'),
        $databasePort,
        $databaseSocket,
    );
    if (!$connected || $database->query('SELECT 1') === false) {
        notReady('database');
    }
    $database->close();
}

$redisHost = readyEnv('WORDPRESS_REDIS_HOST');
$redisMode = strtolower(readyEnv('ICOOL_READY_CHECK_REDIS', 'auto'));
$checkRedis = $redisMode === 'auto'
    ? $redisHost !== ''
    : filter_var($redisMode, FILTER_VALIDATE_BOOLEAN);

if ($checkRedis) {
    if ($redisHost === '' || !class_exists('Redis')) {
        notReady('redis');
    }

    try {
        $redis = new Redis();
        if (!$redis->connect($redisHost, (int) readyEnv('WORDPRESS_REDIS_PORT', '6379'), 2.0)) {
            notReady('redis');
        }

        $redisUsername = readyEnv('WORDPRESS_REDIS_USERNAME');
        $redisPassword = readyEnv('WORDPRESS_REDIS_PASSWORD');
        if ($redisUsername !== '' || $redisPassword !== '') {
            $credentials = $redisUsername !== '' ? [$redisUsername, $redisPassword] : $redisPassword;
            if (!$redis->auth($credentials)) {
                notReady('redis');
            }
        }

        if (!$redis->select((int) readyEnv('WORDPRESS_REDIS_DATABASE', '0'))) {
            notReady('redis');
        }
        $pong = $redis->ping();
        if ($pong !== true && $pong !== '+PONG') {
            notReady('redis');
        }
        $redis->close();
    } catch (Throwable) {
        notReady('redis');
    }
}

echo "ready\n";
