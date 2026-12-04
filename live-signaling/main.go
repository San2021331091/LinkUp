package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/gofiber/fiber/v2"
	"github.com/gofiber/websocket/v2"
	"github.com/joho/godotenv"
)

type signal struct {
	Type       string          `json:"type"`
	ViewerID   string          `json:"viewer_id,omitempty"`
	SDP        string          `json:"sdp,omitempty"`
	Error      string          `json:"error,omitempty"`
	ICEServers json.RawMessage `json:"ice_servers,omitempty"`
	ChatKind   string          `json:"kind,omitempty"`
	Text       string          `json:"text,omitempty"`
	Sticker    string          `json:"sticker,omitempty"`
	SenderID   string          `json:"sender_id,omitempty"`
	SenderRole string          `json:"sender_role,omitempty"`
	SentAt     string          `json:"sent_at,omitempty"`
}

type client struct {
	conn       *websocket.Conn
	role       string
	uid        string
	room       string
	id         string
	lease      string
	mu         sync.Mutex
	lastChatAt time.Time
}

func (c *client) send(message signal) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.conn.WriteJSON(message)
}

type room struct {
	host    *client
	viewers map[string]*client
}

type signalServer struct {
	sync.Mutex
	items  map[string]*room
	bus    signalBus
	ctx    context.Context
	cancel context.CancelFunc
}

func main() {
	if err := loadLocalEnv(); err != nil {
		log.Fatal(err)
	}
	bus, err := newRedisBus(context.Background(), os.Getenv("REDIS_URL"))
	if err != nil {
		log.Fatal(err)
	}
	defer bus.Close()

	signaling := newSignalServer(context.Background(), bus)
	defer signaling.Close()

	app := newApp(signaling)
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}
	log.Fatal(app.Listen("0.0.0.0:" + port))
}

func loadLocalEnv() error {
	values, err := godotenv.Read("../.env")
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return fmt.Errorf("read local environment file: %w", err)
	}
	for _, name := range []string{
		"SUPABASE_URL",
		"SUPABASE_ANON_KEY",
		"SUPABASE_SERVICE_ROLE_KEY",
		"REDIS_URL",
		"ICE_SERVERS_JSON",
	} {
		if _, exists := os.LookupEnv(name); exists {
			continue
		}
		if value, exists := values[name]; exists {
			if err := os.Setenv(name, value); err != nil {
				return fmt.Errorf("set %s from local environment file: %w", name, err)
			}
		}
	}
	return nil
}

func newSignalServer(parent context.Context, bus signalBus) *signalServer {
	ctx, cancel := context.WithCancel(parent)
	server := &signalServer{
		items:  make(map[string]*room),
		bus:    bus,
		ctx:    ctx,
		cancel: cancel,
	}
	go server.consumeBus()
	return server
}

func (s *signalServer) Close() {
	s.cancel()
}

func newApp(signaling *signalServer) *fiber.App {
	app := fiber.New(fiber.Config{DisableStartupMessage: true})
	app.Get("/", func(c *fiber.Ctx) error {
		return c.SendString("LinkUp live signaling service is running.")
	})
	app.Get("/health", func(c *fiber.Ctx) error {
		return c.JSON(fiber.Map{"ok": true})
	})
	app.Use("/ws", func(c *fiber.Ctx) error {
		if websocket.IsWebSocketUpgrade(c) {
			uid, err := authenticate(c.Get("Authorization"))
			if err != nil {
				return c.Status(fiber.StatusUnauthorized).JSON(fiber.Map{"error": "Invalid or missing session"})
			}
			c.Locals("uid", uid)
			return c.Next()
		}
		return fiber.ErrUpgradeRequired
	})
	app.Get("/ws", websocket.New(signaling.handleSocket))
	return app
}

