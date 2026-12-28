// Package config reads the server's settings from the environment. Only the
// web address and the database are required.
package config

import (
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"slices"
	"strings"

	"github.com/caarlos0/env/v11"

	"github.com/ubermuda/boardie/internal/titles"
)

type Config struct {
	URL      string `env:"URL,required"`          // address people open, such as https://boardie.example.com
	Database string `env:"DATABASE_URL,required"` // postgres://user:password@host/name or sqlite:/path/to/file
	Listen   string `env:"LISTEN" envDefault:":8080"`

	// TrustedProxies are the addresses of reverse proxies whose X-Forwarded-For
	// is believed, as IPs or ranges.
	TrustedProxies []string `env:"TRUSTED_PROXIES"`

	// OnlyLocal counts visits as local when Docker hides where they come from,
	// also when that is a public network.
	OnlyLocal bool `env:"ONLY_LOCAL"`

	// Teams is for a server that several teams share, each with its own owner and people.
	// Nobody sees anything of another team, and new ones are added from the command line.
	Teams bool `env:"TEAMS"`
	// BoardPeople is how many people can be on one board, with whoever made it. 0 is no limit.
	BoardPeople int `env:"BOARD_PEOPLE" envDefault:"0"`

	// BetaInvitesEach is only for a hosted beta (ADR-023): how many people everybody on a team
	// can invite. With 0, only its owner can, without a limit.
	BetaInvitesEach int `env:"BETA_INVITES_EACH" envDefault:"0"`

	// Files is where attachments go: a folder, or s3://bucket?region=...
	Files       string `env:"FILES" envDefault:"/data/files"`
	MaxUploadMB int64  `env:"MAX_UPLOAD_MB" envDefault:"25"`
	// TeamFilesMB and TeamTextMB are the most that one team can store, or everybody on an
	// install without teams. 0 is no limit.
	TeamFilesMB   int64 `env:"TEAM_FILES_MB" envDefault:"0"`
	TeamTextMB    int64 `env:"TEAM_TEXT_MB" envDefault:"0"`
	RequestsLimit int   `env:"REQUESTS_PER_MINUTE" envDefault:"3000"`

	// AssetsURL is another address with the files of the web app, such as a CDN. Pages
	// load them from there while it has the same ones as the server.
	AssetsURL string `env:"ASSETS_URL"`

	// Releases answers with the latest release, in the form GitHub uses.
	Releases string `env:"RELEASES_URL" envDefault:"https://api.github.com/repos/ubermuda/boardie/releases/latest"`

	// Gravatar has pictures of people by the hash of their email address.
	Gravatar string `env:"GRAVATAR_URL" envDefault:"https://gravatar.com/avatar/"`

	// LinkTitles says which pages the server asks for their title when somebody adds a link:
	// public ones, all with those on a private network, or none with off.
	LinkTitles string `env:"LINK_TITLES" envDefault:"public"`

	SMTP  SMTP  `envPrefix:"SMTP_"`
	Terms Terms `envPrefix:"TERMS_"`
	OIDC  OIDC  `envPrefix:"OIDC_"`

	// Proxies and Base are parsed from the values above.
	Proxies []netip.Prefix `env:"-"`
	Base    *url.URL       `env:"-"`
}

type SMTP struct {
	Host     string `env:"HOST"`
	Port     int    `env:"PORT" envDefault:"587"`
	Username string `env:"USERNAME"`
	Password string `env:"PASSWORD"`
	From     string `env:"FROM"`
}

// Terms are what people agree to before they come in, on a server for several teams.
type Terms struct {
	URL        string `env:"URL"`
	PrivacyURL string `env:"PRIVACY_URL"`
	// Version is any text, such as a date. People are asked again when it changes.
	Version string `env:"VERSION"`
}

type OIDC struct {
	Issuer       string `env:"ISSUER"`
	ClientID     string `env:"CLIENT_ID"`
	ClientSecret string `env:"CLIENT_SECRET"`
	Name         string `env:"NAME" envDefault:"OpenID Connect"` // shown on the button
}

const Prefix = "BOARDIE_"

func Load() (Config, error) {
	c, err := env.ParseAsWithOptions[Config](env.Options{Prefix: Prefix})
	if err != nil {
		return c, err
	}
	return c, c.Finish()
}

