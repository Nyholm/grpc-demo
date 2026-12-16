<?php

declare(strict_types=1);

use Demo\Tasks\V1\TaskServiceClient;
use Google\Protobuf\Internal\Message;
use Google\Rpc\BadRequest;
use Google\Rpc\ErrorInfo;
use Google\Rpc\PreconditionFailure;
use Google\Rpc\Status;
use Grpc\Channel;
use Grpc\ChannelCredentials;

final class ExtGrpcTaskClient implements TaskClient
{
    private TaskServiceClient $client;

    public function __construct(string $target)
    {
        $channel = new Channel($target, ['credentials' => ChannelCredentials::createInsecure()]);
        $this->client = new TaskServiceClient($target, [], $channel);
    }

    public function call(string $method, Message $request): Message
    {
        $metadata = [
            'authorization' => [$_SERVER['HTTP_X_DEMO_AUTHORIZATION'] ?? 'Bearer demo'],
            'idempotency' => [$_SERVER['HTTP_IDEMPOTENCY'] ?? bin2hex(random_bytes(16))],
            'x-correlation-id' => [$_SERVER['HTTP_X_CORRELATION_ID'] ?? 'demo'],
        ];
        [$response, $status] = $this->client->$method($request, $metadata, ['timeout' => 3000000])->wait();
        if ($status->code !== \Grpc\STATUS_OK) {
            $error = match ($status->code) {
                \Grpc\STATUS_INVALID_ARGUMENT => new InvalidTask($status->details, $status->code),
                \Grpc\STATUS_NOT_FOUND => new TaskNotFound($status->details, $status->code),
                \Grpc\STATUS_FAILED_PRECONDITION => new TaskAlreadyCompleted($status->details, $status->code),
                default => new GrpcFailure($status->details, $status->code),
            };
            if (isset($status->metadata['grpc-status-details-bin'][0])) {
                new BadRequest();
                new ErrorInfo();
                new PreconditionFailure();
                $rich = new Status();
                $rich->mergeFromString($status->metadata['grpc-status-details-bin'][0]);
                $error->details = json_decode($rich->serializeToJsonString(), true, flags: JSON_THROW_ON_ERROR)['details'] ?? [];
            }
            throw $error;
        }

        return $response;
    }
}
