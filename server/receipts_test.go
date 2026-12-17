package main

import (
    "encoding/json"
    "net/http/httptest"
    "strings"
    "testing"
)

func TestReadReceiptsRequireRecipientAndAreIdempotent(t *testing.T) {
    db,err:=openDB(":memory:")
    if err!=nil { t.Fatal(err) }
    for _,q:=range []string{receiptSchema,"CREATE TABLE messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT)","INSERT INTO messages(id,author) VALUES('message-00000001','1'),('message-00000002','2')"} {
        if _,err:=db.query(q);err!=nil {t.Fatal(err)}
    }
    s:=&Server{db:db,tokens:[2]string{"token-one","token-two"}}
    call:=func(method,token,body string,want int)*httptest.ResponseRecorder{
        t.Helper()
        r:=httptest.NewRequest(method,"/v1/messages/read",strings.NewReader(body))
        if token!="" {r.Header.Set("Authorization","Bearer "+token)}
        w:=httptest.NewRecorder()
        s.ServeHTTP(w,r)
        if w.Code!=want {t.Fatalf("got %d want %d: %s",w.Code,want,w.Body.String())}
        return w
    }
    one:=`{"id":"message-00000001"}`
    two:=`{"id":"message-00000002"}`
    call("POST","",one,401)
    call("POST","token-one",one,400)
    call("POST","token-two",`{"id":"message-00000099"}`,400)
    ch,_:=s.events.subscribe("1")
    defer s.events.unsubscribe(ch)
    call("POST","token-two",one,200)
    select{case <-ch: default:t.Fatal("missing update")}
    call("POST","token-two",one,200)
    select{case <-ch:t.Fatal("duplicate update"); default:}
    call("POST","token-one",two,200)
    w:=call("GET","token-one","",200)
    var snapshot ReadSnapshot
    if err:=json.Unmarshal(w.Body.Bytes(),&snapshot);err!=nil{t.Fatal(err)}
    if len(snapshot.ReadByPeer)!=1||snapshot.ReadByPeer[0]!="message-00000001"||len(snapshot.ReadByMe)!=1||snapshot.ReadByMe[0]!="message-00000002"{t.Fatalf("bad receipts: %+v",snapshot)}
}
