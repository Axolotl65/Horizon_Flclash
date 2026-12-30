package core

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"time"
)

const cfTrialDownloadURL = "https://speed.cloudflare.com/__down?bytes=4096"
const cfBodyStall = 2 * time.Second

type cfDownload struct {
	bytes        int64
	firstBytes   int64
	bodyDuration time.Duration
	first, gap   time.Duration
	complete     bool
	outcome      string
	err          error
}

// Discard probe bodies. Time gaps between reads, including the wait for a
// failed read, independently of dialing and waiting for the first body byte.
func readCfDownload(body io.Reader, h http.Header, length int64, start time.Time, limit int64) (d cfDownload) {
	cache := strings.ToUpper(h.Get("CF-Cache-Status"))
	if cache == "HIT" || cache == "STALE" || cache == "UPDATING" || cache == "REVALIDATED" ||
		h.Get("Age") != "" || strings.Contains(strings.ToUpper(h.Get("X-Cache")), "HIT") {
		d.outcome = "cached"
		return
	}
	if encoding := h.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
		d.outcome = "encoded"
		return
	}
	buf := make([]byte, min(limit, 16<<10))
	var last time.Time
	for d.bytes < limit {
		n, err := body.Read(buf[:min(int64(len(buf)), limit-d.bytes)])
		now := time.Now()
		if !last.IsZero() {
			d.gap = max(d.gap, now.Sub(last))
		} else if n > 0 {
			d.first = now.Sub(start)
			d.firstBytes = int64(n)
		}
		if n > 0 {
			d.bodyDuration = now.Sub(start) - d.first
			last = now
			d.bytes += int64(n)
		}
		if err != nil {
			if err != io.EOF {
				d.err = err
				d.outcome = cfTrialFailure(err)
				if d.outcome == "error" && (d.bytes > 0 || errors.Is(err, io.ErrUnexpectedEOF)) {
					d.outcome = "truncated"
				}
				return
			}
			d.complete = length < 0 || d.bytes == length
			break
		}
	}
	// Never read an extra byte past the budget to test an unknown length.
	d.complete = d.complete || d.bytes == length
	switch {
	case !d.complete && d.bytes == limit:
		d.outcome = "limited"
	case !d.complete:
		d.outcome = "truncated"
	case d.bytes == 0:
		d.outcome = "empty"
	case d.gap >= cfBodyStall:
		d.outcome = "stalled"
	default:
		d.outcome = "complete"
	}
	return
}

func cfTrialFailure(err error) string {
	var networkError net.Error
	switch {
	case errors.Is(err, context.Canceled):
		return "canceled"
	case errors.As(err, &networkError) && networkError.Timeout():
		return "timeout"
	default:
		return "error"
	}
}
