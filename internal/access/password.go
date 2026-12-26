package access

import (
	"context"
	"crypto/rand"
	"sync"
	"unicode/utf8"

	"github.com/alexedwards/argon2id"

	"github.com/ubermuda/boardie/internal/core"
)

const minPassword = 10

// OWASP's recommended minimum: strong, and light enough for a small server.
var hashing = &argon2id.Params{Memory: 19 * 1024, Iterations: 2, Parallelism: 1, SaltLength: 16, KeyLength: 32}

// Two at a time, so a burst of attempts can't take all the memory.
var hashers = make(chan struct{}, 2)

// nobodys is the hash of a password that nobody knows.
var nobodys = sync.OnceValue(func() string {
	h, err := argon2id.CreateHash(rand.Text(), hashing)
	if err != nil {
		panic(err) // the settings are ours
	}
	return h
})

func hashSlot(ctx context.Context) (func(), error) {
	select {
	case hashers <- struct{}{}:
		return func() { <-hashers }, nil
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
