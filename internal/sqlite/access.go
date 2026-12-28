package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/alexedwards/scs/v2"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

var _ access.Store = (*DB)(nil)

func (d *DB) Account(ctx context.Context) (access.Account, error) {
	r, err := d.q(ctx).Account(ctx)
	return access.Account{OwnerID: r.OwnerID, LocalSignIn: access.LocalSignIn(r.LocalSignIn), HiddenIsLocal: r.HiddenIsLocal, CreatedAt: r.CreatedAt}, translate(err, "account")
}

func (d *DB) InsertAccount(ctx context.Context, a access.Account) error {
	return translate(d.q(ctx).InsertAccount(ctx, db.InsertAccountParams{OwnerID: a.OwnerID, LocalSignIn: string(a.LocalSignIn), HiddenIsLocal: a.HiddenIsLocal, CreatedAt: a.CreatedAt}), "account")
}

func (d *DB) UpdateAccount(ctx context.Context, a access.Account) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		return 1, q.UpdateAccount(ctx, db.UpdateAccountParams{LocalSignIn: string(a.LocalSignIn), HiddenIsLocal: a.HiddenIsLocal})
	})
}

func personRef(r db.Person) core.PersonRef {
	return core.PersonRef{ID: r.ID, Name: r.Name, Color: r.Color, Picture: r.Picture}
}

func person(r db.Person) access.Person {
	return access.Person{
		PersonRef: personRef(r), OwnerID: r.OwnerID, Named: r.Named, Email: r.Email, PasswordHash: r.PasswordHash, OIDCIssuer: r.OidcIssuer, OIDCSubject: r.OidcSubject,
		Round: int(r.Round), InviteUntil: r.InviteUntil, CreatedAt: r.CreatedAt, LastActiveAt: r.LastActiveAt, Quiet: r.Quiet, InvitedBy: r.InvitedBy, InviteEmail: r.InviteEmail,
	}
}

func (d *DB) HasTeams(ctx context.Context) (bool, error) { return d.q(ctx).HasTeams(ctx) }

func (d *DB) People(ctx context.Context, owner core.ID) ([]access.Person, error) {
	rows, err := d.q(ctx).People(ctx, owner)
	return each(rows, err, person)
}

func (d *DB) Person(ctx context.Context, id core.ID) (access.Person, error) {
	r, err := d.q(ctx).Person(ctx, id)
	return person(r), translate(err, "person")
}

func (d *DB) PersonOf(ctx context.Context, owner, id core.ID) (access.Person, error) {
	r, err := d.q(ctx).PersonOf(ctx, db.PersonOfParams{ID: id, OwnerID: owner})
	return person(r), translate(err, "person")
}

func (d *DB) PersonByEmail(ctx context.Context, email string) (access.Person, error) {
	r, err := d.q(ctx).PersonByEmail(ctx, email)
	return person(r), translate(err, "person")
}

func (d *DB) PersonByOIDC(ctx context.Context, issuer, subject string) (access.Person, error) {
	r, err := d.q(ctx).PersonByOIDC(ctx, db.PersonByOIDCParams{OidcIssuer: issuer, OidcSubject: subject})
	return person(r), translate(err, "person")
}

func (d *DB) PersonByInvite(ctx context.Context, hash []byte) (access.Person, error) {
	r, err := d.q(ctx).PersonByInvite(ctx, hash)
	return person(r), translate(err, "invite")
}

func (d *DB) InsertPerson(ctx context.Context, p access.Person, inviteHash []byte) error {
	return translate(d.q(ctx).InsertPerson(ctx, db.InsertPersonParams{
		ID: p.ID, OwnerID: p.OwnerID, Name: p.Name, Named: p.Named, Color: p.Color, Email: p.Email, PasswordHash: p.PasswordHash, OidcIssuer: p.OIDCIssuer, OidcSubject: p.OIDCSubject,
		InviteHash: inviteHash, InviteUntil: p.InviteUntil, CreatedAt: p.CreatedAt, InvitedBy: p.InvitedBy, InviteEmail: p.InviteEmail,
	}), "person")
}

