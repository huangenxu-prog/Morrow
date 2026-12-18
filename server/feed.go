package main

import (
    "encoding/hex"
    "encoding/json"
    "net/http"
    "strings"
)

type FeedMedia struct {
    ID string `json:"id"`
    Kind string `json:"kind"`
}
type FeedBody struct {
    Text string `json:"text"`
    Media []FeedMedia `json:"media"`
}
type FeedComment struct {
    ID string `json:"id"`
    Author string `json:"author"`
    Text string `json:"text"`
    Created string `json:"created"`
}
type FeedPost struct {
    ID string `json:"id"`
    Author string `json:"author"`
    Created string `json:"created"`
    FeedBody
    Likes []string `json:"likes"`
    Comments []FeedComment `json:"comments"`
}
func validFeedID(id string) bool {
    return len(id)>=16 && len(id)<=80 && !strings.ContainsRune(id,0)
}
func (s *Server) postExists(w http.ResponseWriter,id string) bool {
    rows,err:=s.db.query("SELECT id FROM posts WHERE id=?",id)
    if err!=nil {fail(w,500,"storage error");return false}
    if len(rows)!=1 {fail(w,404,"post not found");return false}
    return true
}
func (s *Server) feed(w http.ResponseWriter,r *http.Request,user string) {
    switch r.Method {
    case "GET":
        rows,err:=s.db.query("SELECT id,author,kind,body,created FROM posts ORDER BY seq DESC LIMIT 200")
        if err!=nil {fail(w,500,"storage error");return}
        out:=[]FeedPost{}
        for i:=len(rows)-1;i>=0;i-- {
            a:=rows[i]
            p:=FeedPost{ID:a[0],Author:a[1],Created:a[4],FeedBody:FeedBody{Media:[]FeedMedia{}},Likes:[]string{},Comments:[]FeedComment{}}
            switch a[2] {
            case "album":
                if json.Unmarshal([]byte(a[3]),&p.FeedBody)!=nil {fail(w,500,"invalid stored post");return}
            case "image","video":p.Media=append(p.Media,FeedMedia{ID:a[3],Kind:a[2]})
            default:p.Text=a[3]
            }
            if p.Media==nil {p.Media=[]FeedMedia{}}
            likes,err:=s.db.query("SELECT author FROM post_likes WHERE post_id=? ORDER BY author",p.ID)
            if err!=nil {fail(w,500,"storage error");return}
            for _,v:=range likes {p.Likes=append(p.Likes,v[0])}
            comments,err:=s.db.query("SELECT id,author,body,created FROM post_comments WHERE post_id=? ORDER BY seq",p.ID)
            if err!=nil {fail(w,500,"storage error");return}
            for _,v:=range comments {p.Comments=append(p.Comments,FeedComment{v[0],v[1],v[2],v[3]})}
            out=append(out,p)
        }
        write(w,out)
    case "POST":
        var v struct { ID string `json:"id"`; FeedBody }
        if !decode(w,r,&v) {return}
        if !validFeedID(v.ID) || len(v.Text)>16000 || len(v.Media)>9 || (strings.TrimSpace(v.Text)=="" && len(v.Media)==0) {
            fail(w,400,"invalid post");return
        }
        if v.Media==nil {v.Media=[]FeedMedia{}}
        seen:=map[string]bool{}
        for _,m:=range v.Media {
            _,hexErr:=hex.DecodeString(m.ID)
            if len(m.ID)!=32 || hexErr!=nil || seen[m.ID] || (m.Kind!="image" && m.Kind!="video") {
                fail(w,400,"invalid media");return
            }
            seen[m.ID]=true
            rows,err:=s.db.query("SELECT id FROM media WHERE id=? AND kind=? AND author=?",m.ID,m.Kind,user)
            if err!=nil {fail(w,500,"storage error");return}
            if len(rows)!=1 {fail(w,400,"media not found");return}
        }
        body,err:=json.Marshal(v.FeedBody)
        if err!=nil {fail(w,400,"invalid post");return}
        inserted,err:=s.db.query("INSERT OR IGNORE INTO posts(id,author,kind,body,created) VALUES(?,?,?,?,?) RETURNING id",v.ID,user,"album",string(body),now())
        if err!=nil {fail(w,500,"storage error");return}
        rows,err:=s.db.query("SELECT author,kind,body FROM posts WHERE id=?",v.ID)
        if err!=nil {fail(w,500,"storage error");return}
        if len(rows)!=1 {fail(w,409,"id conflict");return}
        if rows[0][0]!=user || rows[0][1]!="album" || rows[0][2]!=string(body) {fail(w,409,"id conflict");return}
        if len(inserted)==1 {s.events.publish()}
        write(w,map[string]bool{"ok":true})
    case http.MethodDelete:
        s.deleteFeedPost(w, r, user)
    default:fail(w,405,"method")
    }
}
const deletedFeedSchema = "CREATE TABLE IF NOT EXISTS deleted_feed_posts(id TEXT PRIMARY KEY,author TEXT NOT NULL)"
const deleteFeedCleanup = `CREATE TRIGGER IF NOT EXISTS morrow_feed_delete_cleanup AFTER DELETE ON posts
BEGIN
    INSERT INTO deleted_feed_posts(id,author) VALUES(OLD.id,OLD.author);
    DELETE FROM post_likes WHERE post_id=OLD.id;
    DELETE FROM post_comments WHERE post_id=OLD.id;
END`
const preventDeletedFeedResurrection = `CREATE TRIGGER IF NOT EXISTS morrow_feed_no_resurrection BEFORE INSERT ON posts
WHEN EXISTS(SELECT 1 FROM deleted_feed_posts WHERE id=NEW.id)
BEGIN
    SELECT RAISE(IGNORE);
END`

