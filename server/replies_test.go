package main

import (
    "encoding/json"
    "net/http/httptest"
    "strings"
    "testing"
)

func TestMessageReplyMigrationAndRoundTrip(t *testing.T) {
    db,err:=openDB(":memory:")
    if err!=nil {t.Fatal(err)}
    if _,err=db.query("CREATE TABLE messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)");err!=nil{t.Fatal(err)}
    if _,err=db.query("INSERT INTO messages(id,author,kind,body,created) VALUES('original-message-01','1','text','hello','2026-12-17')");err!=nil{t.Fatal(err)}
    for i:=0;i<2;i++ {if err=ensureReplyColumn(db);err!=nil{t.Fatal(err)}}
    s:=&Server{db:db,tokens:[2]string{"test-one","test-two"}}
    call:=func(method,path,token,body string,want int)*httptest.ResponseRecorder{
        t.Helper()
        r:=httptest.NewRequest(method,path,strings.NewReader(body))
        if token!=""{r.Header.Set("Authorization","Bearer "+token)}
        w:=httptest.NewRecorder();s.ServeHTTP(w,r)
        if w.Code!=want{t.Fatalf("%s: got %d want %d: %s",path,w.Code,want,w.Body.String())}
        return w
    }
    data:=`{"id":"reply-message-00001","kind":"text","body":"hi","replyTo":"original-message-01"}`
    call("POST","/v1/messages","test-two",data,200)
    call("POST","/v1/messages","test-two",data,200)
    call("POST","/v1/messages","test-one",data,409)
    call("POST","/v1/messages","test-two",strings.Replace(data,"original-message-01","nonexistent-target1",1),400)
    call("POST","/v1/messages","test-two",strings.Replace(data,"original-message-01","reply-message-00001",1),400)
    call("POST","/v1/messages","test-one",`{"id":"ordinary-message-01","kind":"text","body":"another"}`,200)
    call("POST","/v1/messages","test-two",strings.Replace(data,"original-message-01","ordinary-message-01",1),409)
    call("GET","/v1/messages/replies","","",401)
    w:=call("GET","/v1/messages/replies","test-one","",200)
    var refs []MessageReply
    if err:=json.Unmarshal(w.Body.Bytes(),&refs);err!=nil||len(refs)!=1||refs[0].ID!="reply-message-00001"||refs[0].ReplyTo!="original-message-01"{t.Fatalf("bad refs: %+v",refs)}
    w=call("GET","/v1/messages","test-one","",200)
    var history []Item
    if err:=json.Unmarshal(w.Body.Bytes(),&history);err!=nil||len(history)!=3||history[0].Body!="hello"||history[1].Body!="hi"{t.Fatalf("legacy body changed: %+v",history)}
}
