// Package access owns the people of an install, how they get in, and the agents
// and scripts they connect. It decides who a request comes from.
package access

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Account is what holds for the whole install. It is there once somebody has set it up. With
// several teams there is none, because the install is nobody's: each team has its own owner.
type Account struct {
	// OwnerID is the first person, who decides who else gets in.
	OwnerID     core.ID
	LocalSignIn LocalSignIn
	// HiddenIsLocal counts visits as local when Docker hides where they come
	// from. Some of those can come from a public network.
	HiddenIsLocal bool
	CreatedAt     time.Time
}

// Person is somebody who uses the install. Without a way to sign in they only get in on
// the local network, by picking who they are.
type Person struct {
	core.PersonRef
	OwnerID      core.ID // of the install, or of their team when it has several
	Named        bool    // false until the owner has said what their name is
	Email        string
	PasswordHash string
	// OIDCIssuer and OIDCSubject identify the linked OpenID Connect sign-in.
	OIDCIssuer  string
	OIDCSubject string
	// Round goes up to end all their sessions.
	Round int
	// InviteUntil is there while they have a link to come in with.
	InviteUntil  *time.Time
	InviteEmail  string   // where Boardie sent that link, if it did
	InvitedBy    *core.ID // nobody for the owner, and for those from before it was kept
	CreatedAt    time.Time
	LastActiveAt *time.Time
	Quiet        bool // no message about what changed while they were away
}

// CanSignIn says whether there is any way to sign in.
func (p Person) CanSignIn() bool { return p.PasswordHash != "" || p.OIDCSubject != "" }

// Invited says whether they have a link, and never came in yet.
func (p Person) Invited() bool { return p.InviteUntil != nil && p.LastActiveAt == nil }

// By says whether this person invited them.
func (p Person) By(id core.ID) bool { return p.InvitedBy != nil && *p.InvitedBy == id }

// Owner says whether the install, or the team they are in, is theirs.
func (p Person) Owner() bool { return p.ID == p.OwnerID }

// Actor is them, for what they change.
func (p Person) Actor() core.Actor { return core.PersonActor(p.OwnerID, p.PersonRef) }

// PersonColors are what people can pick. The web app has a light and a dark version of each.
var PersonColors = []string{"blue", "rose", "green", "violet", "teal", "orange", "amber", "lime"}

// LocalSignIn is what happens on the local network.
type LocalSignIn string

const (
	NotChosen LocalSignIn = "unset" // works like Ask
	Ask       LocalSignIn = "ask"
	Skip      LocalSignIn = "skip" // people pick who they are
)

// Agent is a connected agent or script.
type Agent struct {
	ID           core.ID    `json:"id"`
	Name         string     `json:"name"`
	Color        string     `json:"color" enum:"blue,amber,green,rose,violet,teal,orange,lime" doc:"Chosen when it connects, and stays the same"`
	Icon         string     `json:"icon,omitempty" enum:"letter,claude,codex,gemini,grok,cursor,opencode,pi,copilot,robot,terminal,code,clock,server,database,home,mail,wrench,bug,rocket,sparkles" doc:"Picked from the app it says it is, until somebody chooses one. Left out when there is none"`
	Kind         string     `json:"kind" enum:"key,approved" doc:"How it connects: with a key, or approved in the browser"`
	KeyEnding    string     `json:"keyEnding,omitempty" doc:"Last characters of its key"`
	CreatedAt    time.Time  `json:"createdAt"`
	LastActiveAt *time.Time `json:"lastActiveAt,omitempty"`
	ReadOnly     bool       `json:"readOnly" doc:"It can see everything on the boards, and change nothing"`
	Paused       bool       `json:"paused" doc:"It is refused everywhere until it is resumed. It keeps its key, and everything else"`
	// Picked is for one that was added in a browser that only picked the person's name.
	Picked bool `json:"-"`
}

// Colors are what agents can have. The web app has a light and a dark version of each.
var Colors = []string{"blue", "amber", "green", "rose", "violet", "teal", "orange", "lime"}

const (
	ByKey      = "key"
	ByApproval = "approved"
)