func (d *DB) UpdatePerson(ctx context.Context, p access.Person) error {
	return translate(d.ending(ctx, func(q *db.Queries) (int64, error) {
		return 1, q.UpdatePerson(ctx, db.UpdatePersonParams{
			ID: p.ID, Name: p.Name, Named: p.Named, Color: p.Color, Picture: p.Picture, Email: p.Email, PasswordHash: p.PasswordHash, OidcIssuer: p.OIDCIssuer, OidcSubject: p.OIDCSubject, Quiet: p.Quiet,
		})
	}), "person")
}

func (d *DB) SetInvite(ctx context.Context, person core.ID, hash []byte, until *time.Time, email string) error {
	return d.q(ctx).SetInvite(ctx, db.SetInviteParams{ID: person, InviteHash: hash, InviteUntil: until, InviteEmail: email})
}

func (d *DB) TouchPerson(ctx context.Context, id core.ID, at time.Time) error {
	return d.q(ctx).TouchPerson(ctx, db.TouchPersonParams{ID: id, LastActiveAt: &at})
}

func (d *DB) RemovePerson(ctx context.Context, id core.ID, at time.Time) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		if err := q.DeleteAgents(ctx, id); err != nil {
			return 0, err
		}
		if err := q.DeleteResetLinks(ctx, id); err != nil {
			return 0, err
		}
		if err := q.DeletePicture(ctx, id); err != nil {
			return 0, err
		}
		if err := q.DeleteBrowsers(ctx, id); err != nil {
			return 0, err
		}
		if err := q.ForgetTerms(ctx, id); err != nil {
			return 0, err
		}
		return 1, q.RemovePerson(ctx, db.RemovePersonParams{ID: id, RemovedAt: &at})
	})
}

func (d *DB) RenameRemoved(ctx context.Context, id core.ID, name string) error {
	return d.q(ctx).RenameRemoved(ctx, db.RenameRemovedParams{ID: id, Name: name})
}

func (d *DB) DeleteTeam(ctx context.Context, owner core.ID) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		for _, fn := range []func(context.Context, core.ID) error{q.DeleteTeamBoards, q.DeleteTeamEvents, q.DeleteTeamStream, q.DeleteTeamAgents, q.DeleteTeamPeople, q.ResumeTeam} {
			if err := fn(ctx, owner); err != nil {
				return 0, err
			}
		}
		return 1, nil
	})
}

func (d *DB) PauseTeam(ctx context.Context, owner core.ID, p access.Pause) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		return 1, q.PauseTeam(ctx, db.PauseTeamParams{OwnerID: owner, Message: p.Message, PausedAt: p.At})
	})
}

func (d *DB) ResumeTeam(ctx context.Context, owner core.ID) error {
	return d.q(ctx).ResumeTeam(ctx, owner)
}

func (d *DB) TeamPause(ctx context.Context, owner core.ID) (access.Pause, error) {
	r, err := d.q(ctx).TeamPause(ctx, owner)
	return access.Pause{Message: r.Message, At: r.PausedAt}, translate(err, "pause")
}

func (d *DB) PausedTeams(ctx context.Context) (map[core.ID]access.Pause, error) {
	rows, err := d.q(ctx).PausedTeams(ctx)
	out := map[core.ID]access.Pause{}
	for _, r := range rows {
		out[r.OwnerID] = access.Pause{Message: r.Message, At: r.PausedAt}
	}
	return out, err
}

func (d *DB) Everybody(ctx context.Context) ([]access.Person, error) {
	rows, err := d.q(ctx).Everybody(ctx)
	return each(rows, err, person)
}

func (d *DB) EveryAgent(ctx context.Context) (map[core.ID][]access.Agent, error) {
	rows, err := d.q(ctx).EveryAgent(ctx)
	out := map[core.ID][]access.Agent{}
	for _, r := range rows {
		out[r.PersonID] = append(out[r.PersonID], agent(r))
	}
	return out, err
}

func (d *DB) Picture(ctx context.Context, owner, person core.ID) ([]byte, error) {
	b, err := d.q(ctx).Picture(ctx, db.PictureParams{PersonID: person, OwnerID: owner})
	return b, translate(err, "picture")
}

func (d *DB) SetPicture(ctx context.Context, person core.ID, data []byte) error {
	if data == nil {
		return d.q(ctx).DeletePicture(ctx, person)
	}
	return d.q(ctx).SetPicture(ctx, db.SetPictureParams{PersonID: person, Data: data})
}

