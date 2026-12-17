package main

import (
    "net/http"
    "strings"
    "unicode"
    "unicode/utf8"
)

const profileSchema = "CREATE TABLE IF NOT EXISTS profiles(id TEXT PRIMARY KEY CHECK(id IN ('1','2')), name TEXT NOT NULL, avatar TEXT NOT NULL)"

type Profile struct {
    ID string `json:"id"`
    Name string `json:"name"`
    Avatar string `json:"avatar"`
}

type ProfileSnapshot struct {
    Me string `json:"me"`
    Profiles []Profile `json:"profiles"`
}

func (s *Server) profiles(w http.ResponseWriter, r *http.Request, user string) {
    // The authenticated token, never an ID supplied by the client, chooses the row.
    if user != "1" && user != "2" {
        fail(w, 401, "unauthorized")
        return
    }
    switch r.Method {
    case http.MethodPost:
        var p struct {
            Name string `json:"name"`
            Avatar string `json:"avatar"`
        }
        if !decode(w, r, &p) { return }
        p.Name = strings.TrimSpace(p.Name)
        if p.Name == "" || !utf8.ValidString(p.Name) || utf8.RuneCountInString(p.Name) > 40 || strings.IndexFunc(p.Name, unicode.IsControl) >= 0 {
            fail(w, 400, "invalid nickname")
            return
        }
        if p.Avatar != "" {
            if len(p.Avatar) != 32 { fail(w, 400, "invalid avatar"); return }
            rows, err := s.db.query("SELECT kind,author FROM media WHERE id=?", p.Avatar)
            if err != nil { fail(w, 500, "storage"); return }
            if len(rows) != 1 || rows[0][0] != "image" || rows[0][1] != user {
                fail(w, 400, "avatar must be your own uploaded image")
                return
            }
        }
        if _, err := s.db.query("INSERT INTO profiles(id,name,avatar) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name, avatar=excluded.avatar", user, p.Name, p.Avatar); err != nil {
            fail(w, 500, "storage")
            return
        }
        s.events.publish()
    case http.MethodGet:
    default:
        fail(w, 405, "method")
        return
    }
    rows, err := s.db.query("SELECT id,name,avatar FROM profiles ORDER BY id")
    if err != nil { fail(w, 500, "storage"); return }
    out := []Profile{{ID:"1"},{ID:"2"}}
    for _, row := range rows {
        if row[0] == "1" { out[0] = Profile{row[0], row[1], row[2]} }
        if row[0] == "2" { out[1] = Profile{row[0], row[1], row[2]} }
    }
    write(w, ProfileSnapshot{Me:user, Profiles:out})
}
