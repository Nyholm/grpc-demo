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
use Demo\Tasks\V1\TaskStatus;
use Google\Protobuf\Any;
use Google\Protobuf\Timestamp;
use Google\Rpc\BadRequest;
use Google\Rpc\BadRequest\FieldViolation;
use Google\Rpc\ErrorInfo;
use Google\Rpc\PreconditionFailure;
use Google\Rpc\PreconditionFailure\Violation;
use Google\Rpc\Status;
use Symfony\Contracts\Service\ResetInterface;

final class GrpcException extends RuntimeException
{
    public function __construct(string $message, int $code, public readonly array $details = [])
    {
        parent::__construct($message, $code);
    }
}

final class TaskService
{
    public function __construct(private readonly PDO $db) {}

    public function CreateTask(CreateTaskRequest $in): CreateTaskResponse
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
        $id = $this->db->query("INSERT INTO tasks(body) VALUES ('\\x') RETURNING id")->fetchColumn();
        $task = new Task(['id' => $id, 'title' => $in->getTitle(), 'status' => TaskStatus::TASK_STATUS_OPEN, 'created_at' => new Timestamp(['seconds' => time()]), 'payload' => $in->getPayload(), 'tags' => $in->getTags()]);
        $this->save($task);
        return new CreateTaskResponse(['task' => $task]);
    }

    public function GetTask(GetTaskRequest $in): GetTaskResponse
    {
        return new GetTaskResponse(['task' => $this->get($in->getId())]);
    }

    public function ListTasks(ListTasksRequest $in): ListTasksResponse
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
            $task->mergeFromString(stream_get_contents($body));
            $tasks[] = $task;
        }
        $end = $start + count($tasks);
        return new ListTasksResponse(['tasks' => $tasks, 'next_page_token' => $end < $total ? (string) $end : '']);
    }

    public function CompleteTask(CompleteTaskRequest $in): CompleteTaskResponse
    {
        $task = $this->get($in->getId(), true);
        if ($task->getStatus() === TaskStatus::TASK_STATUS_COMPLETED) {
            throw new GRPCException('task already completed', 9, [new PreconditionFailure(['violations' => [new Violation(['type' => 'TASK_COMPLETED', 'subject' => $in->getId(), 'description' => 'task already completed'])]])]);
        }
        $task->setStatus(TaskStatus::TASK_STATUS_COMPLETED);
        $this->save($task);
        return new CompleteTaskResponse(['task' => $task]);
    }

    private function get(string $id, bool $lock = false): Task
    {
        if (!preg_match('/^[1-9][0-9]*$/D', $id) || strlen($id) > 19 || (strlen($id) === 19 && strcmp($id, '9223372036854775807') > 0)) {
            throw new GRPCException('task not found', 5, [new ErrorInfo(['reason' => 'TASK_NOT_FOUND', 'domain' => 'demo.tasks.v1'])]);
        }
        $stmt = $this->db->prepare('SELECT body FROM tasks WHERE id = ?'.($lock ? ' FOR UPDATE' : ''));
        $stmt->execute([$id]);
        $body = $stmt->fetchColumn();
        if ($body === false) {
            throw new GRPCException('task not found', 5, [new ErrorInfo(['reason' => 'TASK_NOT_FOUND', 'domain' => 'demo.tasks.v1'])]);
        }
        $task = new Task();
        $task->mergeFromString(stream_get_contents($body));
        return $task;
    }

    private function save(Task $task): void
    {
        $stmt = $this->db->prepare('UPDATE tasks SET body = :body WHERE id = :id');
        $body = fopen('php://memory', 'r+');
        fwrite($body, $task->serializeToString());
        rewind($body);
        $stmt->bindValue(':body', $body, PDO::PARAM_LOB);
        $stmt->bindValue(':id', $task->getId());
        $stmt->execute();
    }
}

final class CallCounter implements ResetInterface
{
    public int $calls = 0;

    public function reset(): void
    {
        $this->calls = 0;
    }
}

final class GrpcAdapter
{
    private readonly string $workerId;

    public function __construct(private readonly PDO $db, private readonly TaskService $service, private readonly CallCounter $counter)
    {
        $this->workerId = bin2hex(random_bytes(8));
    }

    public function handle(array $request, bool &$restart): array
    {
        $method = $request['method'];
        $metadata = ['headers' => ['x-served-by' => 'php'], 'trailers' => ['x-demo-trailer' => 'done']];
        ++$this->counter->calls;
        try {
            [$name, $input] = match ($method) {
                '/demo.tasks.v1.TaskService/CreateTask' => ['CreateTask', new CreateTaskRequest()],
                '/demo.tasks.v1.TaskService/GetTask' => ['GetTask', new GetTaskRequest()],
                '/demo.tasks.v1.TaskService/ListTasks' => ['ListTasks', new ListTasksRequest()],
                '/demo.tasks.v1.TaskService/CompleteTask' => ['CompleteTask', new CompleteTaskRequest()],
                default => throw new GrpcException('unknown method', 12),
            };
            $input->mergeFromString($request['body']);
            error_log(json_encode(['worker_id' => $this->workerId, 'method' => $method, 'calls' => $this->counter->calls, 'service_id' => spl_object_id($this->service), 'pdo_id' => spl_object_id($this->db), 'title' => $input instanceof CreateTaskRequest ? $input->getTitle() : null, 'id' => $input instanceof GetTaskRequest || $input instanceof CompleteTaskRequest ? $input->getId() : null], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
            if ($name === 'CreateTask' || $name === 'CompleteTask') {
                $this->db->beginTransaction();
            }
            $response = $this->service->$name($input);
            if ($name === 'CreateTask' || $name === 'CompleteTask') {
                $this->db->commit();
            }
            return $metadata + ['body' => $response->serializeToString()];
        } catch (Throwable $e) {
            if (!$e instanceof PDOException || !self::connectionLost($e)) {
                try {
                    if ($this->db->inTransaction()) {
                        $this->db->rollBack();
                    }
                } catch (PDOException $rollback) {
                    $e = $rollback;
                }
            }
            if ($e instanceof PDOException) {
                $restart = self::connectionLost($e);
                error_log(json_encode(['worker_id' => $this->workerId, 'method' => $method, 'exception' => (string) $e], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
                return $metadata + ['error' => ['code' => 14, 'message' => 'Service temporarily unavailable.']];
            }
            $code = $e instanceof GrpcException ? $e->getCode() : 13;
            if (in_array($code, [2, 13, 14, 15], true) || !$e instanceof GrpcException) {
                $restart = true;
                error_log(json_encode(['worker_id' => $this->workerId, 'method' => $method, 'exception' => (string) $e], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE));
                return $metadata + ['error' => ['code' => $code, 'message' => 'Internal error.']];
            }
            $details = [];
            foreach ($e->details as $detail) {
                $any = new Any();
                $any->pack($detail);
                $details[] = $any;
            }
            $status = new Status(['code' => $code, 'message' => $e->getMessage(), 'details' => $details]);
            return $metadata + ['error' => ['code' => $code, 'message' => $e->getMessage(), 'status_bin' => $status->serializeToString()]];
        }
    }

    private static function connectionLost(PDOException $e): bool
    {
        $state = (string) ($e->errorInfo[0] ?? $e->getCode());
        return str_starts_with($state, '08') || in_array($state, ['57P01', '57P02', '57P03'], true)
            || ($state === 'HY000' && preg_match('/no connection to the server|server closed the connection unexpectedly|terminating connection/i', $e->getMessage()) === 1);
    }
}
