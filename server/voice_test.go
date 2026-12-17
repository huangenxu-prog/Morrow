package main

import (
    "bytes"
    "encoding/json"
    "net/http/httptest"
    "os"
    "path/filepath"
    "strings"
    "testing"
)

func TestVoiceMessageTransfer(t *testing.T) {
    dir:=t.TempDir()
    if err:=os.Mkdir(filepath.Join(dir,"media"),0700);err!=nil{t.Fatal(err)}
    db,err:=openDB(":memory:")
    if err!=nil{t.Fatal(err)}
    for _,q:=range []string{"CREATE TABLE media(id TEXT PRIMARY KEY,kind TEXT,author TEXT)","CREATE TABLE messages(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)","CREATE TABLE posts(seq INTEGER PRIMARY KEY,id TEXT UNIQUE,author TEXT,kind TEXT,body TEXT,created TEXT)"} {
        if _,err:=db.query(q);err!=nil{t.Fatal(err)}
    }
    s:=&Server{db:db,dir:dir,tokens:[2]string{"test-one","test-two"}}
    call:=func(method,path,token string,data []byte,want int)*httptest.ResponseRecorder{
        t.Helper()
        r:=httptest.NewRequest(method,path,bytes.NewReader(data))
        if token!=""{r.Header.Set("Authorization","Bearer "+token)}
        w:=httptest.NewRecorder()
        s.ServeHTTP(w,r)
        if w.Code!=want{t.Fatalf("%s %s: got %d want %d: %s",method,path,w.Code,want,w.Body.String())}
        return w
    }
    // Transport fixture only; codec and actual recording playback require device tests.
    raw:=[]byte("voice transfer fixture")
    w:=call("POST","/v1/media?kind=audio","test-one",raw,200)
    var upload map[string]string
    if err:=json.Unmarshal(w.Body.Bytes(),&upload);err!=nil{t.Fatal(err)}
    id:=upload["id"]
    payload,_:=json.Marshal(VoicePayload{Media:id,Duration:3.5,Samples:[]float64{0.2,0.6,1}})
    item,_:=json.Marshal(Item{ID:"voice-message-0001",Kind:"audio",Body:string(payload)})
    call("POST","/v1/messages","test-two",item,400)
    call("POST","/v1/posts","test-one",item,400)
    call("POST","/v1/messages","test-one",item,200)
    call("POST","/v1/messages","test-one",item,200)
    w=call("GET","/v1/messages","test-two",nil,200)
    var messages []Item
    if err:=json.Unmarshal(w.Body.Bytes(),&messages);err!=nil||len(messages)!=1||messages[0].Body!=string(payload){t.Fatal("voice history mismatch")}
    call("GET","/v1/media/"+id,"",nil,401)
    w=call("GET","/v1/media/"+id,"test-two",nil,200)
    if !bytes.Equal(w.Body.Bytes(),raw)||w.Header().Get("Content-Type")!="audio/mp4"{t.Fatal("audio download mismatch")}
    for _,bad:=range []VoicePayload{
        {Media:id,Duration:0},{Media:id,Duration:601},{Media:id,Duration:1,Samples:[]float64{2}},
        {Media:strings.Repeat("a",32),Duration:1},
    }{
        b,_:=json.Marshal(bad)
        if s.validVoice(string(b),"1"){t.Fatalf("accepted invalid payload: %+v",bad)}
    }
}
