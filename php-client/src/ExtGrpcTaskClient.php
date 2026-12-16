<?php

declare(strict_types=1);

use Demo\Tasks\V1\TaskServiceClient;
use Google\Protobuf\Internal\Message;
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
        [$response, $status] = $this->client->$method($request, [], ['timeout' => 3000000])->wait();
        if ($status->code !== \Grpc\STATUS_OK) {
            throw match ($status->code) {
                \Grpc\STATUS_INVALID_ARGUMENT => new InvalidTask($status->details, $status->code),
                \Grpc\STATUS_NOT_FOUND => new TaskNotFound($status->details, $status->code),
                \Grpc\STATUS_FAILED_PRECONDITION => new TaskAlreadyCompleted($status->details, $status->code),
                default => new GrpcFailure($status->details, $status->code),
            };
        }

        return $response;
    }
}
