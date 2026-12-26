package core

// PersonRef is how a person appears to the others on an install.
type PersonRef struct {
	ID      ID     `json:"id"`
	Name    string `json:"name"`
	Color   string `json:"color" enum:"blue,rose,green,violet,teal,orange,amber,lime" doc:"What they picked for their avatar"`
	Picture string `json:"picture,omitempty" doc:"Changes with their picture. Left out when they have none"`
}

// Ref is the person as somebody who does something.
func (p PersonRef) Ref() ActorRef {
	return ActorRef{Name: p.Name, PersonID: p.ID, Color: p.Color, Picture: p.Picture}
}

// Role is what a person may do on a board.
type Role string

const (
	Read  Role = "read"
	Write Role = "write"
	Admin Role = "admin"
)

var ranks = map[Role]int{Read: 1, Write: 2, Admin: 3}

// Includes says whether somebody with this role may do what another one is for.
func (r Role) Includes(other Role) bool { return ranks[r] >= ranks[other] && ranks[r] > 0 }

// Valid says whether it is one of the three.
func (r Role) Valid() bool { return ranks[r] > 0 }
