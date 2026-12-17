package main

import (
    "bytes"
    "crypto/ecdsa"
    "crypto/elliptic"
    "crypto/rand"
    "crypto/sha256"
    "encoding/base64"
    "encoding/json"
    "math/big"
    "net/http"
    "net/http/httptest"
    "path/filepath"
    "strings"
    "testing"
)

func TestPushOnlyNewMessagesToOtherDevice(t *testing.T) {
    db,err:=openDB(filepath.Join(t.TempDir(),"push.sqlite"))
    if err!=nil { t.Fatal(err) }
    for _,q:=range []string{
        "CREATE TABLE messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)",
        "CREATE TABLE push_devices(author TEXT PRIMARY KEY,token TEXT NOT NULL UNIQUE)",
    } { if _,err=db.query(q);err!=nil{t.Fatal(err)} }
    var sent []string
    status:=200
    p:=newPushService(db,func(token string)(int,error){sent=append(sent,token);return status,nil})
    s:=&Server{db:db,push:p,tokens:[2]string{strings.Repeat("a",40),strings.Repeat("b",40)}}
    call:=func(method,path,user string,body any) *httptest.ResponseRecorder {
        data,_:=json.Marshal(body)
        r:=httptest.NewRequest(method,path,bytes.NewReader(data))
        r.Header.Set("Authorization","Bearer "+user)
        w:=httptest.NewRecorder()
        s.ServeHTTP(w,r)
        return w
    }
    token1,token2:=strings.Repeat("1",64),strings.Repeat("2",64)
    if w:=call("POST","/v1/push/device","bad",map[string]string{"token":token1});w.Code!=401{t.Fatal(w.Code)}
    if w:=call("POST","/v1/push/device",s.tokens[0],map[string]string{"token":"invalid"});w.Code!=400{t.Fatal(w.Code)}
    if w:=call("POST","/v1/push/device",s.tokens[0],map[string]string{"token":token1});w.Code!=200{t.Fatal(w.Code,w.Body.String())}
    if w:=call("POST","/v1/push/device",s.tokens[1],map[string]string{"token":token2});w.Code!=200{t.Fatal(w.Code,w.Body.String())}
    if w:=call("POST","/v1/push/device",s.tokens[1],map[string]string{"token":token1});w.Code!=409{t.Fatal(w.Code)}
    m:=Item{ID:"message-000000001",Kind:"text",Body:"private"}
    for i:=0;i<2;i++{if w:=call("POST","/v1/messages",s.tokens[0],m);w.Code!=200{t.Fatal(w.Code,w.Body.String())}}
    if len(p.queue)!=1{t.Fatalf("duplicate push: %d",len(p.queue))}
    p.deliver(<-p.queue)
    if len(sent)!=1||sent[0]!=token2{t.Fatalf("wrong recipient: %v",sent)}
    status=410;p.deliver("2");p.deliver("2")
    if len(sent)!=2{t.Fatal("expired token was retained")}
    if w:=call("DELETE","/v1/push/device",s.tokens[0],nil);w.Code!=200{t.Fatal(w.Code)}
    p.deliver("1")
    if len(sent)!=2{t.Fatal("revoked token was retained")}
}

func TestAPNsJWTAndPrivatePayload(t *testing.T) {
    key,err:=ecdsa.GenerateKey(elliptic.P256(),rand.Reader)
    if err!=nil{t.Fatal(err)}
    received:=false
    server:=httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter,r *http.Request){
        received=true
        if r.Header.Get("apns-topic")!="com.test.morrow"||r.Header.Get("apns-push-type")!="alert"{t.Error("missing APNs headers")}
        parts:=strings.Split(strings.TrimPrefix(r.Header.Get("Authorization"),"bearer "),".")
        if len(parts)!=3{t.Error("bad JWT");return}
        sig,err:=base64.RawURLEncoding.DecodeString(parts[2])
        if err!=nil||len(sig)!=64{t.Error("invalid JWT signature");return}
        digest:=sha256.Sum256([]byte(parts[0]+"."+parts[1]))
        if !ecdsa.Verify(&key.PublicKey,digest[:],new(big.Int).SetBytes(sig[:32]),new(big.Int).SetBytes(sig[32:])){t.Error("JWT signature invalid")}
        var payload struct{ APS struct{Alert struct{Title,Body string}} }
        if err:=json.NewDecoder(r.Body).Decode(&payload);err!=nil||payload.APS.Alert.Body!="收到一条新消息"{t.Error("unexpected notification payload")}
        w.WriteHeader(200)
    }))
    defer server.Close()
    p:=&apnsProvider{key:key,team:"TEAM",keyID:"KEY",topic:"com.test.morrow",host:server.URL,client:server.Client()}
    first,err:=p.jwt();if err!=nil{t.Fatal(err)}
    second,err:=p.jwt();if err!=nil||first!=second{t.Fatal("JWT should be reused")}
    if status,err:=p.send(strings.Repeat("2",64));status!=200||err!=nil||!received{t.Fatal(status,err)}
}
