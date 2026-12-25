// Package mail sends email through the server set up by whoever runs the app.
package mail

import (
	"context"
	"crypto/rand"
	"strings"

	gomail "github.com/wneessen/go-mail"

	"github.com/ubermuda/boardie/internal/config"
)

type Mailer struct {
	client *gomail.Client
	from   string
}

func New(c config.SMTP) (*Mailer, error) {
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
	return &Mailer{client: client, from: c.From}, nil
}

func (m *Mailer) Send(ctx context.Context, to, subject, text string) error {
	msg := gomail.NewMsg()
	if err := msg.From(m.from); err != nil {
		return err
	}
	if err := msg.To(to); err != nil {
		return err
	}
	// The default uses the name of the container, which spam filters don't like.
	_, domain, _ := strings.Cut(msg.GetFrom()[0].Address, "@")
	msg.SetMessageIDWithValue(rand.Text() + "@" + domain)
	msg.Subject(subject)
	msg.SetBodyString(gomail.TypeTextPlain, text)
	return m.client.DialAndSendWithContext(ctx, msg)
}
