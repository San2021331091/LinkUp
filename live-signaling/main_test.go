package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fasthttp/websocket"
)

func TestLocalWebSocketSignalingFlow(t *testing.T) {
	supabase := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/auth/v1/user":
			ids := map[string]string{
				"Bearer host-token":   "host-user",
				"Bearer viewer-token": "viewer-user",
			}
			id := ids[r.Header.Get("Authorization")]
			if id == "" {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]string{"id": id})
		case r.URL.Path == "/rest/v1/live_streams":
			if r.Header.Get("Authorization") != "Bearer service-role-test-key" {
				http.Error(w, "forbidden", http.StatusForbidden)
				return
			}
			_ = json.NewEncoder(w).Encode([]map[string]string{
				{"creator_id": "host-user", "status": "live"},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer supabase.Close()

	t.Setenv("SUPABASE_URL", supabase.URL)
	t.Setenv("SUPABASE_ANON_KEY", "anon-test-key")
	t.Setenv("SUPABASE_SERVICE_ROLE_KEY", "service-role-test-key")
	t.Setenv("ICE_SERVERS_JSON", `[{"urls":"stun:stun.example.test:3478"}]`)

	shared := &memoryBusGroup{hosts: make(map[string]string)}
	hostServer := newSignalServer(context.Background(), newMemoryBus(shared))
	viewerServer := newSignalServer(context.Background(), newMemoryBus(shared))
	hostURL := startLocalApp(t, hostServer)
	viewerURL := startLocalApp(t, viewerServer)
	wsURL := hostURL + "/ws?room=test-stream&role="
	_, response, err := websocket.DefaultDialer.Dial(
		wsURL+"host",
		http.Header{"Authorization": []string{"Bearer rejected-token"}},
	)
	if err == nil {
		t.Fatal("invalid session token was accepted")
	}
	if response == nil || response.StatusCode != http.StatusUnauthorized {
		t.Fatalf("rejected session response = %v, want 401", response)
	}

	host := dialSignalClient(t, wsURL+"host", "host-token")
	defer host.Close()
	assertSignal(t, host, "joined", func(message signal) {
		if string(message.ICEServers) != `[{"urls":"stun:stun.example.test:3478"}]` {
			t.Errorf("ICE servers = %s", message.ICEServers)
		}
	})

	viewer := dialSignalClient(t, viewerURL+"/ws?room=test-stream&role=viewer", "viewer-token")
	assertSignal(t, viewer, "joined", nil)
	if err := viewer.WriteJSON(signal{Type: "ready"}); err != nil {
		t.Fatal(err)
	}
	joined := assertSignal(t, host, "viewer_joined", nil)
	if joined.ViewerID == "" {
		t.Fatal("viewer_joined did not include a viewer ID")
	}

	if err := host.WriteJSON(signal{Type: "offer", ViewerID: joined.ViewerID, SDP: "offer-sdp"}); err != nil {
		t.Fatal(err)
	}
	assertSignal(t, viewer, "offer", func(message signal) {
		if message.SDP != "offer-sdp" {
			t.Errorf("offer SDP = %q", message.SDP)
		}
	})
	if err := viewer.WriteJSON(signal{Type: "answer", SDP: "answer-sdp"}); err != nil {
		t.Fatal(err)
	}
	assertSignal(t, host, "answer", func(message signal) {
		if message.ViewerID != joined.ViewerID || message.SDP != "answer-sdp" {
			t.Errorf("answer = %+v", message)
		}
	})

	if err := viewer.Close(); err != nil {
		t.Fatal(err)
	}
	assertSignal(t, host, "viewer_left", func(message signal) {
		if message.ViewerID != joined.ViewerID {
			t.Errorf("viewer_left ID = %q, want %q", message.ViewerID, joined.ViewerID)
		}
	})
}

func TestRootRouteReturnsPlainText(t *testing.T) {
	shared := &memoryBusGroup{hosts: make(map[string]string)}
	signaling := newSignalServer(context.Background(), newMemoryBus(shared))
	defer signaling.Close()

	app := newApp(signaling)
	response, err := app.Test(httptest.NewRequest(http.MethodGet, "/", nil))
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()

	body, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	if response.StatusCode != http.StatusOK {
		t.Fatalf("root status = %d, want 200", response.StatusCode)
	}
	if !strings.HasPrefix(response.Header.Get("Content-Type"), "text/plain") {
		t.Fatalf("root content type = %q, want text/plain", response.Header.Get("Content-Type"))
	}
	if string(body) != "LinkUp live signaling service is running." {
		t.Fatalf("root body = %q", body)
	}
}

func startLocalApp(t *testing.T, signaling *signalServer) string {
	t.Helper()
	app := newApp(signaling)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	serverDone := make(chan error, 1)
	go func() { serverDone <- app.Listener(listener) }()
	t.Cleanup(func() {
		signaling.Close()
		_ = app.Shutdown()
		if err := <-serverDone; err != nil && !strings.Contains(err.Error(), "closed") {
			t.Errorf("Fiber server stopped unexpectedly: %v", err)
		}
	})

	baseURL := "http://" + listener.Addr().String()
	deadline := time.Now().Add(3 * time.Second)
	for {
		response, requestErr := http.Get(baseURL + "/health")
		if requestErr == nil {
			_ = response.Body.Close()
			if response.StatusCode != http.StatusOK {
				t.Fatalf("health status = %d, want 200", response.StatusCode)
			}
			return baseURL
		}
		if time.Now().After(deadline) {
			t.Fatalf("server did not start: %v", requestErr)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func dialSignalClient(t *testing.T, url, token string) *websocket.Conn {
	t.Helper()
	header := http.Header{"Authorization": []string{"Bearer " + token}}
	conn, response, err := websocket.DefaultDialer.Dial(url, header)
	if err != nil {
		if response != nil {
			t.Fatalf("connect signaling: %v (status %d)", err, response.StatusCode)
		}
		t.Fatalf("connect signaling: %v", err)
	}
	return conn
}

func assertSignal(t *testing.T, conn *websocket.Conn, expectedType string, check func(signal)) signal {
	t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	var message signal
	if err := conn.ReadJSON(&message); err != nil {
		t.Fatalf("read %s: %v", expectedType, err)
	}
	if message.Type != expectedType {
		t.Fatalf("message type = %q, want %q: %+v", message.Type, expectedType, message)
	}
	if check != nil {
		check(message)
	}
	return message
}

type memoryBusGroup struct {
	sync.Mutex
	hosts         map[string]string
	subscriptions []chan busMessage
}

type memoryBus struct {
	group    *memoryBusGroup
	messages chan busMessage
}

func newMemoryBus(group *memoryBusGroup) *memoryBus {
	messages := make(chan busMessage, 32)
	group.Lock()
	group.subscriptions = append(group.subscriptions, messages)
	group.Unlock()
	return &memoryBus{group: group, messages: messages}
}

func (b *memoryBus) Messages() <-chan busMessage {
	return b.messages
}

func (b *memoryBus) Publish(_ context.Context, event busMessage) error {
	b.group.Lock()
	defer b.group.Unlock()
	for _, subscription := range b.group.subscriptions {
		subscription <- event
	}
	return nil
}

func (b *memoryBus) RegisterHost(_ context.Context, roomID, lease string) error {
	b.group.Lock()
	defer b.group.Unlock()
	if b.group.hosts[roomID] != "" {
		return fmt.Errorf("a host is already connected")
	}
	b.group.hosts[roomID] = lease
	return nil
}

func (b *memoryBus) HostPresent(_ context.Context, roomID string) (bool, error) {
	b.group.Lock()
	defer b.group.Unlock()
	return b.group.hosts[roomID] != "", nil
}

func (b *memoryBus) RefreshHost(_ context.Context, roomID, lease string) error {
	b.group.Lock()
	defer b.group.Unlock()
	if b.group.hosts[roomID] != lease {
		return fmt.Errorf("host lease expired or was replaced")
	}
	return nil
}

func (b *memoryBus) UnregisterHost(_ context.Context, roomID, lease string) error {
	b.group.Lock()
	defer b.group.Unlock()
	if b.group.hosts[roomID] == lease {
		delete(b.group.hosts, roomID)
	}
	return nil
}

func (b *memoryBus) Close() error {
	return nil
}
