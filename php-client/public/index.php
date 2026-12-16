<?php

declare(strict_types=1);

use Demo\Tasks\V1\CompleteTaskRequest;
use Demo\Tasks\V1\CreateTaskRequest;
use Demo\Tasks\V1\GetTaskRequest;
use Demo\Tasks\V1\ListTasksRequest;

require __DIR__.'/../vendor/autoload.php';
require __DIR__.'/../src/TaskClient.php';
require __DIR__.'/../src/ExtGrpcTaskClient.php';
require __DIR__.'/../src/HttpTaskClient.php';

$client = match (getenv('GRPC_CLIENT') ?: 'ext') {
    'ext' => new ExtGrpcTaskClient(getenv('GRPC_TARGET') ?: 'go-server:50051'),
    'http' => new HttpTaskClient(),
    default => throw new InvalidArgumentException('GRPC_CLIENT must be ext or http'),
};

$handler = static function () use ($client): void {
    header('Content-Type: application/json');
    try {
        $path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
        $verb = $_SERVER['REQUEST_METHOD'];
        if ($verb === 'POST' && $path === '/tasks') {
            $request = new CreateTaskRequest();
            try {
                $request->mergeFromJsonString(file_get_contents('php://input'));
            } catch (Throwable $e) {
                throw new InvalidTask('Invalid JSON task', 0, $e);
            }
            $response = $client->call('CreateTask', $request);
            http_response_code(201);
        } elseif ($verb === 'GET' && $path === '/tasks') {
            $size = filter_var($_GET['page_size'] ?? '0', FILTER_VALIDATE_INT);
            if ($size === false || $size < 0 || $size > 2147483647) {
                throw new InvalidTask('Invalid page_size');
            }
            $token = $_GET['page_token'] ?? '';
            if (!is_string($token)) {
                throw new InvalidTask('Invalid page_token');
            }
            $request = new ListTasksRequest(['page_size' => $size, 'page_token' => $token]);
            $response = $client->call('ListTasks', $request);
        } elseif (preg_match('#^/tasks/([^/]+)(/complete)?$#', (string) $path, $matches) === 1) {
            $id = rawurldecode($matches[1]);
            if ($verb === 'POST' && isset($matches[2])) {
                $response = $client->call('CompleteTask', new CompleteTaskRequest(['id' => $id]));
            } elseif ($verb === 'GET' && !isset($matches[2])) {
                $response = $client->call('GetTask', new GetTaskRequest(['id' => $id]));
            } else {
                throw new TaskNotFound('Route not found');
            }
        } else {
            throw new TaskNotFound('Route not found');
        }
        echo $response->serializeToJsonString();
    } catch (Throwable $e) {
        http_response_code(match (true) {
            $e instanceof InvalidTask => 400,
            $e instanceof TaskNotFound => 404,
            $e instanceof TaskAlreadyCompleted => 409,
            $e instanceof NotImplemented => 501,
            $e instanceof GrpcFailure && $e->getCode() === 16 => 401,
            $e instanceof GrpcFailure => 502,
            default => 500,
        });
        echo json_encode(['error' => $e->getMessage(), 'grpc_code' => $e instanceof GrpcError ? $e->getCode() : 0, 'details' => $e instanceof GrpcError ? $e->details : []], JSON_THROW_ON_ERROR);
    }
};

while (frankenphp_handle_request($handler)) {
    gc_collect_cycles();
}
