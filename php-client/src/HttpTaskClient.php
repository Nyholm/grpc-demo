<?php

declare(strict_types=1);

use Google\Protobuf\Internal\Message;

final class HttpTaskClient implements TaskClient
{
    public function call(string $method, Message $request): Message
    {
        throw new NotImplemented('HTTP gRPC client is not implemented');
    }
}
