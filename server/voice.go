package main

import (
    "encoding/hex"
    "encoding/json"
    "math"
)

const maxVoiceBytes = 10 << 20

type VoicePayload struct {
    Media string `json:"media"`
    Duration float64 `json:"duration"`
    Samples []float64 `json:"samples"`
}

func (s *Server) validVoice(body,user string) bool {
    var v VoicePayload
    if json.Unmarshal([]byte(body), &v)!=nil || len(v.Media)!=32 ||
        v.Duration<=0 || v.Duration>600 || math.IsNaN(v.Duration) || math.IsInf(v.Duration,0) ||
        len(v.Samples)>256 { return false }
    if _,err:=hex.DecodeString(v.Media);err!=nil {return false}
    for _,sample:=range v.Samples {
        if sample<0 || sample>1 || math.IsNaN(sample) || math.IsInf(sample,0) {return false}
    }
    rows,err:=s.db.query("SELECT kind,author FROM media WHERE id=?",v.Media)
    return err==nil && len(rows)==1 && rows[0][0]=="audio" && rows[0][1]==user
}
