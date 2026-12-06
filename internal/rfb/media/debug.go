package media

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

var (
	debugOnce sync.Once
	debugMu   sync.Mutex
	debugFile *os.File
	sendError = map[string]time.Time{}
)

func debugf(format string, args ...any) {
	debugOnce.Do(func() {
		dir, err := os.UserCacheDir()
		if err != nil {
			return
		}
		path := filepath.Join(dir, "media-debug.log")
		if info, err := os.Stat(path); err == nil && info.Size() > 1<<20 {
			_ = os.Remove(path)
		}
		file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
		if err != nil {
			return
		}
		debugFile = file
		_, _ = fmt.Fprintf(debugFile, "=== session %s\n", time.Now().Format(time.RFC3339))
	})
	if debugFile == nil {
		return
	}
	debugMu.Lock()
	_, _ = fmt.Fprintf(debugFile, "%s %s\n", time.Now().Format("15:04:05.000"), fmt.Sprintf(format, args...))
	debugMu.Unlock()
}

func debugSendError(addr string, err error) {
	key := addr + " " + err.Error()
	debugMu.Lock()
	now := time.Now()
	last, seen := sendError[key]
	report := !seen || now.Sub(last) > 5*time.Second
	if report {
		sendError[key] = now
	}
	debugMu.Unlock()
	if report {
		debugf("send to %s: %v", addr, err)
	}
}
