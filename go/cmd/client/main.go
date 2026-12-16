package main

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"reflect"
	"time"

	tasksv1 "github.com/Nyholm/grpc-demo/go/gen/demo/tasks/v1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
)

func main() {
	addr := os.Getenv("GRPC_TARGET")
	if addr == "" { addr = "go-server:50051" }
	conn, err := grpc.NewClient(addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil { panic(err) }
	defer conn.Close()
	c := tasksv1.NewTaskServiceClient(conn)
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	failed := false
	check := func(name string, ok bool) { if ok { fmt.Println("PASS", name) } else { fmt.Println("FAIL", name); failed = true } }
	created, err := c.CreateTask(ctx, &tasksv1.CreateTaskRequest{Title: "demo", Payload: []byte{0, 255}, Tags: []string{"one", "two"}})
	check("create", err == nil && created.GetTask().GetId() != "" && created.GetTask().GetStatus() == tasksv1.TaskStatus_TASK_STATUS_OPEN)
	id := created.GetTask().GetId()
	got, err := c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: id})
	check("get and fidelity", err == nil && got.GetTask().GetTitle() == "demo" && bytes.Equal(got.GetTask().GetPayload(), []byte{0, 255}) && reflect.DeepEqual(got.GetTask().GetTags(), []string{"one", "two"}) && got.GetTask().GetCreatedAt() != nil)
	listed, err := c.ListTasks(ctx, &tasksv1.ListTasksRequest{PageSize: 1})
	check("list", err == nil && len(listed.GetTasks()) == 1)
	completed, err := c.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	check("complete", err == nil && completed.GetTask().GetStatus() == tasksv1.TaskStatus_TASK_STATUS_COMPLETED)
	_, err = c.CreateTask(ctx, &tasksv1.CreateTaskRequest{})
	check("empty title", status.Code(err) == codes.InvalidArgument)
	_, err = c.GetTask(ctx, &tasksv1.GetTaskRequest{Id: "missing"})
	check("unknown id", status.Code(err) == codes.NotFound)
	_, err = c.CompleteTask(ctx, &tasksv1.CompleteTaskRequest{Id: id})
	check("already completed", status.Code(err) == codes.FailedPrecondition)
	if failed { os.Exit(1) }
}