// Store is what this module needs from a database. UpdateAccount, UpdatePerson,
// RemovePerson, PauseTeam and EndSessions make the feed say that access has to be checked again.
type Store interface {
	// Account returns a core not-found error on a new install.
	Account(ctx context.Context) (Account, error)
	// InsertAccount returns a core conflict error when there is one already.
	InsertAccount(ctx context.Context, a Account) error
	UpdateAccount(ctx context.Context, a Account) error

	// HasTeams says whether anybody belongs to another owner than the account's.
	HasTeams(ctx context.Context) (bool, error)

	// People are all of one owner but those who were removed, in the order they came. The
	// other ways to find somebody leave those out too, and return a core not-found error.
	People(ctx context.Context, owner core.ID) ([]Person, error)
	// Person finds anybody, so it is for an ID that is known to be right, such as from a
	// session. An ID that somebody sent goes to PersonOf, which only finds this owner's people.
	Person(ctx context.Context, id core.ID) (Person, error)
	PersonOf(ctx context.Context, owner, id core.ID) (Person, error)
	PersonByEmail(ctx context.Context, email string) (Person, error)
	PersonByOIDC(ctx context.Context, issuer, subject string) (Person, error)
	PersonByInvite(ctx context.Context, hash []byte) (Person, error)
	// InsertPerson takes what an invite goes by, or nil.
	InsertPerson(ctx context.Context, p Person, inviteHash []byte) error
	// UpdatePerson leaves the invite and the round alone. The error is a core conflict when
	// the email or the linked sign-in is somebody else's.
	UpdatePerson(ctx context.Context, p Person) error
	// SetInvite takes where the link is sent, or nothing.
	SetInvite(ctx context.Context, person core.ID, hash []byte, until *time.Time, email string) error
	// DeleteInvited removes the owner of a team that nobody came into yet. It returns a core
	// not-found error for everybody else.
	DeleteInvited(ctx context.Context, id core.ID) error
	// ForgetInvites does that for all whose link ran out before then, and forgets where the
	// other ones were sent.
	ForgetInvites(ctx context.Context, before time.Time) error
	TouchPerson(ctx context.Context, id core.ID, at time.Time) error
	// RemovePerson ends their access, and that of their agents. The name next to what they
	// did stays.
	RemovePerson(ctx context.Context, id core.ID, at time.Time) error
	// RenameRemoved changes the name that stays.
	RenameRemoved(ctx context.Context, id core.ID, name string) error
	// DeleteTeam removes an owner's people and everything that is theirs, except files.
	DeleteTeam(ctx context.Context, owner core.ID) error
	// PauseTeam replaces the pause of a team that has one. TeamPause returns a core not-found
	// error without one.
	PauseTeam(ctx context.Context, owner core.ID, p Pause) error
	ResumeTeam(ctx context.Context, owner core.ID) error
	TeamPause(ctx context.Context, owner core.ID) (Pause, error)
	// Everybody, EveryAgent, and PausedTeams are of all teams, for whoever runs the server. The
	// agents are by person, and the pauses by owner.
	Everybody(ctx context.Context) ([]Person, error)
	EveryAgent(ctx context.Context) (map[core.ID][]Agent, error)
	PausedTeams(ctx context.Context) (map[core.ID]Pause, error)
	Picture(ctx context.Context, owner, person core.ID) ([]byte, error)
	SetPicture(ctx context.Context, person core.ID, data []byte) error // nil removes it
	// EndSessions signs out every browser of a person, and forgets how each became them.
	EndSessions(ctx context.Context, person core.ID) error

	// Browsers are those that changed since then, the oldest first.
	Browsers(ctx context.Context, since time.Time) ([]Browser, error)
	// SaveBrowser replaces what is known about the same browser and person, and removes
	// everything that is as old as old.
	SaveBrowser(ctx context.Context, b Browser, old time.Time) error

	// AddResetLink also removes the ones that are too old. ResetLink says whose it is, while
	// it still works.
	AddResetLink(ctx context.Context, person core.ID, hash []byte, until, now time.Time) error
	ResetLink(ctx context.Context, hash []byte, now time.Time) (core.ID, error)
	DeleteResetLinks(ctx context.Context, person core.ID) error

	// AcceptTerms keeps the first time somebody agreed to a version.
	AcceptTerms(ctx context.Context, a Accepted) error
	HasAccepted(ctx context.Context, person core.ID, version string) (bool, error)
	AcceptedTerms(ctx context.Context) ([]Accepted, error)
	TermsOf(ctx context.Context, person core.ID) ([]Accepted, error)

	Agents(ctx context.Context, person core.ID) ([]Agent, error)
	Agent(ctx context.Context, id core.ID) (whose Person, a Agent, err error)
	AgentByKey(ctx context.Context, keyHash []byte) (whose Person, a Agent, err error)
	InsertAgent(ctx context.Context, person core.ID, a Agent, keyHash []byte) error
	RenameAgent(ctx context.Context, id core.ID, name string) error
	// SetAgentIcon also changes it on the comments of the agent.
	SetAgentIcon(ctx context.Context, id core.ID, icon string) error
	SetAgentReadOnly(ctx context.Context, id core.ID, readOnly bool) error
	SetAgentPaused(ctx context.Context, id core.ID, paused bool) error
	DeleteAgent(ctx context.Context, person, id core.ID) error
	TouchAgent(ctx context.Context, id core.ID, at time.Time) error

	// Secret returns a stored random value, saving fresh the first time.
	Secret(ctx context.Context, name string, fresh []byte) ([]byte, error)
}

// Mailer sends email. It is nil when no email server is set up.
type Mailer interface {
	Send(ctx context.Context, to string, e core.Email) error
}
