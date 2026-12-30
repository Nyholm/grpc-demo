<?php
// GENERATED CODE -- DO NOT EDIT!

namespace Demo\Tasks\V1;

/**
 */
class TaskServiceClient extends \Grpc\BaseStub {

    /**
     * @param string $hostname hostname
     * @param array $opts channel options
     * @param \Grpc\Channel $channel (optional) re-use channel object
     */
    public function __construct($hostname, $opts, $channel = null) {
        parent::__construct($hostname, $opts, $channel);
    }

    /**
     * @param \Demo\Tasks\V1\CreateTaskRequest $argument input argument
     * @param array $metadata metadata
     * @param array $options call options
     * @return \Grpc\UnaryCall<\Demo\Tasks\V1\CreateTaskResponse>
     */
    public function CreateTask(\Demo\Tasks\V1\CreateTaskRequest $argument,
      $metadata = [], $options = []) {
        return $this->_simpleRequest('/demo.tasks.v1.TaskService/CreateTask',
        $argument,
        ['\Demo\Tasks\V1\CreateTaskResponse', 'decode'],
        $metadata, $options);
    }

    /**
     * @param \Demo\Tasks\V1\GetTaskRequest $argument input argument
     * @param array $metadata metadata
     * @param array $options call options
     * @return \Grpc\UnaryCall<\Demo\Tasks\V1\GetTaskResponse>
     */
    public function GetTask(\Demo\Tasks\V1\GetTaskRequest $argument,
      $metadata = [], $options = []) {
        return $this->_simpleRequest('/demo.tasks.v1.TaskService/GetTask',
        $argument,
        ['\Demo\Tasks\V1\GetTaskResponse', 'decode'],
        $metadata, $options);
    }

    /**
     * @param \Demo\Tasks\V1\ListTasksRequest $argument input argument
     * @param array $metadata metadata
     * @param array $options call options
     * @return \Grpc\UnaryCall<\Demo\Tasks\V1\ListTasksResponse>
     */
    public function ListTasks(\Demo\Tasks\V1\ListTasksRequest $argument,
      $metadata = [], $options = []) {
        return $this->_simpleRequest('/demo.tasks.v1.TaskService/ListTasks',
        $argument,
        ['\Demo\Tasks\V1\ListTasksResponse', 'decode'],
        $metadata, $options);
    }

    /**
     * @param \Demo\Tasks\V1\CompleteTaskRequest $argument input argument
     * @param array $metadata metadata
     * @param array $options call options
     * @return \Grpc\UnaryCall<\Demo\Tasks\V1\CompleteTaskResponse>
     */
    public function CompleteTask(\Demo\Tasks\V1\CompleteTaskRequest $argument,
      $metadata = [], $options = []) {
        return $this->_simpleRequest('/demo.tasks.v1.TaskService/CompleteTask',
        $argument,
        ['\Demo\Tasks\V1\CompleteTaskResponse', 'decode'],
        $metadata, $options);
    }

}
