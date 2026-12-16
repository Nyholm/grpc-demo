<?php

declare(strict_types=1);

use Google\Protobuf\Internal\Message;
use Google\Rpc\BadRequest;
use Google\Rpc\Status;
use Symfony\Component\HttpClient\CurlHttpClient;
use Symfony\Contracts\HttpClient\Exception\TransportExceptionInterface;

final class HttpTaskClient implements TaskClient
{
    private CurlHttpClient $client;

    public function __construct(private readonly string $target)
    {
        $this->client = new CurlHttpClient();
    }

    public function call(string $method, Message $request): Message
    {
        $class = match ($method) {
            'CreateTask' => \Demo\Tasks\V1\CreateTaskResponse::class,
            'GetTask' => \Demo\Tasks\V1\GetTaskResponse::class,
            'ListTasks' => \Demo\Tasks\V1\ListTasksResponse::class,
            'CompleteTask' => \Demo\Tasks\V1\CompleteTaskResponse::class,
            default => throw new GrpcFailure('Unknown gRPC method', 12),
        };
        $message = $request->serializeToString();
        try {
            $response = $this->client->request('POST', 'http://'.$this->target.'/demo.tasks.v1.TaskService/'.$method, [
                'http_version' => '2.0',
                'headers' => [
                    'content-type' => 'application/grpc',
                    'te' => 'trailers',
                    'grpc-timeout' => '3000000u',
                    'idempotency' => $_SERVER['HTTP_IDEMPOTENCY'] ?? bin2hex(random_bytes(16)),
                    'x-correlation-id' => $_SERVER['HTTP_X_CORRELATION_ID'] ?? 'demo',
                ],
                'body' => "\x00".pack('N', strlen($message)).$message,
                'max_duration' => 3,
            ]);
            $body = $response->getContent(false);
            $headers = $response->getInfo('trailers') + $response->getHeaders(false);
        } catch (TransportExceptionInterface $e) {
            throw new GrpcFailure('gRPC transport failed', 14, $e);
        }
        $rawCode = $headers['grpc-status'][0] ?? null;
        if (!is_string($rawCode) || !preg_match('/^(?:[0-9]|1[0-6])$/D', $rawCode)) {
            throw new GrpcFailure('Missing or invalid gRPC status', 2);
        }
        $code = (int) $rawCode;
        if ($code !== 0) {
            $message = rawurldecode($headers['grpc-message'][0] ?? '');
            $error = match ($code) {
                3 => new InvalidTask($message, $code),
                5 => new TaskNotFound($message, $code),
                9 => new TaskAlreadyCompleted($message, $code),
                default => new GrpcFailure($message, $code),
            };
            if (isset($headers['grpc-status-details-bin'][0])) {
                $details = base64_decode($headers['grpc-status-details-bin'][0], true);
                if ($details === false) {
                    throw new GrpcFailure('Invalid gRPC status details', 2);
                }
                new BadRequest();
                $rich = new Status();
                $rich->mergeFromString($details);
                $error->details = json_decode($rich->serializeToJsonString(), true, flags: JSON_THROW_ON_ERROR)['details'] ?? [];
            }
            throw $error;
        }
        if (strlen($body) < 5 || $body[0] !== "\x00" || unpack('N', substr($body, 1, 4))[1] !== strlen($body) - 5) {
            throw new GrpcFailure('Invalid gRPC response frame', 2);
        }
        $message = new $class();
        $message->mergeFromString(substr($body, 5));
        return $message;
    }
}
