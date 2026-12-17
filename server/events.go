package main

import (
    "net/http"
    "sync"
    "time"

    "github.com/gorilla/websocket"
)

// Events are invalidation signals only. SQLite remains authoritative;
// clients always re-read committed state after connecting or receiving sync.
type eventHub struct {
    mu sync.Mutex
    clients map[chan struct{}]string
}

func (h *eventHub) subscribe(user string) (chan struct{}, bool) {
    h.mu.Lock()
    defer h.mu.Unlock()
    if h.clients == nil { h.clients = make(map[chan struct{}]string) }
    count := 0
    for _, owner := range h.clients { if owner == user { count++ } }
    if count >= 4 { return nil, false }
    ch := make(chan struct{}, 1)
    h.clients[ch] = user
    return ch, true
}

func (h *eventHub) unsubscribe(ch chan struct{}) {
    h.mu.Lock()
    defer h.mu.Unlock()
    delete(h.clients, ch)
}

func (h *eventHub) publish() {
    h.mu.Lock()
    defer h.mu.Unlock()
    for ch := range h.clients {
        select { case ch <- struct{}{}: default: }
    }
}

var upgrader = websocket.Upgrader{HandshakeTimeout: 5*time.Second}

func (s *Server) socket(w http.ResponseWriter, r *http.Request, user string) {
    ch, ok := s.events.subscribe(user)
    if !ok { fail(w, http.StatusTooManyRequests, "too many connections"); return }
    defer s.events.unsubscribe(ch)
    conn, err := upgrader.Upgrade(w, r, nil)
    if err != nil { return }
    defer conn.Close()
    conn.SetReadLimit(1024)
    conn.SetReadDeadline(time.Now().Add(65*time.Second))
    conn.SetPongHandler(func(string) error { return conn.SetReadDeadline(time.Now().Add(65*time.Second)) })
    done := make(chan struct{})
    go func() {
        defer close(done)
        for {
            if _, _, err := conn.ReadMessage(); err != nil { return }
        }
    }()
    signal := func() error {
        conn.SetWriteDeadline(time.Now().Add(5*time.Second))
        return conn.WriteMessage(websocket.TextMessage, []byte("sync"))
    }
    if signal() != nil { return }
    ping := time.NewTicker(20*time.Second)
    defer ping.Stop()
    for {
        select {
        case <-done: return
        case <-r.Context().Done(): return
        case <-ch:
            if signal() != nil { return }
        case <-ping.C:
            if conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)) != nil { return }
        }
    }
}
