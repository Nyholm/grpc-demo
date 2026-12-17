package main

import (
	"context"
	"testing"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestContract(t *testing.T) {
	s := &server{}
	ctx := context.Background()
	_, err := s.CreateTask(ctx, &tasksv1.CreateTaskRequest{})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("empty title: %v", err)
	}
	if details := status.Convert(err).Details(); len(details) != 1 {
		t.Fatalf("empty title details: %v", details)
	} else if d, ok := details[0].(*errdetails.BadRequest); !ok || len(d.FieldViolations) != 1 || d.FieldViolations[0].Field != "title" {
		t.Fatalf("empty title detail: %v", details)
	}
	first, err := s.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "one"})
	if err != nil {
		t.Fatal(err)
	}
	_, err = s.GetTask(ctx, &tasksv1.GetTaskRequest{Id: "missing"})
	if status.Code(err) != codes.NotFound || len(status.Convert(err).Details()) != 1 {
		t.Fatalf("missing task: %v", err)
	}
	if _, ok := status.Convert(err).Details()[0].(*errdetails.ErrorInfo); !ok {
		t.Fatalf("missing task detail: %v", err)
	}
	id := first.GetTask().GetId()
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
