package main

import (
	"context"
	"fmt"
	"log"
	"net"
	"strconv"
	"sync"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/health"
	healthv1 "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/reflection"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"
)

type server struct {
	tasksv1.UnimplementedTaskServiceServer
	mu    sync.Mutex
	tasks []*tasksv1.Task
}

func (s *server) CreateTask(_ context.Context, req *tasksv1.CreateTaskRequest) (*tasksv1.CreateTaskResponse, error) {
	if req.Title == "" {
		return nil, status.Error(codes.InvalidArgument, "title must not be empty")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	task := &tasksv1.Task{Id: fmt.Sprint(len(s.tasks) + 1), Title: req.Title, Status: tasksv1.TaskStatus_TASK_STATUS_OPEN, CreatedAt: timestamppb.Now(), Payload: req.Payload, Tags: req.Tags}
	s.tasks = append(s.tasks, task)
	return &tasksv1.CreateTaskResponse{Task: proto.Clone(task).(*tasksv1.Task)}, nil
}

func (s *server) GetTask(_ context.Context, req *tasksv1.GetTaskRequest) (*tasksv1.GetTaskResponse, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	task, err := s.get(req.Id)
	if err != nil {
		return nil, err
	}
	return &tasksv1.GetTaskResponse{Task: proto.Clone(task).(*tasksv1.Task)}, nil
}

func (s *server) ListTasks(_ context.Context, req *tasksv1.ListTasksRequest) (*tasksv1.ListTasksResponse, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	start := 0
	if req.PageToken != "" {
		var err error
		start, err = strconv.Atoi(req.PageToken)
		if err != nil || start < 0 || start > len(s.tasks) {
			return nil, status.Error(codes.InvalidArgument, "invalid page token")
		}
	}
	if req.PageSize < 0 {
		return nil, status.Error(codes.InvalidArgument, "invalid page size")
	}
	end := len(s.tasks)
	if req.PageSize > 0 && int64(req.PageSize) < int64(end-start) {
		end = start + int(req.PageSize)
	}
	res := &tasksv1.ListTasksResponse{}
	for _, task := range s.tasks[start:end] {
		res.Tasks = append(res.Tasks, proto.Clone(task).(*tasksv1.Task))
	}
	if end < len(s.tasks) {
		res.NextPageToken = strconv.Itoa(end)
	}
	return res, nil
}

func (s *server) CompleteTask(_ context.Context, req *tasksv1.CompleteTaskRequest) (*tasksv1.CompleteTaskResponse, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	task, err := s.get(req.Id)
	if err != nil {
		return nil, err
	}
	if task.Status == tasksv1.TaskStatus_TASK_STATUS_COMPLETED {
		return nil, status.Error(codes.FailedPrecondition, "task already completed")
	}
	task.Status = tasksv1.TaskStatus_TASK_STATUS_COMPLETED
	return &tasksv1.CompleteTaskResponse{Task: proto.Clone(task).(*tasksv1.Task)}, nil
}

func (s *server) get(id string) (*tasksv1.Task, error) {
	n, err := strconv.Atoi(id)
	if err != nil || n < 1 || n > len(s.tasks) || strconv.Itoa(n) != id {
		return nil, status.Error(codes.NotFound, "task not found")
	}
	return s.tasks[n-1], nil
}

func main() {
	lis, err := net.Listen("tcp", ":50051")
	if err != nil {
		log.Fatal(err)
	}
	g := grpc.NewServer()
	tasksv1.RegisterTaskServiceServer(g, &server{})
	h := health.NewServer()
	h.SetServingStatus("", healthv1.HealthCheckResponse_SERVING)
	h.SetServingStatus("demo.tasks.v1.TaskService", healthv1.HealthCheckResponse_SERVING)
	healthv1.RegisterHealthServer(g, h)
	reflection.Register(g)
	log.Fatal(g.Serve(lis))
}
