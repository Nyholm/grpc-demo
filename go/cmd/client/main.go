package main

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"reflect"
	"time"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	healthv1 "google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func main() {
	addr := os.Getenv("GRPC_TARGET")
	if addr == "" {
		addr = "go-server:50051"
	}
	conn, err := grpc.NewClient(addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		panic(err)
	}
	defer conn.Close()
	c := tasksv1.NewTaskServiceClient(conn)
	sequence := 0
	newContext := func() (context.Context, context.CancelFunc) {
		sequence++
		ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer demo", "idempotency", fmt.Sprintf("%d-%d", time.Now().UnixNano(), sequence), "x-correlation-id", "demo"))
		return context.WithTimeout(ctx, 15*time.Second)
	}
	failed := false
	check := func(name string, ok bool) {
		if ok {
			fmt.Println("PASS", name)
		} else {
			fmt.Println("FAIL", name)
			failed = true
		}
	}
	ctx, cancel := newContext()
	if os.Getenv("SKIP_HEALTH") != "1" {
		health, err := healthv1.NewHealthClient(conn).Check(ctx, &healthv1.HealthCheckRequest{Service: "demo.tasks.v1.TaskService"})
		check("health", err == nil && health.GetStatus() == healthv1.HealthCheckResponse_SERVING)
	}
	cancel()
	ctx, cancel = newContext()
	created, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "demo", Payload: []byte{0, 255}, Tags: []string{"one", "two"}})
	cancel()
	check("create", err == nil && created.GetTask().GetId() != "" && created.GetTask().GetStatus() == tasksv1.TaskStatus_TASK_STATUS_OPEN)
	id := created.GetTask().GetId()
	ctx, cancel = newContext()
	got, err := c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
	cancel()
	check("get and fidelity", err == nil && got.GetTask().GetTitle() == "demo" && bytes.Equal(got.GetTask().GetPayload(), []byte{0, 255}) && reflect.DeepEqual(got.GetTask().GetTags(), []string{"one", "two"}) && got.GetTask().GetCreatedAt() != nil)
	ctx, cancel = newContext()
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "second"})
	cancel()
	check("create second", err == nil)
	ctx, cancel = newContext()
	listed, err := c.ListTasks(ctx, &tasksv1.ListTasksRequest{PageSize: 1})
	cancel()
	check("list", err == nil && len(listed.GetTasks()) == 1 && listed.GetNextPageToken() != "")
	ctx, cancel = newContext()
	next, err := c.ListTasks(ctx, &tasksv1.ListTasksRequest{PageSize: 1, PageToken: listed.GetNextPageToken()})
	cancel()
	check("next page", err == nil && len(next.GetTasks()) == 1 && len(listed.GetTasks()) == 1 && next.GetTasks()[0].GetId() != listed.GetTasks()[0].GetId())
	ctx, cancel = newContext()
	completed, err := c.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	cancel()
	check("complete", err == nil && completed.GetTask().GetStatus() == tasksv1.TaskStatus_TASK_STATUS_COMPLETED)
	ctx, cancel = newContext()
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{})
	cancel()
	badDetails := status.Convert(err).Details()
	_, badOK := firstDetail[*errdetails.BadRequest](badDetails)
	check("empty title and BadRequest", status.Code(err) == codes.InvalidArgument && badOK)
	ctx, cancel = newContext()
	_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: "missing"})
	cancel()
	notFoundDetails := status.Convert(err).Details()
	_, notFoundOK := firstDetail[*errdetails.ErrorInfo](notFoundDetails)
	check("unknown id and ErrorInfo", status.Code(err) == codes.NotFound && notFoundOK)
	ctx, cancel = newContext()
	_, err = c.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	cancel()
	preconditionDetails := status.Convert(err).Details()
	_, preconditionOK := firstDetail[*errdetails.PreconditionFailure](preconditionDetails)
	check("already completed and PreconditionFailure", status.Code(err) == codes.FailedPrecondition && preconditionOK)
	ctx, cancel = context.WithTimeout(context.Background(), 15*time.Second)
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "missing auth"})
	cancel()
	check("missing authorization", status.Code(err) == codes.Unauthenticated)
	ctx, cancel = context.WithTimeout(metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer demo")), 15*time.Second)
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "missing key"})
	cancel()
	check("missing idempotency", status.Code(err) == codes.InvalidArgument)
	ctx, cancel = context.WithTimeout(context.Background(), 15*time.Second)
	_, err = c.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	cancel()
	check("complete without authorization", status.Code(err) == codes.Unauthenticated)
	key := fmt.Sprintf("replay-%d", time.Now().UnixNano())
	ctx, cancel = context.WithTimeout(metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer demo", "idempotency", key)), 15*time.Second)
	first, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "replay"})
	if err == nil {
		var replay *tasksv1.CreateTaskResponse
		replay, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "replay"})
		check("idempotency replay", err == nil && first.GetTask().GetId() == replay.GetTask().GetId())
	} else {
		check("idempotency replay", false)
	}
	cancel()
	if os.Getenv("SKIP_HEALTH") == "1" {
		ctx, cancel = newContext()
		_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "__poison__"})
		cancel()
		check("unexpected error is masked", status.Code(err) == codes.Internal && status.Convert(err).Message() == "Internal error.")
		ctx, cancel = newContext()
		_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
		cancel()
		check("worker recovers", err == nil)
		ctx, cancel = newContext()
		var response []byte
		err = conn.Invoke(ctx, tasksv1.TaskService_CreateTask_FullMethodName, []byte{0x0a, 0x05, 0xff}, &response, grpc.ForceCodec(rawCodec{}))
		cancel()
		check("corrupt body is masked", status.Code(err) == codes.Internal && status.Convert(err).Message() == "Internal error.")
	}
	if failed {
		os.Exit(1)
	}
}

type rawCodec struct{}

func (rawCodec) Name() string                       { return "proto" }
func (rawCodec) Marshal(v any) ([]byte, error)      { return v.([]byte), nil }
func (rawCodec) Unmarshal(data []byte, v any) error { *v.(*[]byte) = data; return nil }

func firstDetail[T any](details []any) (T, bool) {
	var zero T
	if len(details) == 0 {
		return zero, false
	}
	detail, ok := details[0].(T)
	return detail, ok
}