// Finish checks the values and fills in the parsed ones.
func (c *Config) Finish() error {
	u, err := url.Parse(strings.TrimRight(c.URL, "/"))
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return fmt.Errorf("%sURL must be a full address such as https://boardie.example.com", Prefix)
	}
	if u.Path != "" || u.RawQuery != "" {
		return fmt.Errorf("%sURL can’t have a path: the app needs its own host name", Prefix)
	}
	c.Base, c.URL = u, u.String()
	if c.AssetsURL != "" {
		a, err := url.Parse(strings.TrimRight(c.AssetsURL, "/"))
		if err != nil || a.Scheme != "https" && a.Hostname() != "localhost" && a.Hostname() != "127.0.0.1" || a.Host == "" || a.RawQuery != "" || a.Fragment != "" || strings.ContainsAny(a.String(), "\"'<>;, ") {
			return fmt.Errorf("%sASSETS_URL must be a full address such as https://files.example.com", Prefix)
		}
		c.AssetsURL = a.String()
	}
	c.Proxies = nil
	for _, s := range c.TrustedProxies {
		if s = strings.TrimSpace(s); s == "" {
			continue
		}
		p, err := netip.ParsePrefix(s)
		if err != nil {
			a, err := netip.ParseAddr(s)
			if err != nil {
				return fmt.Errorf("%sTRUSTED_PROXIES: %q is not an IP address or range", Prefix, s)
			}
			p = netip.PrefixFrom(a, a.BitLen())
		}
		c.Proxies = append(c.Proxies, p.Masked())
	}
	if c.MaxUploadMB < 1 || c.RequestsLimit < 1 {
		return errors.New("the upload and request limits must be at least 1")
	}
	if c.TeamFilesMB < 0 || c.TeamTextMB < 0 {
		return errors.New("the limits for a team can't be below 0, which is no limit")
	}
	if c.BoardPeople < 0 {
		return fmt.Errorf("%sBOARD_PEOPLE can't be below 0, which is no limit", Prefix)
	}
	if c.BetaInvitesEach < 0 || c.BetaInvitesEach > 0 && !c.Teams {
		return fmt.Errorf("%sBETA_INVITES_EACH is for %sTEAMS, and can't be below 0", Prefix, Prefix)
	}
	if !slices.Contains([]string{"", titles.Off, titles.Public, titles.All}, c.LinkTitles) {
		return fmt.Errorf("%sLINK_TITLES must be %s, %s, or %s", Prefix, titles.Public, titles.All, titles.Off)
	}
	if c.Teams && c.LinkTitles == titles.All {
		return fmt.Errorf("%sLINK_TITLES can't be %s with %sTEAMS, or everybody could read titles from the network of the server", Prefix, titles.All, Prefix)
	}
	if c.Teams && c.OnlyLocal {
		return fmt.Errorf("%sONLY_LOCAL can't be used with %sTEAMS, where everybody signs in", Prefix, Prefix)
	}
	if c.Teams && c.SMTP.Host == "" {
		return fmt.Errorf("%sSMTP_HOST is needed with %sTEAMS, to check that an email address belongs to whoever adds it", Prefix, Prefix)
	}
	if t := c.Terms; t != (Terms{}) {
		if !c.Teams {
			return fmt.Errorf("%sTERMS_URL is for %sTEAMS, where people agree to them when they come in", Prefix, Prefix)
		}
		if t.Version == "" || len(t.Version) > 100 {
			return fmt.Errorf("%sTERMS_VERSION is needed with %sTERMS_URL, such as the date they are from", Prefix, Prefix)
		}
		for name, at := range map[string]string{"URL": t.URL, "PRIVACY_URL": t.PrivacyURL} {
			if u, err := url.Parse(at); err != nil || u.Scheme != "https" && u.Scheme != "http" || u.Host == "" {
				return fmt.Errorf("%sTERMS_%s must be a full address such as https://example.com/terms", Prefix, name)
			}
		}
	}
	if c.SMTP.Host != "" && c.SMTP.From == "" {
		return fmt.Errorf("%sSMTP_FROM is needed to send email", Prefix)
	}
	if c.OIDC.Issuer != "" && c.OIDC.ClientID == "" {
		return fmt.Errorf("%sOIDC_CLIENT_ID is needed for OpenID Connect", Prefix)
	}
	return nil
}
