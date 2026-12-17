package main

/*
#cgo LDFLAGS: -lsqlite3
#include <sqlite3.h>
#include <stdlib.h>
static int bind_text(sqlite3_stmt *s,int i,const char *v){return sqlite3_bind_text(s,i,v,-1,SQLITE_TRANSIENT);}
*/
import "C"
import (
	"fmt"
	"sync"
	"unsafe"
)

type DB struct {
	p  *C.sqlite3
	mu sync.Mutex
}

func openDB(path string) (*DB, error) {
	s := C.CString(path)
	defer C.free(unsafe.Pointer(s))
	d := &DB{}
	if C.sqlite3_open(s, &d.p) != 0 {
		return nil, fmt.Errorf("sqlite open")
	}
	return d, nil
}
func (d *DB) query(sql string, args ...string) ([][]string, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	s := C.CString(sql)
	defer C.free(unsafe.Pointer(s))
	var st *C.sqlite3_stmt
	if C.sqlite3_prepare_v2(d.p, s, -1, &st, nil) != 0 {
		return nil, fmt.Errorf("%s", C.GoString(C.sqlite3_errmsg(d.p)))
	}
	defer C.sqlite3_finalize(st)
	for i, a := range args {
		v := C.CString(a)
		r := C.bind_text(st, C.int(i+1), v)
		C.free(unsafe.Pointer(v))
		if r != 0 {
			return nil, fmt.Errorf("bind")
		}
	}
	out := [][]string{}
	for {
		r := C.sqlite3_step(st)
		if r == C.SQLITE_DONE {
			return out, nil
		}
		if r != C.SQLITE_ROW {
			return nil, fmt.Errorf("%s", C.GoString(C.sqlite3_errmsg(d.p)))
		}
		row := []string{}
		for i := 0; i < int(C.sqlite3_column_count(st)); i++ {
			v := C.sqlite3_column_text(st, C.int(i))
			row = append(row, C.GoString((*C.char)(unsafe.Pointer(v))))
		}
		out = append(out, row)
	}
}
