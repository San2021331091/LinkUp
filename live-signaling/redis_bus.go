package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"time"

	"github.com/redis/go-redis/v9"
)

const (
	redisSignalChannel       = "linkup:live-signaling"
	hostLeaseTTL             = 30 * time.Second
	hostLeaseRefreshInterval = 10 * time.Second
)

type busMessage struct {
	RoomID   string `json:"room_id"`
	Type     string `json:"type"`
	FromID   string `json:"from_id,omitempty"`
	TargetID string `json:"target_id,omitempty"`
	Message  signal `json:"message,omitempty"`
}

type signalBus interface {
	Messages() <-chan busMessage
	Publish(context.Context, busMessage) error
	RegisterHost(context.Context, string, string) error
	HostPresent(context.Context, string) (bool, error)
	RefreshHost(context.Context, string, string) error
	UnregisterHost(context.Context, string, string) error
	Close() error
}

type redisSignalBus struct {
	client   *redis.Client
	pubsub   *redis.PubSub
	messages chan busMessage
	ctx      context.Context
	cancel   context.CancelFunc
}

func newRedisBus(parent context.Context, address string) (*redisSignalBus, error) {
	if address == "" {
		return nil, fmt.Errorf("REDIS_URL is required for shared live signaling")
	}
	options, err := redis.ParseURL(address)
	if err != nil {
		return nil, fmt.Errorf("invalid REDIS_URL: %w", err)
	}
	client := redis.NewClient(options)
	if err := client.Ping(parent).Err(); err != nil {
		_ = client.Close()
		return nil, fmt.Errorf("connect to Redis: %w", err)
	}

	ctx, cancel := context.WithCancel(parent)
	pubsub := client.Subscribe(ctx, redisSignalChannel)
	if _, err := pubsub.Receive(ctx); err != nil {
		cancel()
		_ = pubsub.Close()
		_ = client.Close()
		return nil, fmt.Errorf("subscribe to live signaling: %w", err)
	}

	bus := &redisSignalBus{
		client:   client,
		pubsub:   pubsub,
		messages: make(chan busMessage, 256),
		ctx:      ctx,
		cancel:   cancel,
	}
	go bus.readMessages()
	return bus, nil
}

func (b *redisSignalBus) Messages() <-chan busMessage {
	return b.messages
}

func (b *redisSignalBus) readMessages() {
	for message := range b.pubsub.Channel() {
		var event busMessage
		if err := json.Unmarshal([]byte(message.Payload), &event); err != nil {
			log.Printf("discard invalid Redis signaling message: %v", err)
			continue
		}
		select {
		case b.messages <- event:
		case <-b.ctx.Done():
			return
		}
	}
}

func (b *redisSignalBus) Publish(ctx context.Context, event busMessage) error {
	payload, err := json.Marshal(event)
	if err != nil {
		return err
	}
	return b.client.Publish(ctx, redisSignalChannel, payload).Err()
}

func (b *redisSignalBus) RegisterHost(ctx context.Context, roomID, lease string) error {
	registered, err := b.client.SetNX(ctx, hostLeaseKey(roomID), lease, hostLeaseTTL).Result()
	if err != nil {
		return err
	}
	if !registered {
		return fmt.Errorf("a host is already connected")
	}
	return nil
}

func (b *redisSignalBus) HostPresent(ctx context.Context, roomID string) (bool, error) {
	count, err := b.client.Exists(ctx, hostLeaseKey(roomID)).Result()
	return count > 0, err
}

func (b *redisSignalBus) RefreshHost(ctx context.Context, roomID, lease string) error {
	result, err := refreshHostLeaseScript.Run(ctx, b.client, []string{hostLeaseKey(roomID)}, lease, int(hostLeaseTTL.Seconds())).Int()
	if err != nil {
		return err
	}
	if result == 0 {
		return fmt.Errorf("host lease expired or was replaced")
	}
	return nil
}

func (b *redisSignalBus) UnregisterHost(ctx context.Context, roomID, lease string) error {
	return unregisterHostLeaseScript.Run(ctx, b.client, []string{hostLeaseKey(roomID)}, lease).Err()
}

func (b *redisSignalBus) Close() error {
	b.cancel()
	if err := b.pubsub.Close(); err != nil {
		_ = b.client.Close()
		return err
	}
	return b.client.Close()
}

func hostLeaseKey(roomID string) string {
	return "linkup:live-signaling:host:" + roomID
}

var refreshHostLeaseScript = redis.NewScript(`
if redis.call("GET", KEYS[1]) == ARGV[1] then
  return redis.call("EXPIRE", KEYS[1], ARGV[2])
end
return 0
`)

var unregisterHostLeaseScript = redis.NewScript(`
if redis.call("GET", KEYS[1]) == ARGV[1] then
  return redis.call("DEL", KEYS[1])
end
return 0
`)
