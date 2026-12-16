package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"log"
	"net"
	"strconv"
	"sync"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/health"
	healthv1 "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/reflection"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/protoadapt"
	"google.golang.org/protobuf/types/known/timestamppb"
)

type server struct {
	tasksv1.UnimplementedTaskServiceServer
	mu            sync.Mutex
	tasks         []*tasksv1.Task
	idempotencyMu sync.Mutex
	responses     map[string]cachedResponse
}

type cachedResponse struct {
	hash     [32]byte
	response *tasksv1.CreateTaskResponse
}

func detail(code codes.Code, message string, d protoadapt.MessageV1) error {
	s, err := status.New(code, message).WithDetails(d)
	if err != nil {
		return status.Error(codes.Internal, "Internal error.")
	}
	return s.Err()
}

func (s *server) intercept(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
	if info.FullMethod != tasksv1.TaskService_CreateTask_FullMethodName {
		return handler(ctx, req)
	}
	keys := metadata.ValueFromIncomingContext(ctx, "idempotency")
	if len(keys) == 0 || keys[0] == "" {
		return nil, status.Error(codes.InvalidArgument, "idempotency key required")
	}
	body, err := proto.MarshalOptions{Deterministic: true}.Marshal(req.(proto.Message))
	if err != nil {
		return nil, status.Error(codes.Internal, "Internal error.")
	}
	hash := sha256.Sum256(body)
	s.idempotencyMu.Lock()
	defer s.idempotencyMu.Unlock()
	if cached, ok := s.responses[keys[0]]; ok {
		if cached.hash != hash {
			return nil, status.Error(codes.InvalidArgument, "Idempotency key reused with a different request.")
		}
		return proto.Clone(cached.response), nil
	}
	response, err := handler(ctx, req)
	if err == nil {
		if s.responses == nil {
			s.responses = make(map[string]cachedResponse)
		}
		if len(s.responses) >= 10000 {
			for key := range s.responses {
				delete(s.responses, key)
				break
			}
		}
		s.responses[keys[0]] = cachedResponse{hash: hash, response: proto.Clone(response.(*tasksv1.CreateTaskResponse)).(*tasksv1.CreateTaskResponse)}
	}
	return response, err
}

func (s *server) CreateTask(_ context.Context, req *tasksv1.CreateTaskRequest) (*tasksv1.CreateTaskResponse, error) {
	if req.Title == "" {
		return nil, detail(codes.InvalidArgument, "title must not be empty", &errdetails.BadRequest{FieldViolations: []*errdetails.BadRequest_FieldViolation{{Field: "title", Description: "required"}}})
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
		return nil, detail(codes.FailedPrecondition, "task already completed", &errdetails.PreconditionFailure{Violations: []*errdetails.PreconditionFailure_Violation{{Type: "TASK_COMPLETED", Subject: req.Id, Description: "task already completed"}}})
	}
	task.Status = tasksv1.TaskStatus_TASK_STATUS_COMPLETED
	return &tasksv1.CompleteTaskResponse{Task: proto.Clone(task).(*tasksv1.Task)}, nil
}

func (s *server) get(id string) (*tasksv1.Task, error) {
	n, err := strconv.Atoi(id)
	if err != nil || n < 1 || n > len(s.tasks) || strconv.Itoa(n) != id {
		return nil, detail(codes.NotFound, "task not found", &errdetails.ErrorInfo{Reason: "TASK_NOT_FOUND", Domain: "demo.tasks.v1"})
	}
	return s.tasks[n-1], nil
}

func main() {
	lis, err := net.Listen("tcp", ":50051")
	if err != nil {
		log.Fatal(err)
	}
	s := &server{}
	g := grpc.NewServer(grpc.UnaryInterceptor(s.intercept))
	tasksv1.RegisterTaskServiceServer(g, s)
	h := health.NewServer()
	h.SetServingStatus("", healthv1.HealthCheckResponse_SERVING)
	h.SetServingStatus("demo.tasks.v1.TaskService", healthv1.HealthCheckResponse_SERVING)
	healthv1.RegisterHealthServer(g, h)
	reflection.Register(g)
	log.Fatal(g.Serve(lis))
}
