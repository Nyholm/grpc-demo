package main

import (
	"bytes"
	"context"
	"flag"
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
	slow := flag.Bool("slow", false, "check the PHP slow-call timeout and recovery")
	flag.Parse()
	addr := os.Getenv("GRPC_TARGET")
	if addr == "" {
		addr = "go-server:50051"
	}
	conn, err := grpc.NewClient(addr, grpc.WithTransportCredentials(insecure.NewCredentials()), grpc.WithDefaultCallOptions(grpc.WaitForReady(true)))
	if err != nil {
		panic(err)
	}
	defer conn.Close()
	c := tasksv1.NewTaskServiceClient(conn)
	if os.Getenv("PARALLEL_ONLY") == "1" {
		if !checkParallel(c) {
			os.Exit(1)
		}
		return
	}
	sequence := 0
	newContext := func() (context.Context, context.CancelFunc) {
		sequence++
		ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("idempotency", fmt.Sprintf("%d-%d", time.Now().UnixNano(), sequence), "x-correlation-id", "demo"))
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
	ctx, cancel = labeledContext("worker-nonfatal")
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{})
	cancel()
	badDetails := status.Convert(err).Details()
	_, badOK := firstDetail[*errdetails.BadRequest](badDetails)
	check("empty title and BadRequest", status.Code(err) == codes.InvalidArgument && badOK)
	ctx, cancel = labeledContext("worker-after-nonfatal")
	_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
	cancel()
	check("after nonfatal", err == nil)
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
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "missing key"})
	cancel()
	check("missing idempotency", status.Code(err) == codes.InvalidArgument)
	key := fmt.Sprintf("replay-%d", time.Now().UnixNano())
	ctx, cancel = context.WithTimeout(metadata.NewOutgoingContext(context.Background(), metadata.Pairs("idempotency", key)), 15*time.Second)
	first, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "replay"})
	if err == nil {
		var replay *tasksv1.CreateTaskResponse
		replay, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "replay"})
		check("idempotency replay", err == nil && first.GetTask().GetId() == replay.GetTask().GetId())
	} else {
		check("idempotency replay", false)
	}
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "different"})
	check("idempotency mismatch", status.Code(err) == codes.InvalidArgument && status.Convert(err).Message() == "Idempotency key reused with a different request.")
	cancel()
	ctx, cancel = labeledContext("wire-replay")
	var wireFirst, wireReplay, wireDifferent []byte
	wireErr := conn.Invoke(ctx, tasksv1.TaskService_CreateTask_FullMethodName, []byte{0x0a, 0x01, 0x61}, &wireFirst, grpc.ForceCodec(rawCodec{}))
	wireReplayErr := conn.Invoke(ctx, tasksv1.TaskService_CreateTask_FullMethodName, []byte{0x0a, 0x01, 0x61, 0x12, 0x00}, &wireReplay, grpc.ForceCodec(rawCodec{}))
	check("wire equivalent", wireErr == nil && wireReplayErr == nil && len(wireFirst) > 0 && bytes.Equal(wireFirst, wireReplay))
	wireDifferentErr := conn.Invoke(ctx, tasksv1.TaskService_CreateTask_FullMethodName, []byte{0x0a, 0x01, 0x62}, &wireDifferent, grpc.ForceCodec(rawCodec{}))
	check("wire different", status.Code(wireDifferentErr) == codes.InvalidArgument && status.Convert(wireDifferentErr).Message() == "Idempotency key reused with a different request.")
	cancel()
	if os.Getenv("SKIP_HEALTH") == "1" {
		ctx, cancel = labeledContext("worker-poison")
		_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "__poison__"})
		cancel()
		check("unexpected error is masked", status.Code(err) == codes.Internal && status.Convert(err).Message() == "Internal error.")
		ctx, cancel = labeledContext("worker-recovered")
		_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
		cancel()
		check("worker recovers", err == nil)
		ctx, cancel = newContext()
		var response []byte
		err = conn.Invoke(ctx, tasksv1.TaskService_CreateTask_FullMethodName, []byte{0x0a, 0x01, 0x61, 0xff}, &response, grpc.ForceCodec(rawCodec{}))
		cancel()
		check("corrupt body is masked", status.Code(err) == codes.Internal && status.Convert(err).Message() == "Internal error.")
	}
	if *slow {
		ctx, cancel = labeledContext("worker-slow")
		started := time.Now()
		_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "__slow__"})
		elapsed := time.Since(started)
		cancel()
		fmt.Printf("slow call: code=%s elapsed=%s error=%v\n", status.Code(err), elapsed, err)
		check("slow call deadline", status.Code(err) == codes.DeadlineExceeded && elapsed >= 3*time.Second && elapsed <= 5*time.Second)
		recoveryStart := time.Now()
		for {
			base, baseCancel := labeledContext("worker-after-slow")
			ctx, cancel = context.WithTimeout(base, 500*time.Millisecond)
			_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
			cancel()
			baseCancel()
			fmt.Printf("slow recovery: code=%s elapsed=%s since_call=%s error=%v\n", status.Code(err), time.Since(recoveryStart), time.Since(started), err)
			if err == nil || time.Since(recoveryStart) >= 10*time.Second {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		check("slow worker recovers", err == nil && time.Since(recoveryStart) < 10*time.Second)
	}
	if failed {
		os.Exit(1)
	}
}

