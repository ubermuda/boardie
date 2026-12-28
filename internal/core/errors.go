package core

import (
	"errors"
	"fmt"
)

type ErrorKind int

const (
	KindInvalid ErrorKind = iota + 1
	KindUnauthorized
	KindForbidden
	KindNotFound
	KindConflict
	KindTooLarge
	KindUnavailable // something this server depends on
	KindBusy        // the same will work in a moment
	KindTooMany     // others are asking for the same
)

// Error is a failure that is safe to show to the person or agent who caused it.
type Error struct {
	Kind    ErrorKind
	Message string
}

func (e *Error) Error() string { return e.Message }

func newError(k ErrorKind, format string, a []any) error {
	return &Error{Kind: k, Message: fmt.Sprintf(format, a...)}
}

func Invalid(format string, a ...any) error      { return newError(KindInvalid, format, a) }
func Unauthorized(format string, a ...any) error { return newError(KindUnauthorized, format, a) }
func Forbidden(format string, a ...any) error    { return newError(KindForbidden, format, a) }
func NotFound(format string, a ...any) error     { return newError(KindNotFound, format, a) }
func Conflict(format string, a ...any) error     { return newError(KindConflict, format, a) }
func TooLarge(format string, a ...any) error     { return newError(KindTooLarge, format, a) }
func Unavailable(format string, a ...any) error  { return newError(KindUnavailable, format, a) }
func TooMany(format string, a ...any) error      { return newError(KindTooMany, format, a) }
func Busy(format string, a ...any) error         { return newError(KindBusy, format, a) }

// ErrNewer is for a server that is older than its database.
var ErrNewer = errors.New("a newer version of Boardie updated this database, and this version doesn't know it. Use that version again, or restore the backup from before the update")

// KindOf returns the kind of a core error, or 0 for any other error.
func KindOf(err error) ErrorKind {
	var e *Error
	if errors.As(err, &e) {
		return e.Kind
	}
	return 0
}
