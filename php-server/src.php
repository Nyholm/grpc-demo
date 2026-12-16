<?php

declare(strict_types=1);

use Demo\Tasks\V1\CompleteTaskRequest;
use Demo\Tasks\V1\CompleteTaskResponse;
use Demo\Tasks\V1\CreateTaskRequest;
use Demo\Tasks\V1\CreateTaskResponse;
use Demo\Tasks\V1\GetTaskRequest;
use Demo\Tasks\V1\GetTaskResponse;
use Demo\Tasks\V1\ListTasksRequest;
use Demo\Tasks\V1\ListTasksResponse;
use Demo\Tasks\V1\Task;
use Demo\Tasks\V1\TaskServiceInterface;
use Demo\Tasks\V1\TaskStatus;
use Google\Protobuf\Any;
use Google\Protobuf\Timestamp;
use Google\Rpc\BadRequest;
use Google\Rpc\BadRequest\FieldViolation;
use Google\Rpc\ErrorInfo;
use Google\Rpc\PreconditionFailure;
use Google\Rpc\PreconditionFailure\Violation;
use Google\Rpc\Status;
use Spiral\RoadRunner\GRPC\Context;
use Spiral\RoadRunner\GRPC\ContextInterface;
use Spiral\RoadRunner\GRPC\Exception\GRPCException;
use Spiral\RoadRunner\GRPC\Exception\GRPCExceptionInterface;
use Spiral\RoadRunner\GRPC\Invoker;
use Spiral\RoadRunner\GRPC\ServiceWrapper;

final class TaskService implements TaskServiceInterface
{
    public function __construct(private readonly PDO $db) {}

    public function CreateTask(ContextInterface $ctx, CreateTaskRequest $in): CreateTaskResponse
    {
        if (getenv('GRPC_POISON') === '1' && $in->getTitle() === '__poison__') {
            throw new TypeError('poisoned worker');
        }
        if (getenv('GRPC_SLOW') === '1' && $in->getTitle() === '__slow__') {
            sleep(10);
        }
        if ($in->getTitle() === '') {
            throw new GRPCException('title must not be empty', 3, [new BadRequest(['field_violations' => [new FieldViolation(['field' => 'title', 'description' => 'required'])]])]);
        }
        $this->db->exec("INSERT INTO tasks(body) VALUES (x'')");
        $id = $this->db->lastInsertId();
        $task = new Task(['id' => $id, 'title' => $in->getTitle(), 'status' => TaskStatus::TASK_STATUS_OPEN, 'created_at' => new Timestamp(['seconds' => time()]), 'payload' => $in->getPayload(), 'tags' => $in->getTags()]);
        $this->save($task);
        return new CreateTaskResponse(['task' => $task]);
    }

    public function GetTask(ContextInterface $ctx, GetTaskRequest $in): GetTaskResponse
    {
        return new GetTaskResponse(['task' => $this->get($in->getId())]);
    }

    public function ListTasks(ContextInterface $ctx, ListTasksRequest $in): ListTasksResponse
    {
        $size = $in->getPageSize();
        $token = $in->getPageToken();
        $total = (int) $this->db->query('SELECT COUNT(*) FROM tasks')->fetchColumn();
        if ($size < 0 || ($token !== '' && (!preg_match('/^\+?[0-9]+$/D', $token) || (float) $token > $total))) {
            throw new GRPCException($size < 0 ? 'invalid page size' : 'invalid page token', 3);
        }
        $start = $token === '' ? 0 : (int) $token;
        $limit = $size === 0 ? $total : $size;
        $stmt = $this->db->prepare('SELECT body FROM tasks ORDER BY id LIMIT :limit OFFSET :start');
        $stmt->bindValue(':limit', $limit, PDO::PARAM_INT);
        $stmt->bindValue(':start', $start, PDO::PARAM_INT);
        $stmt->execute();
        $tasks = [];
        foreach ($stmt->fetchAll(PDO::FETCH_COLUMN) as $body) {
            $task = new Task();
            $task->mergeFromString($body);
            $tasks[] = $task;
        }
        $end = $start + count($tasks);
        return new ListTasksResponse(['tasks' => $tasks, 'next_page_token' => $end < $total ? (string) $end : '']);
    }

    public function CompleteTask(ContextInterface $ctx, CompleteTaskRequest $in): CompleteTaskResponse
    {
        $task = $this->get($in->getId());
        if ($task->getStatus() === TaskStatus::TASK_STATUS_COMPLETED) {
            throw new GRPCException('task already completed', 9, [new PreconditionFailure(['violations' => [new Violation(['type' => 'TASK_COMPLETED', 'subject' => $in->getId(), 'description' => 'task already completed'])]])]);
        }
        $task->setStatus(TaskStatus::TASK_STATUS_COMPLETED);
        $this->save($task);
        return new CompleteTaskResponse(['task' => $task]);
    }

    private function get(string $id): Task
    {
        $stmt = $this->db->prepare('SELECT body FROM tasks WHERE id = ?');
        $stmt->execute([$id]);
        $body = $stmt->fetchColumn();
        if (!preg_match('/^[1-9][0-9]*$/D', $id) || $body === false) {
            throw new GRPCException('task not found', 5, [new ErrorInfo(['reason' => 'TASK_NOT_FOUND', 'domain' => 'demo.tasks.v1'])]);
        }
        $task = new Task();
        $task->mergeFromString($body);
        return $task;
    }

