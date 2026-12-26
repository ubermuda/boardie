package core

import (
	"database/sql/driver"
	"fmt"

	"github.com/google/uuid"
)

// ID is a UUID in its canonical text form. Clients may choose the ID of what
// they create, so an optimistic interface knows it before the server answers.
type ID string

func NewID() ID { return ID(uuid.Must(uuid.NewV7()).String()) }

func ParseID(s string) (ID, error) {
	u, err := uuid.Parse(s)
	if err != nil {
		return "", Invalid("%q is not a valid ID.", s)
	}
	return ID(u.String()), nil
}

// Clean returns an ID the way it is saved and compared. The same one can be written
// in capitals too. Anything else, such as a code or a name, stays as it is.
func (id ID) Clean() ID {
	if same, err := ParseID(string(id)); err == nil {
		return same
	}
	return id
}

// OrNew returns the ID a client chose, or a new one when it chose none.
func OrNew(id *ID) (ID, error) {
	if id == nil || *id == "" {
		return NewID(), nil
	}
	return ParseID(string(*id))
}

func (id *ID) Scan(src any) error {
	switch v := src.(type) {
	case string:
		*id = ID(v)
	case []byte:
		*id = ID(v)
	case nil:
		*id = ""
	default:
		return fmt.Errorf("scan %T into ID", src)
	}
	return nil
}

// Value refuses anything that isn't an ID, so a mistyped one gets a clear
// answer wherever it came from. SQLite compares IDs as text, so they all have to be
// written the same way.
func (id ID) Value() (driver.Value, error) {
	same, err := ParseID(string(id))
	if err != nil {
		return nil, err
	}
	return string(same), nil
}
