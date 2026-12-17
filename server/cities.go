package main

import (
    "errors"
    "net/http"
    "strconv"
    "strings"
    "time"
)

// These are normalized placemark names, not official administrative codes.
// Preserve full region to avoid merging identically named cities in different provinces.
func normalizeCity(c City) (City,error) {
    fields:=strings.Split(c.ID,"/")
    c.Name=strings.TrimSpace(c.Name)
    if len(fields)!=3 || c.Name=="" || len(c.ID)>160 || len(c.Name)>160 || strings.ContainsRune(c.ID,0) || strings.ContainsRune(c.Name,0) {
        return c,errors.New("invalid city")
    }
    for i:=range fields {fields[i]=strings.TrimSpace(fields[i]);if fields[i]=="" {return c,errors.New("missing region")}}
    fields[0]=strings.ToUpper(fields[0])
    if len(fields[0])!=2 || fields[0][0]<'A'||fields[0][0]>'Z'||fields[0][1]<'A'||fields[0][1]>'Z' {return c,errors.New("invalid country")}
    if fields[0]=="CN" {
        // Municipalities: the administrative area may be returned with or
        // without 市, while locality may be a district.
        province:=strings.TrimSuffix(fields[1],"市")
        switch province {
        case "北京","上海","天津","重庆":
            fields[1]=province+"市";fields[2]=fields[1]
        default:
            // Normalize only the conventional city suffix, not county/district
            // names: never infer a parent prefecture from an ambiguous name.
            name:=fields[2]
            if !strings.HasSuffix(name,"市") && !strings.HasSuffix(name,"县") && !strings.HasSuffix(name,"区") && !strings.HasSuffix(name,"自治州") && !strings.HasSuffix(name,"盟") && !strings.HasSuffix(name,"地区") {fields[2]=name+"市"}
        }
    }
    c.ID=strings.Join(fields,"/")
    c.Name=fields[2]
    return c,nil
}

func importCity(db *DB, c City) error {
    var err error
    c,err=normalizeCity(c)
    if err!=nil{return err}
    if c.First!="" {
        if _,err=time.Parse("2006-01-02",c.First);err!=nil {return errors.New("history first must be YYYY-MM-DD or empty")}
    }
    // Historical correction can fill an unknown date or supply an earlier
    // known date, but never overwrite a known date with an empty value.
    _,err=db.query("INSERT INTO cities(id,name,first,source) VALUES(?,?,?,'historical') ON CONFLICT(id) DO UPDATE SET first=CASE WHEN excluded.first<>'' AND (cities.first='' OR excluded.first<substr(cities.first,1,10)) THEN excluded.first ELSE cities.first END,source=CASE WHEN excluded.first<>'' AND (cities.first='' OR excluded.first<substr(cities.first,1,10)) THEN 'historical' ELSE cities.source END",c.ID,c.Name,c.First)
    return err
}

const presenceWindow=30*time.Minute

func (s *Server) presence(w http.ResponseWriter,r *http.Request,user string) {
    if r.Method=="DELETE" {
        s.cityMu.Lock()
        _,err:=s.db.query("DELETE FROM presence WHERE author=?",user)
        s.cityMu.Unlock()
        if err!=nil{fail(w,500,"storage");return}
        write(w,map[string]string{"status":"ok"})
        return
    }
    if r.Method!="POST"{fail(w,405,"method");return}
    var c City
    if !decode(w,r,&c){return}
    var err error
    c,err=normalizeCity(c)
    if err!=nil{fail(w,400,"invalid city");return}
    s.cityMu.Lock()
    defer s.cityMu.Unlock()
    t:=time.Now()
    min:=strconv.FormatInt(t.Add(-presenceWindow).Unix(),10)
    if _,err=s.db.query("DELETE FROM presence WHERE seen<?",min);err!=nil{fail(w,500,"storage");return}
    if _,err=s.db.query("INSERT INTO presence(author,city,name,seen) VALUES(?,?,?,?) ON CONFLICT(author) DO UPDATE SET city=excluded.city,name=excluded.name,seen=excluded.seen",user,c.ID,c.Name,strconv.FormatInt(t.Unix(),10));err!=nil{fail(w,500,"storage");return}
    // Never retain a personal location history. Only the two current city
    // reports and permanent shared city records are used.
    inserted,err:=s.db.query("INSERT OR IGNORE INTO cities(id,name,first,source) SELECT a.city,a.name,?,'automatic' FROM presence a JOIN presence b ON a.city=b.city AND a.author<>b.author WHERE a.author=? AND a.seen>=? AND b.seen>=? RETURNING id",now(),user,min,min)
    if err!=nil{fail(w,500,"storage");return}
    if len(inserted)>0{s.events.publish()}
    write(w,map[string]any{"status":"ok","newCity":len(inserted)>0})
}