func (d *DB) EndSessions(ctx context.Context, person core.ID) error {
	return d.ending(ctx, func(q *db.Queries) (int64, error) {
		if err := q.DeleteBrowsers(ctx, person); err != nil {
			return 0, err
		}
		return 1, q.EndSessions(ctx, person)
	})
}

func (d *DB) Browsers(ctx context.Context, since time.Time) ([]access.Browser, error) {
	rows, err := d.q(ctx).Browsers(ctx, since)
	return each(rows, err, func(r db.Browser) access.Browser {
		return access.Browser{ID: r.ID, Key: r.Browser, Name: r.Name, Person: r.PersonID, State: access.BrowserState(r.State), At: r.At}
	})
}

func (d *DB) SaveBrowser(ctx context.Context, b access.Browser, old time.Time) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).PruneBrowsers(ctx, old); err != nil {
			return err
		}
		return d.q(ctx).SaveBrowser(ctx, db.SaveBrowserParams{ID: b.ID, Browser: b.Key, PersonID: b.Person, Name: b.Name, State: string(b.State), At: b.At})
	})
}

func (d *DB) AddResetLink(ctx context.Context, person core.ID, hash []byte, until, now time.Time) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).PruneResetLinks(ctx, now); err != nil {
			return err
		}
		return d.q(ctx).AddResetLink(ctx, db.AddResetLinkParams{Hash: hash, PersonID: person, Until: until})
	})
}

func (d *DB) ResetLink(ctx context.Context, hash []byte, now time.Time) (core.ID, error) {
	id, err := d.q(ctx).ResetLink(ctx, db.ResetLinkParams{Hash: hash, Now: now})
	return id, translate(err, "link")
}

func (d *DB) DeleteResetLinks(ctx context.Context, person core.ID) error {
	return d.q(ctx).DeleteResetLinks(ctx, person)
}

func (d *DB) Secret(ctx context.Context, name string, fresh []byte) ([]byte, error) {
	return d.q(ctx).Secret(ctx, db.SecretParams{Name: name, Value: fresh})
}

func agent(r db.Agent) access.Agent {
	return access.Agent{ID: r.ID, Name: r.Name, Color: r.Color, Icon: r.Icon, Kind: r.Kind, KeyEnding: r.KeyEnding, CreatedAt: r.CreatedAt, LastActiveAt: r.LastActiveAt, ReadOnly: r.ReadOnly, Paused: r.Paused, Picked: r.Picked}
}

func (d *DB) Agents(ctx context.Context, person core.ID) ([]access.Agent, error) {
	rows, err := d.q(ctx).Agents(ctx, person)
	return each(rows, err, agent)
}

func (d *DB) Agent(ctx context.Context, id core.ID) (access.Person, access.Agent, error) {
	r, err := d.q(ctx).Agent(ctx, id)
	return person(r.Person), agent(r.Agent), translate(err, "agent or script")
}

func (d *DB) AgentByKey(ctx context.Context, keyHash []byte) (access.Person, access.Agent, error) {
	r, err := d.q(ctx).AgentByKey(ctx, keyHash)
	return person(r.Person), agent(r.Agent), translate(err, "agent or script")
}

func (d *DB) InsertAgent(ctx context.Context, person core.ID, a access.Agent, keyHash []byte) error {
	return translate(d.q(ctx).InsertAgent(ctx, db.InsertAgentParams{
		ID: a.ID, PersonID: person, Name: a.Name, Color: a.Color, Icon: a.Icon, Kind: a.Kind, KeyHash: keyHash, KeyEnding: a.KeyEnding, CreatedAt: a.CreatedAt, ReadOnly: a.ReadOnly, Picked: a.Picked,
	}), "agent or script")
}

func (d *DB) RenameAgent(ctx context.Context, id core.ID, name string) error {
	return d.q(ctx).RenameAgent(ctx, db.RenameAgentParams{ID: id, Name: name})
}