    private function save(Task $task): void
    {
        $stmt = $this->db->prepare('UPDATE tasks SET body = :body WHERE id = :id');
        $stmt->bindValue(':body', $task->serializeToString(), PDO::PARAM_LOB);
        $stmt->bindValue(':id', $task->getId());
        $stmt->execute();
    }
}

final class CorrelationIdInterceptor
{
    private readonly string $workerId;

    public function __construct()
    {
        $this->workerId = bin2hex(random_bytes(8));
    }

    public function handle(ContextInterface $context, string $method, callable $next): string
    {
        error_log(json_encode(['worker_id' => $this->workerId, 'correlation_id' => $context->getValue('x-correlation-id')[0] ?? '', 'method' => $method], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
        return $next();
    }
}

final class IdempotencyInterceptor
{
    public function __construct(private readonly PDO $db) {}

    public function handle(ContextInterface $context, string $method, string $requestBody, callable $next): string
    {
        $key = $context->getValue('idempotency')[0] ?? '';
        if ($method === 'CreateTask' && $key === '') {
            throw new GRPCException('idempotency key required', 3);
        }
        if ($method === 'CreateTask') {
            $request = new CreateTaskRequest();
            $request->mergeFromString($requestBody);
            $hash = hash('sha256', $request->serializeToString());
        }
        if ($method === 'CreateTask' || $method === 'CompleteTask') {
            $this->db->exec('BEGIN IMMEDIATE');
        }
        if ($method === 'CreateTask') {
            $stmt = $this->db->prepare('SELECT request_hash, body FROM idempotency WHERE key = ?');
            $stmt->execute([$key]);
            $cached = $stmt->fetch(PDO::FETCH_ASSOC);
            if ($cached !== false) {
                if (!hash_equals($cached['request_hash'], $hash)) {
                    throw new GRPCException('Idempotency key reused with a different request.', 3);
                }
                $this->db->exec('COMMIT');
                return $cached['body'];
            }
        }
        $body = $next();
        if ($method === 'CreateTask') {
            $stmt = $this->db->prepare('INSERT INTO idempotency(key, request_hash, created_at, body) VALUES (:key, :hash, :created_at, :body)');
            $stmt->bindValue(':key', $key);
            $stmt->bindValue(':hash', $hash);
            $stmt->bindValue(':created_at', time(), PDO::PARAM_INT);
            $stmt->bindValue(':body', $body, PDO::PARAM_LOB);
            $stmt->execute();
        }
        if ($method === 'CreateTask' || $method === 'CompleteTask') {
            $this->db->exec('COMMIT');
        }
        return $body;
    }
}

final class GrpcAdapter
{
    private readonly ServiceWrapper $service;
    private readonly CorrelationIdInterceptor $correlation;
    private readonly IdempotencyInterceptor $idempotency;

    public function __construct(private readonly PDO $db)
    {
        $this->service = new ServiceWrapper(new Invoker(), TaskServiceInterface::class, new TaskService($db));
        $this->correlation = new CorrelationIdInterceptor();
        $this->idempotency = new IdempotencyInterceptor($db);
    }

    public function handle(array $request, bool &$restart): array
    {
        $correlation = $request['metadata']['x-correlation-id'][0] ?? '';
        try {
            $parts = explode('/', ltrim($request['method'], '/'));
            if (count($parts) !== 2 || $parts[0] !== $this->service->getName()) {
                throw new GRPCException('unknown service', 12);
            }
            $method = $parts[1];
            $context = new Context($request['metadata']);
            $call = fn () => $this->service->invoke($method, $context, $request['body']);
            $call = fn () => $this->idempotency->handle($context, $method, $request['body'], $call);
            $call = fn () => $this->correlation->handle($context, $method, $call);
            return ['body' => $call()];
        } catch (Throwable $e) {
            if ($this->db->inTransaction()) {
                $this->db->rollBack();
            }
            if ($e instanceof PDOException) {
                error_log(json_encode(['correlation_id' => $correlation, 'exception' => (string) $e], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
                return ['error' => ['code' => 14, 'message' => 'Service temporarily unavailable.']];
            }
            $code = $e instanceof GRPCExceptionInterface ? $e->getCode() : 13;
            if (in_array($code, [2, 13, 14, 15], true) || !$e instanceof GRPCExceptionInterface) {
                $restart = true;
                error_log(json_encode(['correlation_id' => $correlation, 'exception' => (string) $e], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
                return ['error' => ['code' => $code, 'message' => 'Internal error.']];
            }
            $details = [];
            foreach ($e->getDetails() as $detail) {
                $any = new Any();
                $any->pack($detail);
                $details[] = $any;
            }
            $status = new Status(['code' => $code, 'message' => $e->getMessage(), 'details' => $details]);
            return ['error' => ['code' => $code, 'message' => $e->getMessage(), 'status_bin' => $status->serializeToString()]];
        }
    }
}
