package main

import (
    "bytes"
    "encoding/json"
    "net/http/httptest"
    "path/filepath"
    "strings"
    "testing"
)

func TestFeedTwoUsers(t *testing.T) {
    db,err:=openDB(filepath.Join(t.TempDir(),"feed.sqlite"))
    if err!=nil {t.Fatal(err)}
    for _,q:=range []string{
        "CREATE TABLE posts(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)",
        "CREATE TABLE media(id TEXT PRIMARY KEY,kind TEXT,author TEXT)",
        "CREATE TABLE post_likes(post_id TEXT,author TEXT,PRIMARY KEY(post_id,author))",
        "CREATE TABLE post_comments(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,post_id TEXT,author TEXT,body TEXT,created TEXT)",
        deletedFeedSchema, deleteFeedCleanup, preventDeletedFeedResurrection,
    } {if _,err=db.query(q);err!=nil {t.Fatal(err)}}
    s:=&Server{db:db,tokens:[2]string{strings.Repeat("a",40),strings.Repeat("b",40)}}
    call:=func(method,path,token string,value any,status int)*httptest.ResponseRecorder {
        t.Helper()
        data,_:=json.Marshal(value)
        r:=httptest.NewRequest(method,path,bytes.NewReader(data))
        r.Header.Set("Authorization","Bearer "+token)
        w:=httptest.NewRecorder();s.ServeHTTP(w,r)
        if w.Code!=status {t.Fatalf("%s: got %d want %d: %s",path,w.Code,status,w.Body.String())}
        return w
    }
    a,b:=s.tokens[0],s.tokens[1]
    img,vid:=strings.Repeat("1",32),strings.Repeat("2",32)
    for _,m:=range []FeedMedia{{img,"image"},{vid,"video"}} {
        if _,err=db.query("INSERT INTO media VALUES(?,?,?)",m.ID,m.Kind,"1");err!=nil {t.Fatal(err)}
    }
    call("POST","/v1/posts",a,Item{ID:"legacy-post-000001",Kind:"text",Body:"旧动态"},200)
    post:=map[string]any{"id":"album-post-000001","text":"春日","media":[]FeedMedia{{img,"image"},{vid,"video"}}}
    call("GET","/v1/feed","bad",nil,401)
    call("POST","/v1/feed",b,post,400)
    call("POST","/v1/feed",a,post,200)
    call("POST","/v1/feed",a,post,200)
    call("POST","/v1/feed/like",b,map[string]any{"post":"missing-post-0001","liked":true},404)
    for i:=0;i<2;i++ {call("POST","/v1/feed/like",b,map[string]any{"post":"album-post-000001","liked":true},200)}
    comment:=map[string]string{"id":"comment-000000001","post":"album-post-000001","text":"很好"}
    call("POST","/v1/feed/comment",b,comment,200)
    call("POST","/v1/feed/comment",b,comment,200)
    call("POST","/v1/feed/comment",a,comment,409)
    var feed []FeedPost
    if err=json.Unmarshal(call("GET","/v1/feed",a,nil,200).Body.Bytes(),&feed);err!=nil {t.Fatal(err)}
    if len(feed)!=2 || feed[0].Text!="旧动态" || len(feed[1].Media)!=2 || len(feed[1].Likes)!=1 || feed[1].Likes[0]!="2" || len(feed[1].Comments)!=1 || feed[1].Comments[0].Author!="2" {t.Fatalf("unexpected feed: %+v",feed)}
    call("POST","/v1/feed/like",b,map[string]any{"post":"album-post-000001","liked":false},200)
    if err=json.Unmarshal(call("GET","/v1/feed",b,nil,200).Body.Bytes(),&feed);err!=nil || len(feed[1].Likes)!=0 {t.Fatal("unlike failed")}
    target := map[string]string{"id": "album-post-000001"}
    call("DELETE", "/v1/feed", "bad", target, 401)
    call("DELETE", "/v1/feed", a, map[string]string{"id":"short"}, 400)
    call("DELETE", "/v1/feed", b, target, 404)
    if err=json.Unmarshal(call("GET","/v1/feed",b,nil,200).Body.Bytes(),&feed);err!=nil || len(feed)!=2 {t.Fatal("non-owner changed feed")}
    call("POST", "/v1/feed/like", b, map[string]any{"post":target["id"],"liked":true},200)
    call("DELETE", "/v1/feed", a, target, 200)
    call("DELETE", "/v1/feed", a, target, 200)
    call("DELETE", "/v1/feed", b, target, 404)
    call("POST", "/v1/feed", a, post, 409)
    call("POST", "/v1/feed/like", b, map[string]any{"post":target["id"],"liked":true},404)
    call("POST", "/v1/feed/comment", b, comment, 404)
    for _, token := range []string{a,b} {
        if err=json.Unmarshal(call("GET","/v1/feed",token,nil,200).Body.Bytes(),&feed);err!=nil || len(feed)!=1 || feed[0].ID!="legacy-post-000001" {t.Fatalf("deleted entry still visible: %+v (%v)",feed,err)}
        var legacy []Item
        if err=json.Unmarshal(call("GET","/v1/posts",token,nil,200).Body.Bytes(),&legacy);err!=nil || len(legacy)!=1 || legacy[0].ID!="legacy-post-000001" {t.Fatalf("legacy route returned deleted entry: %+v (%v)",legacy,err)}
    }
    for _, q := range []string{"SELECT post_id FROM post_likes","SELECT post_id FROM post_comments"} {
        if rows,e:=db.query(q);e!=nil || len(rows)!=0 {t.Fatalf("related rows survived: %v %v",rows,e)}
    }
    if rows,e:=db.query("SELECT id FROM media");e!=nil || len(rows)!=2 {t.Fatal("shared attachment records must remain")}

}