func labeledContext(label string) (context.Context, context.CancelFunc) {
	ctx := metadata.NewOutgoingContext(context.Background(), metadata.Pairs("idempotency", fmt.Sprintf("%s-%d", label, time.Now().UnixNano()), "x-correlation-id", label))
	return context.WithTimeout(ctx, 15*time.Second)
}

func checkParallel(c tasksv1.TaskServiceClient) bool {
	ctx, cancel := labeledContext("poison-disabled")
	_, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "__poison__"})
	cancel()
	if err != nil {
		fmt.Println("FAIL poison disabled:", err)
		return false
	}
	ctx, cancel = labeledContext("parallel-before")
	before, err := c.ListTasks(ctx, &tasksv1.ListTasksRequest{})
	cancel()
	if err != nil {
		fmt.Println("FAIL parallel baseline:", err)
		return false
	}
	existing := make(map[string]bool, len(before.GetTasks()))
	for _, task := range before.GetTasks() {
		existing[task.GetId()] = true
	}
	const count = 20
	type result struct {
		id  string
		err error
	}
	results := make(chan result, count)
	run := time.Now().UnixNano()
	for i := 0; i < count; i++ {
		go func(i int) {
			label := fmt.Sprintf("parallel-%d-%d", run, i)
			ctx, cancel := labeledContext(label)
			defer cancel()
			created, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: label})
			results <- result{created.GetTask().GetId(), err}
		}(i)
	}
	ids := make(map[string]bool, count)
	for i := 0; i < count; i++ {
		result := <-results
		if result.err != nil || result.id == "" || ids[result.id] || existing[result.id] {
			fmt.Println("FAIL parallel create:", result.err, result.id)
			return false
		}
		ids[result.id] = true
	}
	ctx, cancel = labeledContext("parallel-after")
	after, err := c.ListTasks(ctx, &tasksv1.ListTasksRequest{})
	cancel()
	if err != nil || len(after.GetTasks()) != len(before.GetTasks())+count {
		fmt.Printf("FAIL parallel count: before=%d after=%d err=%v\n", len(before.GetTasks()), len(after.GetTasks()), err)
		return false
	}
	for _, task := range after.GetTasks() {
		delete(ids, task.GetId())
	}
	if len(ids) != 0 {
		fmt.Printf("FAIL parallel list missing %d created tasks\n", len(ids))
		return false
	}
	fmt.Printf("PASS parallel create and count (%d)\n", count)
	return true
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
