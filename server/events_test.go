package main

import (
    "bytes"
    "net/http"
    "net/http/httptest"
    "path/filepath"
    "strings"
    "testing"
    "time"

    "github.com/gorilla/websocket"
)

func TestSocketAuthenticatedSync(t *testing.T) {
    db, err := openDB(filepath.Join(t.TempDir(), "events.sqlite"))
    if err != nil { t.Fatal(err) }
    if _, err = db.query("CREATE TABLE messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)"); err != nil { t.Fatal(err) }
    s := &Server{db:db, tokens:[2]string{strings.Repeat("a",40),strings.Repeat("b",40)}}
    srv := httptest.NewServer(s)
    defer srv.Close()
    url := "ws"+strings.TrimPrefix(srv.URL,"http")+"/v1/events"
    bad, response, err := websocket.DefaultDialer.Dial(url, http.Header{"Authorization":[]string{"Bearer invalid"}})
    if bad != nil { bad.Close() }
    if err == nil || response == nil || response.StatusCode != 401 { t.Fatalf("bad token accepted: %v %v", response, err) }
    if response != nil { response.Body.Close() }
    dial := func(token string) *websocket.Conn {
        t.Helper()
        c, _, err := websocket.DefaultDialer.Dial(url, http.Header{"Authorization":[]string{"Bearer "+token}})
        if err != nil { t.Fatal(err) }
        return c
    }
    read := func(c *websocket.Conn) {
        t.Helper()
        c.SetReadDeadline(time.Now().Add(3*time.Second))
        kind, body, err := c.ReadMessage()
        if err != nil || kind != websocket.TextMessage || string(body) != "sync" { t.Fatalf("expected sync, got %q %v",body,err) }
    }
    a := dial(s.tokens[0]); defer a.Close()
    b := dial(s.tokens[1]); defer b.Close()
    read(a); read(b)
    send := func(id string) {
        t.Helper()
        data := []byte("{"+"\"id\":\""+id+"\",\"kind\":\"text\",\"body\":\"hello\"}")
        req, _ := http.NewRequest("POST",srv.URL+"/v1/messages",bytes.NewReader(data))
        req.Header.Set("Authorization","Bearer "+s.tokens[0])
        r, err := http.DefaultClient.Do(req)
        if err != nil { t.Fatal(err) }
        defer r.Body.Close()
        if r.StatusCode != 200 { t.Fatalf("send failed: %d",r.StatusCode) }
    }
    send("message-000000001")
    read(a); read(b)
    b.Close()
    send("message-000000002")
    b2 := dial(s.tokens[1]); defer b2.Close()
    read(b2)
    rows, err := db.query("SELECT id FROM messages ORDER BY seq")
    if err != nil || len(rows) != 2 { t.Fatalf("durable catchup: %v %v",rows,err) }
}

func TestHubCoalescesAndLimits(t *testing.T) {
    var h eventHub
    var channels []chan struct{}
    for i:=0; i<4; i++ {
        ch, ok := h.subscribe("1")
        if !ok { t.Fatal("subscription denied") }
        channels = append(channels,ch)
    }
    if _, ok := h.subscribe("1"); ok { t.Fatal("connection cap failed") }
    for i:=0; i<100; i++ { h.publish() }
    for _, ch := range channels {
        if len(ch) != 1 { t.Fatal("signals should coalesce") }
        h.unsubscribe(ch)
    }
    if _, ok := h.subscribe("1"); !ok { t.Fatal("capacity not released") }
}
