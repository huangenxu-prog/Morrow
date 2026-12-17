package main

import (
    "bytes"
    "encoding/json"
    "net/http/httptest"
    "path/filepath"
    "strconv"
    "strings"
    "testing"
    "time"
)

func TestCityLightingAndRevocation(t *testing.T) {
    db,err:=openDB(filepath.Join(t.TempDir(),"city.sqlite"))
    if err!=nil{t.Fatal(err)}
    for _,q:=range []string{
        "CREATE TABLE cities(id TEXT PRIMARY KEY,name TEXT,first TEXT,source TEXT)",
        "CREATE TABLE presence(author TEXT PRIMARY KEY,city TEXT,name TEXT,seen INTEGER)",
    }{if _,err=db.query(q);err!=nil{t.Fatal(err)}}
    s:=&Server{db:db,tokens:[2]string{strings.Repeat("a",40),strings.Repeat("b",40)}}
    call:=func(method,path,user string,c any,status int)*httptest.ResponseRecorder{
        t.Helper()
        data,_:=json.Marshal(c)
        r:=httptest.NewRequest(method,path,bytes.NewReader(data))
        r.Header.Set("Authorization","Bearer "+user)
        w:=httptest.NewRecorder();s.ServeHTTP(w,r)
        if w.Code!=status{t.Fatalf("%s: %d %s",path,w.Code,w.Body.String())}
        return w
    }
    a,b:=s.tokens[0],s.tokens[1]
    hangzhou:=City{ID:"CN/浙江省/杭州市",Name:"杭州市"}
    shaoxing:=City{ID:"CN/浙江省/绍兴市",Name:"绍兴市"}
    count:=func(n int){
        t.Helper()
        var cities []City
        if err:=json.Unmarshal(call("GET","/v1/cities",a,nil,200).Body.Bytes(),&cities);err!=nil||len(cities)!=n{t.Fatalf("want %d got %+v (%v)",n,cities,err)}
    }
    call("POST","/v1/presence","bad",hangzhou,401)
    call("POST","/v1/presence",a,hangzhou,200);count(0)
    call("POST","/v1/presence",b,shaoxing,200);count(0)
    call("POST","/v1/presence",b,City{ID:"cn/浙江省/杭州",Name:"杭州"},200);count(1)
    call("POST","/v1/presence",a,hangzhou,200);count(1)
    call("POST","/v1/presence",a,shaoxing,200)
    call("DELETE","/v1/presence",a,nil,200)
    call("POST","/v1/presence",b,shaoxing,200);count(1)
    if _,err=db.query("UPDATE presence SET seen=? WHERE author='2'",strconv.FormatInt(time.Now().Add(-time.Hour).Unix(),10));err!=nil{t.Fatal(err)}
    call("POST","/v1/presence",a,shaoxing,200);count(1)
    call("POST","/v1/presence",b,shaoxing,200);count(2)
    call("DELETE","/v1/presence",b,nil,200);count(2)
    if err=importCity(db,City{ID:"CN/上海市/浦东新区",Name:"浦东新区"});err!=nil{t.Fatal(err)}
    if err=importCity(db,City{ID:"CN/上海/上海市",Name:"上海市",First:"2021-05-01"});err!=nil{t.Fatal(err)}
    if err=importCity(db,City{ID:"CN/上海市/上海市",Name:"上海市"});err!=nil{t.Fatal(err)}
    if err=importCity(db,City{ID:"CN/上海市/上海市",Name:"上海市",First:"2025-05-01"});err!=nil{t.Fatal(err)}
    count(3)
    rows,err:=db.query("SELECT first FROM cities WHERE id='CN/上海市/上海市'")
    if err!=nil||len(rows)!=1||rows[0][0]!="2021-05-01"{t.Fatalf("history correction failed: %v %v",rows,err)}
    if err=importCity(db,City{ID:"CN/浙江省/宁波市",Name:"宁波市",First:"not-a-date"});err==nil{t.Fatal("invalid history date accepted")}
}

func TestNormalizeCitySuffix(t *testing.T) {
    cases := map[string]string{
        "CN/浙江省/杭州":"CN/浙江省/杭州市",
        "CN/江苏省/苏州":"CN/江苏省/苏州市",
        "CN/广东省/广州":"CN/广东省/广州市",
        "CN/浙江省/杭州市":"CN/浙江省/杭州市",
        "CN/云南省/大理白族自治州":"CN/云南省/大理白族自治州",
    }
    for input,want:=range cases {
        c,err:=normalizeCity(City{ID:input,Name:"city"})
        if err!=nil||c.ID!=want {t.Errorf("%s: got %s want %s (%v)",input,c.ID,want,err)}
    }
}