func (d *DB) SetAgentIcon(ctx context.Context, id core.ID, icon string) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).SetAgentIcon(ctx, db.SetAgentIconParams{ID: id, Icon: icon}); err != nil {
			return err
		}
		return d.q(ctx).SetCommentIcons(ctx, db.SetCommentIconsParams{AuthorAgent: &id, AuthorIcon: icon})
	})
}

func (d *DB) SetAgentReadOnly(ctx context.Context, id core.ID, readOnly bool) error {
	return d.q(ctx).SetAgentReadOnly(ctx, db.SetAgentReadOnlyParams{ID: id, ReadOnly: readOnly})
}

func (d *DB) SetAgentPaused(ctx context.Context, id core.ID, paused bool) error {
	return d.q(ctx).SetAgentPaused(ctx, db.SetAgentPausedParams{ID: id, Paused: paused})
}

func (d *DB) DeleteAgent(ctx context.Context, person, id core.ID) error {
	n, err := d.q(ctx).DeleteAgent(ctx, db.DeleteAgentParams{PersonID: person, ID: id})
	if err == nil && n == 0 {
		return core.NotFound("That agent or script isn’t connected.")
	}
	return err
}

func (d *DB) TouchAgent(ctx context.Context, id core.ID, at time.Time) error {
	return d.q(ctx).TouchAgent(ctx, db.TouchAgentParams{ID: id, LastActiveAt: &at})
}

// Sessions keeps browser sessions, in the form the scs library expects.
type Sessions struct{ d *DB }

func (d *DB) Sessions() scs.CtxStore { return Sessions{d} }

func (s Sessions) FindCtx(ctx context.Context, token string) ([]byte, bool, error) {
	b, err := s.d.q(ctx).FindSession(ctx, db.FindSessionParams{Token: token, Now: time.Now()})
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	return b, err == nil, err
}

func (s Sessions) CommitCtx(ctx context.Context, token string, b []byte, expires time.Time) error {
	return s.d.q(ctx).SaveSession(ctx, db.SaveSessionParams{Token: token, Data: b, Expires: expires})
}

func (s Sessions) DeleteCtx(ctx context.Context, token string) error {
	return s.d.ending(ctx, func(q *db.Queries) (int64, error) { return q.DeleteSession(ctx, token) })
}

func (s Sessions) Find(token string) ([]byte, bool, error) {
	return s.FindCtx(context.Background(), token)
}

func (s Sessions) Commit(token string, b []byte, expires time.Time) error {
	return s.CommitCtx(context.Background(), token, b, expires)
}

func (s Sessions) Delete(token string) error { return s.DeleteCtx(context.Background(), token) }

// PruneSessions removes expired sessions.
func (d *DB) PruneSessions(ctx context.Context) error { return d.q(ctx).PruneSessions(ctx, time.Now()) }

func (d *DB) DeleteInvited(ctx context.Context, id core.ID) error {
	n, err := d.q(ctx).DeleteInvited(ctx, id)
	if err == nil && n == 0 {
		err = core.NotFound("That invite doesn’t exist.")
	}
	return err
}

func (d *DB) ForgetInvites(ctx context.Context, before time.Time) error {
	if err := d.q(ctx).DeleteOldInvited(ctx, &before); err != nil {
		return err
	}
	return d.q(ctx).ForgetInviteEmails(ctx, &before)
}

func (d *DB) AcceptTerms(ctx context.Context, a access.Accepted) error {
	return d.q(ctx).AcceptTerms(ctx, db.AcceptTermsParams{PersonID: a.Person, Version: a.Version, At: a.At})
}

func (d *DB) HasAccepted(ctx context.Context, person core.ID, version string) (bool, error) {
	return d.q(ctx).HasAccepted(ctx, db.HasAcceptedParams{PersonID: person, Version: version})
}

func (d *DB) AcceptedTerms(ctx context.Context) ([]access.Accepted, error) {
	rows, err := d.q(ctx).AcceptedTerms(ctx)
	return each(rows, err, accepted)
}

func (d *DB) TermsOf(ctx context.Context, person core.ID) ([]access.Accepted, error) {
	rows, err := d.q(ctx).TermsOf(ctx, person)
	return each(rows, err, accepted)
}

func accepted(r db.AcceptedTerm) access.Accepted {
	return access.Accepted{Person: r.PersonID, Version: r.Version, At: r.At}
}
