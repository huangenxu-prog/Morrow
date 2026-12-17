package main

import "net/http"

const receiptSchema = "CREATE TABLE IF NOT EXISTS message_reads(message_id TEXT PRIMARY KEY, reader TEXT NOT NULL CHECK(reader IN ('1','2')))"

type ReadSnapshot struct {
    ReadByPeer []string `json:"readByPeer"`
    ReadByMe []string `json:"readByMe"`
}

func (s *Server) messageReads(w http.ResponseWriter, r *http.Request, user string) {
    if user != "1" && user != "2" { fail(w,401,"unauthorized"); return }
    switch r.Method {
    case http.MethodPost:
        var input struct { ID string `json:"id"` }
        if !decode(w,r,&input) { return }
        if len(input.ID)<16 || len(input.ID)>80 { fail(w,400,"invalid message id"); return }
        rows, err := s.db.query("SELECT author FROM messages WHERE id=?",input.ID)
        if err != nil { fail(w,500,"storage"); return }
        if len(rows)!=1 || rows[0][0]==user { fail(w,400,"not an incoming message"); return }
        inserted,err:=s.db.query("INSERT OR IGNORE INTO message_reads(message_id,reader) VALUES(?,?) RETURNING message_id",input.ID,user)
        if err!=nil { fail(w,500,"storage"); return }
        if len(inserted)>0 { s.events.publish() }
        write(w,map[string]string{"id":input.ID})
    case http.MethodGet:
        rows,err:=s.db.query("SELECT r.message_id,r.reader FROM message_reads r JOIN messages m ON m.id=r.message_id WHERE (r.reader=? AND m.author<>?) OR (r.reader<>? AND m.author=?) ORDER BY m.seq",user,user,user,user)
        if err!=nil { fail(w,500,"storage"); return }
        result:=ReadSnapshot{ReadByPeer:[]string{},ReadByMe:[]string{}}
        for _,row:=range rows {
            if row[1]==user { result.ReadByMe=append(result.ReadByMe,row[0]) } else { result.ReadByPeer=append(result.ReadByPeer,row[0]) }
        }
        write(w,result)
    default: fail(w,405,"method")
    }
}
