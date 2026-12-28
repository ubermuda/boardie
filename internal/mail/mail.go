// Package mail sends email through the server set up by whoever runs the app.
package mail

import (
	"bytes"
	"context"
	"crypto/rand"
	_ "embed"
	"html/template"
	"strings"

	gomail "github.com/wneessen/go-mail"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
)

// The look of every email. The pictures travel inside the email, because nothing
// loads from a server. They are PNGs: many mail apps don't show SVG.
var (
	//go:embed email.html
	source string
	page   = template.Must(template.New("email").Parse(source))
	//go:embed bird.png
	bird []byte
	//go:embed bird-dark.png
	birdDark []byte
)

// orType is above a code.
const orType = "Or type this code where you asked for it:"

type Mailer struct {
	client *gomail.Client
	from   string
	home   string // the address of this install
}

func New(c config.SMTP, home string) (*Mailer, error) {
	o := []gomail.Option{gomail.WithPort(c.Port)}
	switch {
	case c.Port == 465:
		o = append(o, gomail.WithSSL())
	case c.Username != "":
		o = append(o, gomail.WithTLSPolicy(gomail.TLSMandatory))
	default: // a relay on the same network
		o = append(o, gomail.WithTLSPolicy(gomail.TLSOpportunistic))
	}
	if c.Username != "" {
		o = append(o, gomail.WithSMTPAuth(gomail.SMTPAuthAutoDiscover), gomail.WithUsername(c.Username), gomail.WithPassword(c.Password))
	}
	client, err := gomail.NewClient(c.Host, o...)
	if err != nil {
		return nil, err
	}
	return &Mailer{client: client, from: c.From, home: home}, nil
}

func (m *Mailer) Send(ctx context.Context, to string, e core.Email) error {
	msg, err := m.message(to, e)
	if err != nil {
		return err
	}
	return m.client.DialAndSendWithContext(ctx, msg)
}

func (m *Mailer) message(to string, e core.Email) (*gomail.Msg, error) {
	msg := gomail.NewMsg()
	if err := msg.From(m.from); err != nil {
		return nil, err
	}
	if err := msg.To(to); err != nil {
		return nil, err
	}
	// The default uses the name of the container, which spam filters don't like.
	_, domain, _ := strings.Cut(msg.GetFrom()[0].Address, "@")
	msg.SetMessageIDWithValue(rand.Text() + "@" + domain)
	msg.Subject(e.Subject)
	var do string
	if e.Link != "" {
		do = e.Button + ":\n" + e.Link + "\n\n"
	}
	if e.Code != "" {
		do += orType + "\n" + e.Code + "\n\n"
	}
	note := e.Note
	if e.Other != "" {
		note += "\n\n" + e.Other + ":\n" + e.OtherLink
	}
	msg.SetBodyString(gomail.TypeTextPlain, e.Text+"\n\n"+do+note+"\n\nSent by Boardie at "+m.home+"\n")

	look := struct {
		core.Email
		Home, OrType, Bird, BirdDark string
	}{e, m.home, orType, "bird@" + domain, "bird-dark@" + domain}
	if err := msg.AddAlternativeHTMLTemplate(page, look); err != nil {
		return nil, err
	}
	for _, p := range []struct {
		name, id string
		data     []byte
	}{{"bird.png", look.Bird, bird}, {"bird-dark.png", look.BirdDark, birdDark}} {
		if err := msg.EmbedReader(p.name, bytes.NewReader(p.data), gomail.WithFileContentID(p.id)); err != nil {
			return nil, err
		}
	}
	return msg, nil
}