func authenticate(header string) (string, error) {
	if !strings.HasPrefix(header, "Bearer ") {
		return "", fmt.Errorf("missing bearer token")
	}
	base := strings.TrimRight(os.Getenv("SUPABASE_URL"), "/")
	key := os.Getenv("SUPABASE_ANON_KEY")
	if base == "" || key == "" {
		return "", fmt.Errorf("supabase auth is not configured")
	}
	req, err := http.NewRequest(http.MethodGet, base+"/auth/v1/user", nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", header)
	req.Header.Set("apikey", key)
	client := &http.Client{Timeout: 8 * time.Second}
	res, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return "", fmt.Errorf("session rejected")
	}
	var user struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(res.Body).Decode(&user); err != nil || user.ID == "" {
		return "", fmt.Errorf("invalid user response")
	}
	return user.ID, nil
}

func (s *signalServer) handleSocket(conn *websocket.Conn) {
	uid, _ := conn.Locals("uid").(string)
	query := conn.Query("room")
	role := conn.Query("role")
	if query == "" || (role != "host" && role != "viewer") {
		_ = conn.WriteJSON(signal{Type: "error", Error: "room and role are required"})
		_ = conn.Close()
		return
	}
	c := &client{conn: conn, role: role, uid: uid, room: query, id: uid}
	if role == "viewer" {
		c.id = fmt.Sprintf("%s-%d", uid, time.Now().UnixNano())
	}
	if err := authorizeRoom(c); err != nil {
		_ = conn.WriteJSON(signal{Type: "error", Error: err.Error()})
		_ = conn.Close()
		return
	}
	if err := s.join(c); err != nil {
		_ = conn.WriteJSON(signal{Type: "error", Error: err.Error()})
		_ = conn.Close()
		return
	}
	defer s.leave(c)
	ice := configuredICEServers()
	if err := c.send(signal{Type: "joined", ViewerID: c.id, ICEServers: ice}); err != nil {
		return
	}
	if c.role == "host" {
		if err := s.bus.Publish(s.ctx, busMessage{
			RoomID: c.room,
			Type:   "host_joined",
			FromID: c.id,
		}); err != nil {
			_ = c.send(signal{Type: "error", Error: "could not announce host presence"})
			return
		}

		leaseCtx, cancelLease := context.WithCancel(s.ctx)
		defer cancelLease()
		go s.refreshHostLease(leaseCtx, c)
	}

	for {
		var message signal
		if err := conn.ReadJSON(&message); err != nil {
			return
		}
		if err := s.relay(c, message); err != nil {
			messageType := "error"
			if message.Type == "chat" {
				messageType = "chat_error"
			}
			_ = c.send(signal{Type: messageType, Error: err.Error()})
		}
	}
}

func (s *signalServer) refreshHostLease(ctx context.Context, c *client) {
	ticker := time.NewTicker(hostLeaseRefreshInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := s.bus.RefreshHost(ctx, c.room, c.lease); err != nil {
				log.Printf("refresh live host lease: %v", err)
			}
		}
	}
}

func authorizeRoom(c *client) error {
	base := strings.TrimRight(os.Getenv("SUPABASE_URL"), "/")
	key := os.Getenv("SUPABASE_SERVICE_ROLE_KEY")
	if base == "" || key == "" {
		return fmt.Errorf("live signaling is not configured")
	}
	endpoint, err := url.Parse(base + "/rest/v1/live_streams")
	if err != nil {
		return err
	}
	query := endpoint.Query()
	query.Set("select", "creator_id,status")
	query.Set("id", "eq."+c.room)
	endpoint.RawQuery = query.Encode()
	req, err := http.NewRequest(http.MethodGet, endpoint.String(), nil)
	if err != nil {
		return err
	}
	req.Header.Set("apikey", key)
	req.Header.Set("Authorization", "Bearer "+key)
	res, err := (&http.Client{Timeout: 8 * time.Second}).Do(req)
	if err != nil {
		return fmt.Errorf("could not verify live stream")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("could not verify live stream")
	}
	var streams []struct {
		CreatorID string `json:"creator_id"`
		Status    string `json:"status"`
	}
	if err := json.NewDecoder(res.Body).Decode(&streams); err != nil || len(streams) != 1 {
		return fmt.Errorf("live stream was not found")
	}
	if c.role == "host" && streams[0].CreatorID != c.uid {
		return fmt.Errorf("only the creator can publish this stream")
	}
	if c.role == "viewer" && streams[0].Status != "live" {
		return fmt.Errorf("this stream is not live")
	}
	if c.role == "host" && streams[0].Status == "ended" {
		return fmt.Errorf("this stream has ended")
	}
	return nil
}

