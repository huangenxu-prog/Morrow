package main

import "net/http"

// Keep the original message row and body intact. The reply relation is stored
// atomically with the message, and old clients can still read its original body.
func ensureReplyColumn(db *DB) error {
    rows,err:=db.query("PRAGMA table_info(messages)")
    if err!=nil {return err}
    for _,row:=range rows {if len(row)>1 && row[1]=="reply_to" {return nil}}
    _,err=db.query("ALTER TABLE messages ADD COLUMN reply_to TEXT NOT NULL DEFAULT ''")
    return err
}

type MessageReply struct {
    ID string `json:"id"`
    ReplyTo string `json:"replyTo"`
}

func (s *Server) messageReplies(w http.ResponseWriter,r *http.Request) {
    if r.Method!=http.MethodGet {fail(w,405,"method");return}
    rows,err:=s.db.query("SELECT id,reply_to FROM messages WHERE reply_to<>'' ORDER BY seq")
    if err!=nil {fail(w,500,"storage");return}
    out:=[]MessageReply{}
    for _,row:=range rows {out=append(out,MessageReply{row[0],row[1]})}
    write(w,out)
}
