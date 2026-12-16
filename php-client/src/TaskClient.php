<?php

declare(strict_types=1);

use Google\Protobuf\Internal\Message;

interface TaskClient
{
    public function call(string $method, Message $request): Message;
}

class GrpcError extends RuntimeException { public array $details = []; }
final class InvalidTask extends GrpcError {}
final class TaskNotFound extends GrpcError {}
final class TaskAlreadyCompleted extends GrpcError {}
final class GrpcFailure extends GrpcError {}
final class NotImplemented extends RuntimeException {}
