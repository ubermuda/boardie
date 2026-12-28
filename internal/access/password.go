package access

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/alexedwards/argon2id"

	"github.com/ubermuda/boardie/internal/core"
)

const minPassword = 10

// OWASP's recommended minimum: strong, and light enough for a small server.
var hashing = &argon2id.Params{Memory: 19 * 1024, Iterations: 2, Parallelism: 1, SaltLength: 16, KeyLength: 32}

// Two at a time, so a burst of attempts can't take all the memory.
var hashers = make(chan struct{}, 2)

// Strangers only get one of the two, and not all of them can wait, so that a crowd of them
// can't keep out whoever has signed in before.
var (
	strangers = make(chan struct{}, 1)
	line      = make(chan struct{}, 25) // takes about a second on a small server
)

type familiarKey struct{}

// WithFamiliar marks a request from a browser where somebody signed in before, and says who.
func WithFamiliar(ctx context.Context, person core.ID) context.Context {
	return context.WithValue(ctx, familiarKey{}, person)
}

const (
	mostGuesses = 100
	guessTime   = time.Hour
)

// tally counts something for each email address, such as wrong passwords, wherever they come from.
// Many computers together could try far more than each of them alone.
type tally struct {
	every time.Duration // when it starts again
	mu    sync.Mutex
	since time.Time
	many  map[[32]byte]int
}

// count adds some, and returns how many there are.
func (g *tally) count(email string, by int) int {
	g.mu.Lock()
	defer g.mu.Unlock()
	if time.Since(g.since) > g.every {
		g.since, g.many = time.Now(), map[[32]byte]int{}
	}
	k := sha256.Sum256([]byte(strings.ToLower(email)))
	if by != 0 {
		g.many[k] += by
	}
	return g.many[k]
}

func (g *tally) forget(email string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	delete(g.many, sha256.Sum256([]byte(strings.ToLower(email))))
}

// nobodys is the hash of a password that nobody knows.
var nobodys = sync.OnceValue(func() string {
	h, err := argon2id.CreateHash(rand.Text(), hashing)
	if err != nil {
		panic(err) // the settings are ours
	}
	return h
})

func hashSlot(ctx context.Context) (func(), error) {
	if ctx.Value(familiarKey{}) != nil {
		return take(ctx, hashers)
	}
	select {
	case line <- struct{}{}:
	default:
		return nil, core.TooMany("Too many people are signing in right now. Try again in a moment.")
	}
	defer func() { <-line }()
	next, err := take(ctx, strangers)
	if err != nil {
		return nil, err
	}
	done, err := take(ctx, hashers)
	if err != nil {
		next()
		return nil, err
	}
	return func() { done(); next() }, nil
}

func take(ctx context.Context, from chan struct{}) (func(), error) {
	select {
	case from <- struct{}{}:
		return func() { <-from }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func hashPassword(ctx context.Context, password string) (string, error) {
	if utf8.RuneCountInString(password) < minPassword {
		return "", core.Invalid("Use at least %d characters for the password.", minPassword)
	}
	if len(password) > 1000 {
		return "", core.Invalid("That password is too long.")
	}
	done, err := hashSlot(ctx)
	if err != nil {
		return "", err
	}
	defer done()
	return argon2id.CreateHash(password, hashing)
}

func checkPassword(ctx context.Context, password, hash string) (bool, error) {
	if len(password) > 1000 {
		return false, nil
	}
	done, err := hashSlot(ctx)
	if err != nil {
		return false, err
	}
	defer done()
	return argon2id.ComparePasswordAndHash(password, hash)
}