// Dropping media here would break any other posts or messages referencing it.
// The SQLite trigger also reserves the old ID and cleans up interactions atomically.
func (s *Server) deleteFeedPost(w http.ResponseWriter, r *http.Request, user string) {
    var input struct { ID string `json:"id"` }
    if !decode(w, r, &input) { return }
    if !validFeedID(input.ID) { fail(w, 400, "invalid post"); return }
    changed, err := s.db.query("DELETE FROM posts WHERE id=? AND author=? RETURNING id", input.ID, user)
    if err != nil { fail(w, 500, "storage error"); return }
    if len(changed) == 1 {
        s.events.publish()
    } else {
        rows, err := s.db.query("SELECT id FROM deleted_feed_posts WHERE id=? AND author=?", input.ID, user)
        if err != nil { fail(w, 500, "storage error"); return }
        if len(rows) != 1 { fail(w, 404, "post not found"); return }
    }
    write(w, map[string]bool{"ok": true})
}

func (s *Server) feedLike(w http.ResponseWriter,r *http.Request,user string) {
    if r.Method!="POST" {fail(w,405,"method");return}
    var v struct { Post string `json:"post"`; Liked *bool `json:"liked"` }
    if !decode(w,r,&v) {return}
    if !validFeedID(v.Post) || v.Liked==nil {fail(w,400,"invalid like");return}
    if !s.postExists(w,v.Post) {return}
    var err error
    if *v.Liked {_,err=s.db.query("INSERT OR IGNORE INTO post_likes(post_id,author) SELECT ?,? WHERE EXISTS(SELECT 1 FROM posts WHERE id=?)",v.Post,user,v.Post)} else {_,err=s.db.query("DELETE FROM post_likes WHERE post_id=? AND author=?",v.Post,user)}
    if err!=nil {fail(w,500,"storage error");return}
    s.events.publish()
    write(w,map[string]bool{"ok":true})
}
func (s *Server) feedComment(w http.ResponseWriter,r *http.Request,user string) {
    if r.Method!="POST" {fail(w,405,"method");return}
    var v struct { ID string `json:"id"`; Post string `json:"post"`; Text string `json:"text"` }
    if !decode(w,r,&v) {return}
    if !validFeedID(v.ID) || !validFeedID(v.Post) || len(v.Text)>4000 || strings.TrimSpace(v.Text)=="" || strings.ContainsRune(v.Text,0) {fail(w,400,"invalid comment");return}
    if !s.postExists(w,v.Post) {return}
    inserted,err:=s.db.query("INSERT OR IGNORE INTO post_comments(id,post_id,author,body,created) SELECT ?,?,?,?,? WHERE EXISTS(SELECT 1 FROM posts WHERE id=?) RETURNING id",v.ID,v.Post,user,v.Text,now(),v.Post)
    if err!=nil {fail(w,500,"storage error");return}
    rows,err:=s.db.query("SELECT post_id,author,body FROM post_comments WHERE id=?",v.ID)
    if err!=nil {fail(w,500,"storage error");return}
    if len(rows)!=1 {fail(w,404,"post not found");return}
    if rows[0][0]!=v.Post || rows[0][1]!=user || rows[0][2]!=v.Text {fail(w,409,"id conflict");return}
    if len(inserted)==1 {s.events.publish()}
    write(w,map[string]bool{"ok":true})
}
