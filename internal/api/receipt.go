package api

import (
	"net/http"
	"strconv"

	"github.com/ubermuda/boardie/internal/core"
)

// receiptWriter adds the sequence number just before the headers are sent.
type receiptWriter struct {
	http.ResponseWriter
	receipt *core.Receipt
	sent    bool
}

func (w *receiptWriter) WriteHeader(status int) {
	if !w.sent {
		w.sent = true
		if seq := w.receipt.Seq(); seq > 0 && status < 400 {
			w.Header().Set(seqHeader, strconv.FormatInt(seq, 10))
		}
	}
	w.ResponseWriter.WriteHeader(status)
}

func (w *receiptWriter) Write(b []byte) (int, error) {
	if !w.sent {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(b)
}

func (w *receiptWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }
