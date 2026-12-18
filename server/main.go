package main

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Item struct {
	ID      string `json:"id"`
	Author  string `json:"author"`
	Kind    string `json:"kind"`
	Body    string `json:"body"`
	Created string `json:"created"`
}
type City struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	First  string `json:"first"`
	Source string `json:"source"`
}
type Server struct {
	db     *DB
	tokens [2]string
	dir    string
	events eventHub
	cityMu sync.Mutex
	push *pushService
}

func now() string { return time.Now().UTC().Format("2006-01-02T15:04:05.000000000Z") }
func write(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	json.NewEncoder(w).Encode(v)
}
func fail(w http.ResponseWriter, n int, msg string) { http.Error(w, msg, n) }
func (s *Server) auth(r *http.Request) string {
	v := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	for i, t := range s.tokens {
		if subtle.ConstantTimeCompare([]byte(v), []byte(t)) == 1 {
			return strconv.Itoa(i + 1)
		}
	}
	return ""
}
func decode(w http.ResponseWriter, r *http.Request, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 128<<10)
	if json.NewDecoder(r.Body).Decode(v) != nil {
		fail(w, 400, "invalid JSON")
		return false
	}
	return true
}
func (s *Server) items(w http.ResponseWriter, r *http.Request, user, table string) {
	switch r.Method {
	case "GET":
		if table == "messages" && r.URL.Query().Has("after") {
			s.messagePage(w, r)
			return
		}
		rows, e := s.db.query("SELECT id,author,kind,body,created FROM " + table + " ORDER BY seq DESC LIMIT 200")
		if e != nil {
			fail(w, 500, "storage error")
			return
		}
		out := []Item{}
		for i := len(rows) - 1; i >= 0; i-- {
			a := rows[i]
			out = append(out, Item{a[0], a[1], a[2], a[3], a[4]})
		}
		write(w, out)
	case "POST":
		var input struct {
			Item
			ReplyTo string `json:"replyTo"`
		}
		if !decode(w, r, &input) {
			return
		}
		m := input.Item
		if len(m.ID) < 16 || len(m.ID) > 80 || len(m.Body) == 0 || len(m.Body) > 32000 {
			fail(w, 400, "invalid item")
			return
		}
		switch m.Kind {
		case "text", "emoji":
		case "audio":
			if table != "messages" || !s.validVoice(m.Body,user) { fail(w,400,"invalid voice message"); return }
		case "image", "video":
			if len(m.Body) != 32 || strings.ContainsAny(m.Body, "/\\") {
				fail(w, 400, "invalid media id")
				return
			}
			rows, e := s.db.query("SELECT kind FROM media WHERE id=?", m.Body)
			if e != nil || len(rows) != 1 || rows[0][0] != m.Kind {
				fail(w, 400, "media not found")
				return
			}
		default:
			fail(w, 400, "invalid kind")
			return
		}
		var inserted [][]string
        var e error
        if input.ReplyTo != "" {
            if table!="messages" || input.ReplyTo==m.ID || len(input.ReplyTo)<16 || len(input.ReplyTo)>80 {
                fail(w,400,"invalid reply target"); return
            }
            target,err:=s.db.query("SELECT id FROM messages WHERE id=?",input.ReplyTo)
            if err!=nil {fail(w,500,"storage error");return}
            if len(target)!=1 {fail(w,400,"reply target not found");return}
            inserted,e=s.db.query("INSERT OR IGNORE INTO messages (id,author,kind,body,created,reply_to) VALUES(?,?,?,?,?,?) RETURNING id",m.ID,user,m.Kind,m.Body,now(),input.ReplyTo)
        } else {
            inserted,e=s.db.query("INSERT OR IGNORE INTO "+table+" (id,author,kind,body,created) VALUES(?,?,?,?,?) RETURNING id",m.ID,user,m.Kind,m.Body,now())
        }
		if e != nil {
			fail(w, 500, "storage error")
			return
		}
		rows, e := s.db.query("SELECT id,author,kind,body,created FROM "+table+" WHERE id=?", m.ID)
		if e != nil || len(rows) != 1 {
			fail(w, 500, "storage error")
			return
		}
		a := rows[0]
		if a[1] != user || a[2] != m.Kind || a[3] != m.Body {
			fail(w, 409, "id conflict")
			return
		}
		if input.ReplyTo!="" {
            relation,err:=s.db.query("SELECT reply_to FROM messages WHERE id=?",m.ID)
            if err!=nil {fail(w,500,"storage error");return}
            if len(relation)!=1 || relation[0][0]!=input.ReplyTo {fail(w,409,"reply conflict");return}
        }
		if len(inserted) == 1 {
			s.events.publish()
			if table == "messages" && s.push != nil { s.push.enqueue(user) }
		}
		write(w, Item{a[0], a[1], a[2], a[3], a[4]})
	default:
		fail(w, 405, "method")
	}
}
// messagePage uses immutable SQLite sequence numbers, not client clocks.
func (s *Server) messagePage(w http.ResponseWriter, r *http.Request) {
	after, err := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	if err != nil || after < 0 {
		fail(w, 400, "invalid cursor")
		return
	}
	rows, err := s.db.query("SELECT seq,id,author,kind,body,created FROM messages WHERE seq > ? ORDER BY seq ASC LIMIT 201", strconv.FormatInt(after, 10))
	if err != nil {
		fail(w, 500, "storage error")
		return
	}
	more := len(rows) > 200
	if more {
		rows = rows[:200]
	}
	items := []Item{}
	next := after
	for _, a := range rows {
		next, err = strconv.ParseInt(a[0], 10, 64)
		if err != nil {
			fail(w, 500, "invalid sequence")
			return
		}
		items = append(items, Item{a[1], a[2], a[3], a[4], a[5]})
	}
	write(w, map[string]any{"items": items, "next": next, "more": more})
}
func (s *Server) media(w http.ResponseWriter, r *http.Request, user string) {
	if r.Method == "POST" && r.URL.Path == "/v1/media" {
		kind := r.URL.Query().Get("kind")
		if kind != "image" && kind != "video" && kind != "audio" {
			fail(w, 400, "kind")
			return
		}
		limit := int64(50 << 20)
		if kind == "audio" { limit = maxVoiceBytes }
		r.Body = http.MaxBytesReader(w, r.Body, limit)
		var b [16]byte
		if _, e := rand.Read(b[:]); e != nil {
			fail(w, 500, "random")
			return
		}
		id := hex.EncodeToString(b[:])
		p := filepath.Join(s.dir, "media", id)
		f, e := os.OpenFile(p, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if e != nil {
			fail(w, 500, "storage")
			return
		}
		n, e := io.Copy(f, r.Body)
		ce := f.Close()
		if e != nil || ce != nil || n == 0 {
			os.Remove(p)
			fail(w, 400, "upload failed or too large")
			return
		}
		_, e = s.db.query("INSERT INTO media(id,kind,author) VALUES(?,?,?)", id, kind, user)
		if e != nil {
			os.Remove(p)
			fail(w, 500, "storage")
			return
		}
		write(w, map[string]string{"id": id})
		return
	}
	if r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/v1/media/") {
		id := strings.TrimPrefix(r.URL.Path, "/v1/media/")
		if len(id) != 32 {
			fail(w, 404, "not found")
			return
		}
		if _, e := hex.DecodeString(id); e != nil {
			fail(w, 404, "not found")
			return
		}
		rows, e := s.db.query("SELECT kind FROM media WHERE id=?", id)
		if e != nil || len(rows) != 1 {
			fail(w, 404, "not found")
			return
		}
		w.Header().Set("Cache-Control", "private, no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if rows[0][0] == "audio" { w.Header().Set("Content-Type","audio/mp4") }
		http.ServeFile(w, r, filepath.Join(s.dir, "media", id))
		return
	}
	fail(w, 405, "method")
}
func (s *Server) cities(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" {
		fail(w, 405, "method")
		return
	}
	rows, e := s.db.query("SELECT id,name,first,source FROM cities ORDER BY first,id")
	if e != nil {
		fail(w, 500, "storage")
		return
	}
	out := []City{}
	for _, a := range rows {
		out = append(out, City{a[0], a[1], a[2], a[3]})
	}
	write(w, out)
}
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/healthz" {
		write(w, map[string]string{"status": "ok"})
		return
	}
	u := s.auth(r)
	if u == "" {
		fail(w, 401, "unauthorized")
		return
	}
	switch {
	case r.URL.Path == "/v1/profiles":
		s.profiles(w, r, u)
	case r.URL.Path == "/v1/clock" && r.Method == "GET":
		write(w, map[string]string{"now": now()})
	case r.URL.Path == "/v1/events" && r.Method == "GET":
		s.socket(w, r, u)
	case r.URL.Path == "/v1/push/device":
		s.pushDevice(w, r, u)
	case r.URL.Path == "/v1/messages/replies":
		s.messageReplies(w,r)
	case r.URL.Path == "/v1/messages/read":
		s.messageReads(w, r, u)
	case r.URL.Path == "/v1/messages":
		s.items(w, r, u, "messages")
	case r.URL.Path == "/v1/feed":
		s.feed(w, r, u)
	case r.URL.Path == "/v1/feed/like":
		s.feedLike(w, r, u)
	case r.URL.Path == "/v1/feed/comment":
		s.feedComment(w, r, u)
	case r.URL.Path == "/v1/posts":
		s.items(w, r, u, "posts")
	case r.URL.Path == "/v1/presence":
		s.presence(w, r, u)
	case r.URL.Path == "/v1/cities":
		s.cities(w, r)
	case strings.HasPrefix(r.URL.Path, "/v1/media"):
		s.media(w, r, u)
	default:
		fail(w, 404, "not found")
	}
}
func main() {
	dir := os.Getenv("MORROW_DATA")
	if dir == "" {
		dir = "./data"
	}
	if e := os.MkdirAll(filepath.Join(dir, "media"), 0700); e != nil {
		log.Fatal(e)
	}
	db, e := openDB(filepath.Join(dir, "morrow.sqlite"))
	if e != nil {
		log.Fatal(e)
	}
	for _, q := range []string{"PRAGMA journal_mode=WAL", "PRAGMA busy_timeout=5000", profileSchema, receiptSchema, "CREATE TABLE IF NOT EXISTS messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)", "CREATE TABLE IF NOT EXISTS posts(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)", "CREATE TABLE IF NOT EXISTS media(id TEXT PRIMARY KEY,kind TEXT,author TEXT)", "CREATE TABLE IF NOT EXISTS cities(id TEXT PRIMARY KEY,name TEXT,first TEXT,source TEXT)", "CREATE TABLE IF NOT EXISTS presence(author TEXT PRIMARY KEY,city TEXT,name TEXT,seen INTEGER)", "CREATE TABLE IF NOT EXISTS push_devices(author TEXT PRIMARY KEY,token TEXT NOT NULL UNIQUE)", "CREATE TABLE IF NOT EXISTS post_likes(post_id TEXT,author TEXT,PRIMARY KEY(post_id,author))", "CREATE TABLE IF NOT EXISTS post_comments(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,post_id TEXT,author TEXT,body TEXT,created TEXT)", "CREATE INDEX IF NOT EXISTS post_comments_post ON post_comments(post_id,seq)", deletedFeedSchema, deleteFeedCleanup, preventDeletedFeedResurrection} {
		if _, e = db.query(q); e != nil {
			log.Fatal(e)
		}
	}
	if e = ensureReplyColumn(db); e != nil { log.Fatal(e) }
	if len(os.Args) == 3 && os.Args[1] == "import-cities" {
		f, e := os.Open(os.Args[2])
		if e != nil {
			log.Fatal(e)
		}
		defer f.Close()
		var cs []City
		if e = json.NewDecoder(f).Decode(&cs); e != nil {
			log.Fatal(e)
		}
		for _, c := range cs {
			if e = importCity(db, c); e != nil { log.Fatal(e) }
		}
		fmt.Println("Imported historical cities:", len(cs))
		return
	}
	s := &Server{db: db, dir: dir, tokens: [2]string{os.Getenv("MORROW_TOKEN_1"), os.Getenv("MORROW_TOKEN_2")}}
	if len(s.tokens[0]) < 32 || len(s.tokens[1]) < 32 || s.tokens[0] == s.tokens[1] {
		log.Fatal("configure two distinct random tokens of at least 32 characters")
	}
	provider, err := apnsFromEnv()
	if err != nil { log.Fatal(err) }
	if provider != nil { s.push = newPushService(db, provider.send); go s.push.run() }
	addr := os.Getenv("MORROW_LISTEN")
	if addr == "" {
		addr = "127.0.0.1:18765"
	}
	log.Fatal((&http.Server{Addr: addr, Handler: s, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 120 * time.Second, WriteTimeout: 120 * time.Second, IdleTimeout: 60 * time.Second}).ListenAndServe())
}
