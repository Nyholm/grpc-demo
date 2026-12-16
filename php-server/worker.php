<?php

declare(strict_types=1);

require __DIR__.'/vendor/autoload.php';
require __DIR__.'/src.php';

$db = new PDO('sqlite:/data/tasks.sqlite');
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec('PRAGMA busy_timeout = 5000');
$db->exec('PRAGMA journal_mode = WAL');
$db->exec('CREATE TABLE IF NOT EXISTS tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, body BLOB NOT NULL)');
$db->exec('CREATE TABLE IF NOT EXISTS idempotency (key TEXT PRIMARY KEY, body BLOB NOT NULL)');

$container = new Symfony\Component\DependencyInjection\ContainerBuilder();
$container->register(PDO::class, PDO::class)->setSynthetic(true)->setPublic(true);
$container->register(GrpcAdapter::class, GrpcAdapter::class)->setAutowired(true)->setPublic(true);
$container->compile();
$container->set(PDO::class, $db);
$adapter = $container->get(GrpcAdapter::class);
$restart = false;
$handler = static function (array $request) use ($adapter, &$restart): array {
    return $adapter->handle($request, $restart);
};
while (frankenphp_handle_request($handler)) {
    gc_collect_cycles();
    if ($restart) {
        break;
    }
}
