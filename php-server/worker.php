<?php

declare(strict_types=1);

require __DIR__.'/vendor/autoload.php';
require __DIR__.'/src.php';

$db = new PDO(getenv('DATABASE_DSN'));
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec('CREATE TABLE IF NOT EXISTS tasks (id BIGSERIAL PRIMARY KEY, body BYTEA NOT NULL)');
$adapter = new GrpcAdapter($db);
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
