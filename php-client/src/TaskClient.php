<?php

declare(strict_types=1);

use Google\Protobuf\Internal\Message;

interface TaskClient
{
    public function call(string $method, Message $request): Message;
}

final class InvalidTask extends RuntimeException {}
final class TaskNotFound extends RuntimeException {}
final class TaskAlreadyCompleted extends RuntimeException {}
final class GrpcFailure extends RuntimeException {}
final class NotImplemented extends RuntimeException {}
