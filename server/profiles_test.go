package main

import (
    "encoding/json"
    "net/http"
    "net/http/httptest"
    "strings"
    "testing"
)

func TestProfilesAreFixedAndTokenOwned(t *testing.T) {
    db, err := openDB(":memory:")
    if err != nil { t.Fatal(err) }
    for _, q := range []string{profileSchema, "CREATE TABLE media(id TEXT PRIMARY KEY, kind TEXT, author TEXT)"} {
        if _, err := db.query(q); err != nil { t.Fatal(err) }
    }
    s := &Server{db: db, tokens: [2]string{"test-user-1", "test-user-2"}}
    call := func(method, token, body string, code int) *httptest.ResponseRecorder {
        t.Helper()
        r := httptest.NewRequest(method, "/v1/profiles", strings.NewReader(body))
        if token != "" { r.Header.Set("Authorization", "Bearer "+token) }
        w := httptest.NewRecorder()
        s.ServeHTTP(w, r)
        if w.Code != code { t.Fatalf("%s: got %d want %d: %s", method, w.Code, code, w.Body.String()) }
        return w
    }
    call(http.MethodGet, "", "", 401)
    call(http.MethodGet, "unknown", "", 401)
    call(http.MethodPost, "test-user-1", `{"id":"2","name":"浅笑","avatar":""}`, 200)
    call(http.MethodPost, "test-user-2", `{"id":"3","name":"对方","avatar":""}`, 200)
    w := call(http.MethodGet, "test-user-2", "", 200)
    var snapshot ProfileSnapshot
    if err := json.Unmarshal(w.Body.Bytes(), &snapshot); err != nil { t.Fatal(err) }
    if snapshot.Me != "2" || len(snapshot.Profiles) != 2 || snapshot.Profiles[0].ID != "1" || snapshot.Profiles[0].Name != "浅笑" || snapshot.Profiles[1].ID != "2" || snapshot.Profiles[1].Name != "对方" {
        t.Fatalf("unexpected profiles: %+v", snapshot)
    }
    call(http.MethodPost, "test-user-1", `{"name":"   ","avatar":""}`, 400)
    image := strings.Repeat("a",32)
    if _, err := db.query("INSERT INTO media VALUES(?,?,?)", image, "image", "1"); err != nil { t.Fatal(err) }
    body := `{"name":"测试","avatar":"`+image+`"}`
    call(http.MethodPost, "test-user-2", body, 400)
    call(http.MethodPost, "test-user-1", body, 200)
    if _, err := db.query("INSERT INTO profiles VALUES('3','third','')"); err == nil {
        t.Fatal("third identity must be rejected by SQLite")
    }
    call(http.MethodDelete, "test-user-1", "", 405)
}
