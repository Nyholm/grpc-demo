package main

import (
	"context"
	"testing"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func TestContract(t *testing.T) {
	s := &server{}
	info := &grpc.UnaryServerInfo{FullMethod: tasksv1.TaskService_CreateTask_FullMethodName}
	create := func(ctx context.Context, req any) (any, error) {
		return s.CreateTask(ctx, req.(*tasksv1.CreateTaskRequest))
	}
	ctx := metadata.NewIncomingContext(context.Background(), metadata.Pairs("authorization", "Bearer demo", "idempotency", "key"))
	if _, err := s.intercept(context.Background(), &tasksv1.CreateTaskRequest{}, info, create); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("missing authorization: %v", err)
	}
	noKey := metadata.NewIncomingContext(context.Background(), metadata.Pairs("authorization", "Bearer demo"))
	if _, err := s.intercept(noKey, &tasksv1.CreateTaskRequest{}, info, create); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("missing idempotency: %v", err)
	}
	_, err := s.intercept(ctx, &tasksv1.CreateTaskRequest{}, info, create)
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("empty title: %v", err)
	}
	if details := status.Convert(err).Details(); len(details) != 1 {
		t.Fatalf("empty title details: %v", details)
	} else if d, ok := details[0].(*errdetails.BadRequest); !ok || len(d.FieldViolations) != 1 || d.FieldViolations[0].Field != "title" {
		t.Fatalf("empty title detail: %v", details)
	}
	first, err := s.intercept(ctx, &tasksv1.CreateTaskRequest{Title: "one"}, info, create)
	if err != nil {
		t.Fatal(err)
	}
	second, err := s.intercept(ctx, &tasksv1.CreateTaskRequest{Title: "two"}, info, create)
	if err != nil || second.(*tasksv1.CreateTaskResponse).GetTask().GetId() != first.(*tasksv1.CreateTaskResponse).GetTask().GetId() {
		t.Fatalf("idempotency replay: %v %v", second, err)
	}
	_, err = s.GetTask(ctx, &tasksv1.GetTaskRequest{Id: "missing"})
	if status.Code(err) != codes.NotFound || len(status.Convert(err).Details()) != 1 {
		t.Fatalf("missing task: %v", err)
	}
	if _, ok := status.Convert(err).Details()[0].(*errdetails.ErrorInfo); !ok {
		t.Fatalf("missing task detail: %v", err)
	}
	id := first.(*tasksv1.CreateTaskResponse).GetTask().GetId()
	if _, err := s.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id}); err != nil {
		t.Fatal(err)
	}
	_, err = s.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	if status.Code(err) != codes.FailedPrecondition || len(status.Convert(err).Details()) != 1 {
		t.Fatalf("completed task: %v", err)
	}
	if _, ok := status.Convert(err).Details()[0].(*errdetails.PreconditionFailure); !ok {
		t.Fatalf("completed task detail: %v", err)
	}
}
