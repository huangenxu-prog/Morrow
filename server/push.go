package main

import (
    "bytes"
    "crypto/ecdsa"
    "crypto/elliptic"
    "crypto/rand"
    "crypto/sha256"
    "crypto/x509"
    "encoding/base64"
    "encoding/hex"
    "encoding/json"
    "encoding/pem"
    "errors"
    "fmt"
    "log"
    "net/http"
    "os"
    "strconv"
    "strings"
    "sync"
    "time"
)

type apnsProvider struct {
    key *ecdsa.PrivateKey
    team, keyID, topic, host string
    client *http.Client
    mu sync.Mutex
    cached string
    issued time.Time
}

func apnsFromEnv() (*apnsProvider, error) {
    path := os.Getenv("MORROW_APNS_KEY_PATH")
    if path == "" { return nil, nil }
    team := os.Getenv("MORROW_APNS_TEAM_ID")
    kid := os.Getenv("MORROW_APNS_KEY_ID")
    topic := os.Getenv("MORROW_APNS_TOPIC")
    env := os.Getenv("MORROW_APNS_ENV")
    if team == "" || kid == "" || topic == "" || (env != "development" && env != "production") {
        return nil, errors.New("APNs requires TEAM_ID, KEY_ID, TOPIC and development/production ENV")
    }
    raw, err := os.ReadFile(path)
    if err != nil { return nil, fmt.Errorf("read APNs key: %w",err) }
    block, _ := pem.Decode(raw)
    if block == nil { return nil, errors.New("invalid APNs PEM") }
    decoded, err := x509.ParsePKCS8PrivateKey(block.Bytes)
    if err != nil { return nil, errors.New("invalid APNs PKCS8 key") }
    key, ok := decoded.(*ecdsa.PrivateKey)
    if !ok || key.Curve != elliptic.P256() { return nil, errors.New("APNs requires P-256 key") }
    host := "https://api.push.apple.com"
    if env == "development" { host = "https://api.sandbox.push.apple.com" }
    return &apnsProvider{key:key,team:team,keyID:kid,topic:topic,host:host,client:&http.Client{Timeout:10*time.Second}},nil
}

func (p *apnsProvider) jwt() (string,error) {
    p.mu.Lock()
    defer p.mu.Unlock()
    t := time.Now()
    if p.cached != "" && t.Sub(p.issued) >= 0 && t.Sub(p.issued) < 45*time.Minute { return p.cached,nil }
    header, err := json.Marshal(map[string]string{"alg":"ES256","kid":p.keyID})
    if err != nil { return "",err }
    claims, err := json.Marshal(map[string]any{"iss":p.team,"iat":t.Unix()})
    if err != nil { return "",err }
    enc := base64.RawURLEncoding
    input := enc.EncodeToString(header)+"."+enc.EncodeToString(claims)
    digest := sha256.Sum256([]byte(input))
    r,s,err := ecdsa.Sign(rand.Reader,p.key,digest[:])
    if err != nil { return "",err }
    sig := make([]byte,64)
    r.FillBytes(sig[:32]); s.FillBytes(sig[32:])
    p.cached = input+"."+enc.EncodeToString(sig)
    p.issued = t
    return p.cached,nil
}

// Never send message text, sender name, media or location to APNs.
func (p *apnsProvider) send(token string) (int,error) {
    jwt,err := p.jwt()
    if err != nil { return 0,err }
    payload := []byte("{\"aps\":{\"alert\":{\"title\":\"PChat\",\"body\":\"收到一条新消息\"},\"sound\":\"default\"}}")
    req,err := http.NewRequest(http.MethodPost,p.host+"/3/device/"+token,bytes.NewReader(payload))
    if err != nil { return 0,err }
    req.Header.Set("Authorization","bearer "+jwt)
    req.Header.Set("apns-topic",p.topic)
    req.Header.Set("apns-push-type","alert")
    req.Header.Set("apns-priority","10")
    req.Header.Set("apns-expiration",strconv.FormatInt(time.Now().Add(24*time.Hour).Unix(),10))
    req.Header.Set("Content-Type","application/json")
    resp,err := p.client.Do(req)
    if err != nil { return 0,errors.New("APNs network request failed") }
    defer resp.Body.Close()
    if resp.StatusCode != http.StatusOK { return resp.StatusCode,fmt.Errorf("APNs HTTP %d",resp.StatusCode) }
    return resp.StatusCode,nil
}

type pushService struct {
    db *DB
    send func(string)(int,error)
    queue chan string
}

func newPushService(db *DB, send func(string)(int,error)) *pushService {
    return &pushService{db:db,send:send,queue:make(chan string,64)}
}
func (p *pushService) enqueue(sender string) {
    recipient := "1"
    if sender == "1" { recipient = "2" }
    select {
    case p.queue <- recipient:
    default: log.Print("APNs queue full; message remains in database")
    }
}
func (p *pushService) run() {
    for recipient := range p.queue { p.deliverWithRetry(recipient,time.Sleep) }
}
func (p *pushService) deliver(recipient string) {
    p.deliverOnce(recipient)
}

// APNs delivery is best-effort. Retry transient failures only, using the
// current registered token on each attempt. Never retry invalid credentials.
func (p *pushService) deliverWithRetry(recipient string, pause func(time.Duration)) {
    for attempt:=0;attempt<3;attempt++ {
        if !p.deliverOnce(recipient) {return}
        if attempt<2 {pause(time.Duration(1<<attempt)*time.Second)}
    }
}
func (p *pushService) deliverOnce(recipient string) bool {
    rows,err := p.db.query("SELECT token FROM push_devices WHERE author=?",recipient)
    if err != nil { log.Print("APNs token lookup failed"); return false }
    if len(rows) == 0 { return false }
    token := rows[0][0]
    status,err := p.send(token)
    if status == 410 {
        // Delete only if this is still the device token that failed.
        _,_ = p.db.query("DELETE FROM push_devices WHERE author=? AND token=?",recipient,token)
    }
    if err != nil { log.Printf("APNs delivery failed: status=%d",status) }
    return err!=nil && (status==0 || status==429 || status>=500 && status<=599)
}

func (s *Server) pushDevice(w http.ResponseWriter,r *http.Request,user string) {
    switch r.Method {
    case "GET":
        rows,err:=s.db.query("SELECT token FROM push_devices WHERE author=?",user)
        if err!=nil {fail(w,500,"storage error");return}
        // Only reveal the authenticated device registration state, not tokens.
        write(w,map[string]bool{"registered":len(rows)==1,"enabled":s.push!=nil})
        return
    case "POST":
        var v struct { Token string }
        if !decode(w,r,&v) { return }
        token := strings.ToLower(v.Token)
        if len(token) < 32 || len(token) > 512 || len(token)%2 != 0 { fail(w,400,"invalid device token"); return }
        if _,err := hex.DecodeString(token); err != nil { fail(w,400,"invalid device token"); return }
        // One registered iPhone per fixed identity; do not silently steal a
        // token assigned to the other identity.
        _,err := s.db.query("INSERT INTO push_devices(author,token) VALUES(?,?) ON CONFLICT(author) DO UPDATE SET token=excluded.token",user,token)
        if err != nil { fail(w,409,"device token conflict or storage error"); return }
    case "DELETE":
        if _,err := s.db.query("DELETE FROM push_devices WHERE author=?",user); err != nil { fail(w,500,"storage error"); return }
    default:
        fail(w,405,"method"); return
    }
    write(w,map[string]bool{"registered":r.Method=="POST","enabled":s.push!=nil})
}
