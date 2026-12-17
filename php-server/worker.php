<?php

declare(strict_types=1);

require __DIR__.'/vendor/autoload.php';
require __DIR__.'/src.php';
require __DIR__.'/Kernel.php';

$kernel = new Kernel(getenv('APP_ENV'), false);
$kernel->boot();
$container = $kernel->getContainer();
$db = $container->get(PDO::class);
$db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
$db->exec('CREATE TABLE IF NOT EXISTS tasks (id BIGSERIAL PRIMARY KEY, body BYTEA NOT NULL)');
$adapter = $container->get(GrpcAdapter::class);
$resetter = $container->get('services_resetter');
$restart = false;
$handler = static function (array $request) use ($adapter, $resetter, &$restart): array {
    try {
        return $adapter->handle($request, $restart);
    } finally {
        $resetter->reset();
    }
};
while (frankenphp_handle_request($handler)) {
    gc_collect_cycles();
    if ($restart) {
        break;
    }
}