func (s *signalServer) join(c *client) error {
	if c.role == "host" {
		c.lease = c.id + ":" + time.Now().UTC().Format(time.RFC3339Nano)
		if err := s.bus.RegisterHost(s.ctx, c.room, c.lease); err != nil {
			return err
		}
		s.Lock()
		r := s.getRoom(c.room)
		if r.host != nil {
			s.Unlock()
			_ = s.bus.UnregisterHost(s.ctx, c.room, c.lease)
			return fmt.Errorf("a host is already connected")
		}
		r.host = c
		s.Unlock()
	} else {
		present, err := s.bus.HostPresent(s.ctx, c.room)
		if err != nil {
			return fmt.Errorf("could not check live host presence")
		}
		if !present {
			return fmt.Errorf("the host is not connected")
		}
		s.Lock()
		r := s.getRoom(c.room)
		r.viewers[c.id] = c
		s.Unlock()
		present, err = s.bus.HostPresent(s.ctx, c.room)
		if err != nil || !present {
			s.Lock()
			if current := s.items[c.room]; current != nil {
				delete(current.viewers, c.id)
				if current.host == nil && len(current.viewers) == 0 {
					delete(s.items, c.room)
				}
			}
			s.Unlock()
			return fmt.Errorf("the host is not connected")
		}
	}
	return nil
}

func (s *signalServer) getRoom(id string) *room {
	r := s.items[id]
	if r == nil {
		r = &room{viewers: make(map[string]*client)}
		s.items[id] = r
	}
	return r
}

func (s *signalServer) relay(sender *client, message signal) error {
	event := busMessage{RoomID: sender.room, FromID: sender.id}
	switch {
	case sender.role == "host" && message.Type == "offer" && message.ViewerID != "" && message.SDP != "":
		event.Type = "signal"
		event.TargetID = message.ViewerID
		event.Message = message
	case sender.role == "viewer" && message.Type == "ready":
		event.Type = "viewer_ready"
	case sender.role == "viewer" && message.Type == "answer" && message.SDP != "":
		message.ViewerID = sender.id
		event.Type = "signal"
		event.TargetID = sender.uid
		event.Message = message
	case message.Type == "chat":
		if time.Since(sender.lastChatAt) < 400*time.Millisecond {
			return fmt.Errorf("please wait before sending another live chat message")
		}
		message.SenderID = sender.uid
		message.SenderRole = sender.role
		message.SentAt = time.Now().UTC().Format(time.RFC3339Nano)
		switch message.ChatKind {
		case "text":
			message.Text = strings.TrimSpace(message.Text)
			if message.Text == "" || utf8.RuneCountInString(message.Text) > 500 {
				return fmt.Errorf("live comments must be between 1 and 500 characters")
			}
			message.Sticker = ""
		case "sticker":
			message.Text = ""
			message.Sticker = strings.ToLower(strings.TrimSpace(message.Sticker))
			if !isLiveSticker(message.Sticker) {
				return fmt.Errorf("this live sticker is not available")
			}
		default:
			return fmt.Errorf("live chat message type is not supported")
		}
		sender.lastChatAt = time.Now()
		event.Type = "chat"
		event.Message = message
	default:
		return fmt.Errorf("unsupported signaling message")
	}
	if err := s.bus.Publish(s.ctx, event); err != nil {
		return fmt.Errorf("could not relay signaling message")
	}
	return nil
}

