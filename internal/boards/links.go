package boards

import (
	"context"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

const (
	maxURL   = 2000
	maxLinks = 100
)

// Titles finds out what a page is called.
type Titles interface {
	// Title is empty when the page gives none, or can't be asked.
	Title(ctx context.Context, address string) string
}

// thread is the ID of a discussion in the ChatGPT app. With new instead, the app starts one.
var thread = regexp.MustCompile(`^/[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)

// address checks where a link leads. Other schemes can run something or fill in a prompt,
// so only pages work, and the discussions of the ChatGPT app.
func address(s string) (*url.URL, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil, core.Invalid("The link can’t be empty.")
	}
	if err := length("The link", s, maxURL); err != nil {
		return nil, err
	}
	u, err := url.Parse(s)
	if err != nil {
		return nil, core.Invalid("That isn’t a full link, such as https://example.com/page.")
	}
	switch u.Scheme {
	case "http", "https":
		if u.Hostname() == "" {
			break
		}
		if u.User != nil {
			return nil, core.Invalid("A link can’t have a username or password in it.")
		}
		return u, nil
	case "codex":
		if u.Host == "threads" && u.User == nil && u.RawQuery == "" && u.Fragment == "" && thread.MatchString(u.Path) {
			return u, nil
		}
	}
	return nil, core.Invalid("A link has to start with https:// or http://, or be a ChatGPT discussion such as codex://threads/ID.")
}

// titled is a name for a link nobody gave one.
func (s *Service) titled(ctx context.Context, u *url.URL) (string, error) {
	if s.Titles == nil || u.Scheme == "codex" {
		return "", nil
	}
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return "", err
	}
	leave, err := s.asks.Enter(ctx, room.Whose(a), 1)
	if err != nil {
		return "", err
	}
	defer leave()
	name := strings.Join(strings.Fields(s.Titles.Title(ctx, u.String())), " ")
	if r := []rune(name); len(r) > maxName {
		name = strings.TrimSpace(string(r[:maxName-1])) + "…"
	}
	if length("The name", name, maxName) != nil {
		return "", nil
	}
	return name, nil
}

// LinkTitle returns the title of the page that a link leads to, or nothing when it gives
// none. It is for whoever can change the card.
func (s *Service) LinkTitle(ctx context.Context, card core.ID, link string) (string, error) {
	if _, err := s.CheckCard(ctx, card); err != nil {
		return "", err
	}
	u, err := address(link)
	if err != nil {
		return "", err
	}
	return s.titled(ctx, u)
}

// CreateLink adds a link to a card. Without a name, it gets the title of its page.
func (s *Service) CreateLink(ctx context.Context, card core.ID, chosen *core.ID, link, name string) (l Link, err error) {
	id, err := core.OrNew(chosen)
	if err != nil {
		return l, err
	}
	u, err := address(link)
	if err != nil {
		return l, err
	}
	if name = strings.TrimSpace(name); name == "" {
		// Before the change starts, because others wait for that.
		if name, err = s.LinkTitle(ctx, card, link); err != nil {
			return l, err
		}
		if name == "" {
			name = strings.TrimPrefix(u.Hostname(), "www.")
		}
		if u.Scheme == "codex" {
			name = "Discussion in ChatGPT"
		}
	}
	if name, err = line("The name", name, maxName); err != nil {
		return l, err
	}
	err = s.write(ctx, "link.created", func(ctx context.Context, w *write) error {
		c, err := w.activeCard(ctx, card)
		if err != nil {
			return err
		}
		l = Link{ID: id, CardID: c.ID, URL: u.String(), Name: name, CreatedAt: core.Now()}
		all, err := s.store.Links(ctx, c.ID)
		if err != nil {
			return err
		}
		if slices.ContainsFunc(all, func(x Link) bool { return x.URL == l.URL }) {
			return core.Conflict("That link is already on this card.")
		}
		if len(all) >= maxLinks {
			return core.Invalid("A card can’t have more than %d links.", maxLinks)
		}
		if err := s.store.InsertLink(ctx, l); err != nil {
			return err
		}
		w.set("link", l.ID, l)
		return w.history(ctx, c.ID, "added the link “"+short(l.Name)+"”", nil)
	})
	return l, err
}

func (s *Service) DeleteLink(ctx context.Context, id core.ID) error {
	return s.write(ctx, "link.deleted", func(ctx context.Context, w *write) error {
		l, err := s.store.Link(ctx, w.person, id)
		if err != nil {
			return err
		}
		c, err := w.activeCard(ctx, l.CardID)
		if err != nil {
			return err
		}
		if err := s.store.DeleteLink(ctx, l.ID); err != nil {
			return err
		}
		w.gone("link", l.ID)
		return w.history(ctx, c.ID, "removed the link “"+short(l.Name)+"”", nil)
	})
}

// newAsks lets each person wait for a few pages at a time.
func newAsks() *room.Lanes {
	return &room.Lanes{Most: 4, Wait: 15 * time.Second, Full: core.Busy("You’re adding too many links at the same time. Wait a moment and try again.")}
}