func (s *signalServer) leave(c *client) {
	s.Lock()
	r := s.items[c.room]
	if r == nil {
		s.Unlock()
		return
	}
	event := busMessage{RoomID: c.room, FromID: c.id}
	if c.role == "host" && r.host == c {
		r.host = nil
		event.Type = "host_left"
	} else if c.role == "viewer" {
		delete(r.viewers, c.id)
		event.Type = "viewer_left"
	}
	if r.host == nil && len(r.viewers) == 0 {
		delete(s.items, c.room)
	}
	s.Unlock()
	if c.role == "host" {
		if err := s.bus.UnregisterHost(s.ctx, c.room, c.lease); err != nil {
			log.Printf("remove live host lease: %v", err)
		}
	}
	if err := s.bus.Publish(s.ctx, event); err != nil {
		log.Printf("publish live peer disconnect: %v", err)
	}
}

func (s *signalServer) consumeBus() {
	for {
		select {
		case <-s.ctx.Done():
			return
		case event, ok := <-s.bus.Messages():
			if !ok {
				return
			}
			s.handleBusMessage(event)
		}
	}
}

func (s *signalServer) handleBusMessage(event busMessage) {
	s.Lock()
	r := s.items[event.RoomID]
	switch event.Type {
	case "host_joined":
		viewerIDs := make([]string, 0)
		if r != nil {
			for id := range r.viewers {
				viewerIDs = append(viewerIDs, id)
			}
		}
		s.Unlock()
		for _, id := range viewerIDs {
			if err := s.bus.Publish(s.ctx, busMessage{
				RoomID: event.RoomID,
				Type:   "viewer_ready",
				FromID: id,
			}); err != nil {
				log.Printf("announce waiting viewer: %v", err)
			}
		}
		return
	case "host_left":
		viewers := make([]*client, 0)
		if r != nil {
			for _, viewer := range r.viewers {
				viewers = append(viewers, viewer)
			}
		}
		s.Unlock()
		for _, viewer := range viewers {
			_ = viewer.send(signal{Type: "host_left"})
		}
		return
	case "viewer_ready":
		var host *client
		if r != nil {
			host = r.host
		}
		s.Unlock()
		if host != nil {
			_ = host.send(signal{Type: "viewer_joined", ViewerID: event.FromID})
		}
		return
	case "viewer_left":
		var host *client
		if r != nil {
			host = r.host
		}
		s.Unlock()
		if host != nil {
			_ = host.send(signal{Type: "viewer_left", ViewerID: event.FromID})
		}
		return
	case "signal":
		var target *client
		if r != nil {
			if r.host != nil && r.host.id == event.TargetID {
				target = r.host
			} else {
				target = r.viewers[event.TargetID]
			}
		}
		s.Unlock()
		if target != nil {
			_ = target.send(event.Message)
		}
		return
	case "chat":
		recipients := make([]*client, 0)
		if r != nil {
			if r.host != nil {
				recipients = append(recipients, r.host)
			}
			for _, viewer := range r.viewers {
				recipients = append(recipients, viewer)
			}
		}
		s.Unlock()
		for _, recipient := range recipients {
			_ = recipient.send(event.Message)
		}
		return
	default:
		s.Unlock()
	}
}

func isLiveSticker(value string) bool {
	switch value {
	case "heart", "laugh", "clap", "fire", "share":
		return true
	default:
		return false
	}
}

func configuredICEServers() json.RawMessage {
	value := os.Getenv("ICE_SERVERS_JSON")
	if json.Valid([]byte(value)) && strings.HasPrefix(strings.TrimSpace(value), "[") {
		return json.RawMessage(value)
	}
	return json.RawMessage(`[{"urls":"stun:stun.l.google.com:19302"}]`)
}
