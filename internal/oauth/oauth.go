package oauth

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"time"

	"authelia.com/provider/oauth2"
	"authelia.com/provider/oauth2/compose"
	"authelia.com/provider/oauth2/handler/cimd"
	"authelia.com/provider/oauth2/handler/rfc7591"
	"github.com/go-chi/chi/v5"
	"github.com/modelcontextprotocol/go-sdk/auth"
	"github.com/modelcontextprotocol/go-sdk/oauthex"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
)

const (
	codeTime    = 5 * time.Minute
	accessTime  = time.Hour
	refreshTime = 365 * 24 * time.Hour
	answerTime  = 15 * time.Minute // for the person to answer
)

// ResourcePath describes, for agents, who gives access to /mcp.
const ResourcePath = "/.well-known/oauth-protected-resource/mcp"

type Service struct {
	store    *storage
	tx       core.Transactor
	access   *access.Service
	base     string
	provider oauth2.Provider
	config   *oauth2.Config
}

func New(ctx context.Context, store Store, tx core.Transactor, a *access.Service, base string) (*Service, error) {
	secret, err := a.Secret(ctx, "oauth")
	if err != nil {
		return nil, err
	}
	s := &Service{store: &storage{Store: store}, tx: tx, access: a, base: base}
	any := func([]string, string) bool { return true }
	here := func(_, wanted []string) error {
		for _, w := range wanted {
			if w = strings.TrimRight(w, "/"); w != base && w != base+"/mcp" {
				return oauth2.ErrInvalidTarget
			}
		}
		return nil
	}
	c := &oauth2.Config{
		Issuer: base, GlobalSecret: secret,
		AuthorizeCodeLifespan: codeTime, AccessTokenLifespan: accessTime, RefreshTokenLifespan: refreshTime,
		// Agents may ask for any scope, and always get a refresh token. The only
		// one that means something is in wantsToRead. What an agent can do is kept
		// with the agent, so its tokens never decide that.
		ScopeStrategy: any, ResourceStrategy: here, RefreshTokenScopes: []string{},
		TokenEndpointAuthMethods: []string{"none"}, RevocationEndpointAuthMethods: []string{"none"},
		// Agents choose their state, and PKCE protects them when it is weak.
		MinParameterEntropy:          1,
		AuthorizeErrorRedirectPolicy: answered{},
	}
	compose.ApplyOAuth21Profile(c)
	resolver, err := cimd.NewResolver(cimd.Config{
		Storage: s.store, HTTPClient: oauth2.NewSpecialUseAddressGuardedHTTPClient(), ValidatorConfig: c, Filter: filter{},
		TokenEndpointAuthMethods: []string{"none"},
		// The library's own checks refuse what popular agents use: the name
		// localhost, and schemes such as cursor. The filter checks instead.
		Validators: []oauth2.ClientRegistrationValidator{},
	})
	if err != nil {
		return nil, err
	}
	c.ClientIDMetadataDocumentResolver = lookup{resolver}
	s.config = c
	s.provider = compose.Compose(c, s.store, compose.NewOAuth2HMACStrategy(c),
		compose.OAuth2AuthorizeExplicitFactory, compose.OAuth2RefreshTokenGrantFactory, compose.OAuth2PKCEFactory,
		compose.OAuth2TokenIntrospectionFactory, compose.OAuth2TokenRevocationFactory)
	return s, compose.ValidateOAuth21Profile(ctx, c)
}

// answered sends a refusal back to any agent, because a signed-in person gave it. Other
// errors come before anybody signed in. They don't go to an agent known by a web address:
// anyone can publish one, and would get a link here that leads to their own site.
type answered struct {
	oauth2.DefaultAuthorizeErrorRedirectPolicy
}

func (p answered) TrustAuthorizeErrorRedirectURI(ctx context.Context, a oauth2.AuthorizeRequester, err error) bool {
	return errors.Is(err, oauth2.ErrAccessDenied) || p.DefaultAuthorizeErrorRedirectPolicy.TrustAuthorizeErrorRedirectURI(ctx, a, err)
}

// Mount adds the addresses that agents use.
func (s *Service) Mount(r chi.Router) {
	resource := auth.ProtectedResourceMetadataHandler(&oauthex.ProtectedResourceMetadata{
		Resource: s.base + "/mcp", AuthorizationServers: []string{s.base}, BearerMethodsSupported: []string{"header"}, ResourceName: "Boardie",
	})
	r.Handle(ResourcePath, resource)
	r.Handle("/.well-known/oauth-protected-resource", resource)
	r.Get("/.well-known/oauth-authorization-server", s.metadata)
	r.Get("/oauth/authorize", s.authorize)
	r.Post("/oauth/token", s.token)
	r.Post("/oauth/revoke", s.revoke)
	r.Post("/oauth/register", s.register)
}

func (s *Service) metadata(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	reply(w, http.StatusOK, map[string]any{
		"issuer":                                         s.base,
		"authorization_endpoint":                         s.base + "/oauth/authorize",
		"token_endpoint":                                 s.base + "/oauth/token",
		"registration_endpoint":                          s.base + "/oauth/register",
		"revocation_endpoint":                            s.base + "/oauth/revoke",
		"response_types_supported":                       []string{"code"},
		"response_modes_supported":                       []string{"query"},
		"grant_types_supported":                          grantTypes,
		"code_challenge_methods_supported":               []string{"S256"},
		"token_endpoint_auth_methods_supported":          []string{"none"},
		"revocation_endpoint_auth_methods_supported":     []string{"none"},
		"client_id_metadata_document_supported":          true,
		"authorization_response_iss_parameter_supported": true,
	})
}

func reply(w http.ResponseWriter, status int, v any) {
	h := w.Header()
	h.Set("Content-Type", "application/json")
	if h.Get("Cache-Control") == "" {
		h.Set("Cache-Control", "no-store")
	}
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

// Registering

// adjust makes a program's description fit what it can do here. Programs on
// the person's own computer listen on any port, which only native ones may.
func adjust(m *oauth2.ClientRegistrationMetadata) error {
	native := false
	if len(m.RedirectURIs) == 0 {
		return oauth2.ErrInvalidRedirectURI.WithHint("At least one redirect URI is needed.")
	}
	for _, raw := range m.RedirectURIs {
		u, err := url.Parse(raw)
		if err != nil || !safe(u) {
			return oauth2.ErrInvalidRedirectURI.WithHint("Redirect URIs must use https, a loopback address, or a scheme of the app’s own.")
		}
		native = native || u.Scheme != "https"
	}
	if strings.ContainsRune(m.ClientName, 0) {
		return oauth2.ErrInvalidClientMetadata.WithHint("The name contains characters that can’t be saved.")
	}
	m.ApplicationType = "web"
	if native {
		m.ApplicationType = "native"
	}
	m.TokenEndpointAuthMethod = "none"
	m.GrantTypes, m.ResponseTypes = grantTypes, []string{"code"}
	return nil
}

// Schemes that do something in the browser itself, or open files.
var unsafeSchemes = []string{"javascript", "data", "vbscript", "blob", "file", "filesystem", "about", "view-source", "ws", "wss", "ftp", "chrome", "intent"}

func safe(u *url.URL) bool {
	switch u.Scheme {
	case "https":
		return u.Hostname() != "" && u.User == nil
	case "http":
		return loopback(u) && u.User == nil
	case "":
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	// Windows opens its own programs with ms- and search-ms, and passes them what comes after.
	return !slices.Contains(unsafeSchemes, scheme) && !strings.HasPrefix(scheme, "ms-") && !strings.HasPrefix(scheme, "search") && u.Opaque == ""
}

func loopback(u *url.URL) bool {
	h := u.Hostname()
	ip := net.ParseIP(h)
	return h == "localhost" || (ip != nil && ip.IsLoopback())
}

// filter does the same for programs known by a web address.
type filter struct{}

func (filter) FilterClientRegistrationMetadata(_ context.Context, _ oauth2.Client, m *oauth2.ClientRegistrationMetadata) error {
	return adjust(m)
}

func newClient(ctx context.Context, id string, m *oauth2.ClientRegistrationMetadata, at time.Time) (oauth2.Client, error) {
	c, err := rfc7591.NewDefaultClientRegistrationStrategy().NewClient(ctx, id, nil, m)
	if r, ok := c.(*oauth2.DefaultRegisteredClient); ok {
		r.ClientIDIssuedAt = at
	}
	return c, err
}

// register lets any program introduce itself. That gives it nothing yet: the
// person still has to approve it.
func (s *Service) register(w http.ResponseWriter, r *http.Request) {
	fail := func(err error) {
		e := oauth2.ErrorToRFC6749Error(err)
		reply(w, http.StatusBadRequest, map[string]string{"error": e.ErrorField, "error_description": e.GetDescription()})
	}
	var all oauth2.ClientRegistrationMetadata
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10)).Decode(&all); err != nil {
		fail(oauth2.ErrInvalidClientMetadata.WithHint("The body must be JSON, and at most 16 KB."))
		return
	}
	// Only what is used is kept.
	m := oauth2.ClientRegistrationMetadata{RedirectURIs: all.RedirectURIs, ClientName: all.ClientName}
	if err := adjust(&m); err != nil {
		fail(err)
		return
	}
	id, now := "app_"+rand.Text(), core.Now()
	raw, err := json.Marshal(m)
	if err == nil {
		err = s.store.SaveClient(r.Context(), id, raw, now)
	}
	if err != nil {
		s.broken(w, "registering an agent failed", err)
		return
	}
	reply(w, http.StatusCreated, map[string]any{
		"client_id": id, "client_id_issued_at": now.Unix(), "client_name": m.ClientName, "redirect_uris": m.RedirectURIs,
		"grant_types": m.GrantTypes, "response_types": m.ResponseTypes, "token_endpoint_auth_method": m.TokenEndpointAuthMethod, "application_type": m.ApplicationType,
	})
}

func (s *Service) broken(w http.ResponseWriter, msg string, err error) {
	if !errors.Is(err, context.Canceled) {
		slog.Error(msg, "error", err)
	}
	reply(w, http.StatusInternalServerError, map[string]string{"error": "server_error", "error_description": "Something went wrong on the server. Try again."})
}

// Approving

// mostQuery is far more than agents send, in bytes.
const mostQuery = 8 << 10

// used are the parts of a request that mean something here. Only they are kept.
var used = []string{"client_id", "redirect_uri", "response_type", "response_mode", "scope", "state", "code_challenge", "code_challenge_method", "resource"}

func onlyUsed(query url.Values) string {
	kept := url.Values{}
	for _, k := range used {
		if v, ok := query[k]; ok {
			kept[k] = v
		}
	}
	return kept.Encode()
}

// request reads an authorization request and checks it.
func (s *Service) request(ctx context.Context, query string) (oauth2.AuthorizeRequester, error) {
	r, err := http.NewRequestWithContext(ctx, http.MethodGet, s.base+"/oauth/authorize?"+query, nil)
	if err != nil {
		return nil, err
	}
	a, err := s.provider.NewAuthorizeRequest(ctx, r)
	if err != nil {
		return a, err
	}
	if !safe(a.GetRedirectURI()) {
		return nil, oauth2.ErrInvalidRequest.WithHint("The redirect URI isn’t allowed.")
	}
	return a, nil
}

// authorize keeps the request and asks the person.
func (s *Service) authorize(w http.ResponseWriter, r *http.Request) {
	ctx, id := r.Context(), rand.Text()
	to := "/approve?request=" + id
	var a oauth2.AuthorizeRequester
	var err error
	if len(r.URL.RawQuery) > mostQuery {
		err = oauth2.ErrInvalidRequest.WithHint("The request is too long.")
	} else {
		a, err = s.request(ctx, r.URL.RawQuery)
	}
	if err != nil {
		if a != nil && a.IsRedirectURIValid() && safe(a.GetRedirectURI()) && s.config.AuthorizeErrorRedirectPolicy.TrustAuthorizeErrorRedirectURI(ctx, a, err) {
			s.provider.WriteAuthorizeError(ctx, w, a, err)
			return
		}
		// Not back to the agent: that address can't be trusted. The page then
		// says that the request can't be used, or that the agent has a wrong address for
		// this app, which connecting again doesn't solve.
		if errors.Is(err, oauth2.ErrInvalidTarget) {
			to = "/approve?wrong=address"
		}
		e := oauth2.ErrorToRFC6749Error(err)
		slog.Warn("an agent’s request to connect was refused", "error", e.ErrorField, "reason", e.GetDescription())
	} else if err = s.store.SaveRequest(ctx, id, onlyUsed(r.URL.Query()), time.Now().Add(answerTime)); err != nil {
		s.broken(w, "saving a request to connect failed", err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	http.Redirect(w, r, to, http.StatusSeeOther)
}

// Asking is what the person sees before they answer.
type Asking struct {
	Name     string `json:"name" doc:"What the agent calls itself"`
	Site     string `json:"site" doc:"Where the browser goes afterwards"`
	ReadOnly bool   `json:"readOnly" doc:"It asked for read-only access"`
}

// wantsToRead says whether an agent asks for read-only access: with the scope read, and
// not write. The person decides what it gets.
func wantsToRead(a oauth2.AuthorizeRequester) bool {
	return a.GetRequestedScopes().Has("read") && !a.GetRequestedScopes().Has("write")
}

func (s *Service) Asking(ctx context.Context, id string) (v Asking, err error) {
	a, err := s.waiting(ctx, id)
	if err != nil {
		return v, err
	}
	v.ReadOnly = wantsToRead(a)
	to := a.GetRedirectURI()
	switch {
	case to.Scheme != "https" && to.Scheme != "http":
		v.Site = "the app that opens " + to.Scheme + " links"
	case loopback(to):
		v.Site = "an app on this computer"
	default:
		v.Site = to.Host
	}
	if v.Name = strings.Join(strings.Fields(nameOf(a.GetClient())), " "); v.Name == "" {
		v.Name = "Agent"
	}
	if r := []rune(v.Name); len(r) > 80 {
		v.Name = string(r[:80])
	}
	return v, nil
}

// nameOf is what an agent calls itself.
func nameOf(c oauth2.Client) string {
	switch c := c.(type) {
	case *oauth2.DefaultRegisteredClient:
		return c.ClientName
	case *cimd.Client:
		return c.ClientName
	}
	return ""
}

func (s *Service) waiting(ctx context.Context, id string) (oauth2.AuthorizeRequester, error) {
	expired := core.NotFound("This request has expired. Connect again from your agent.")
	query, err := s.store.Request(ctx, id)
	if core.KindOf(err) == core.KindNotFound {
		return nil, expired
	}
	if err != nil {
		return nil, err
	}
	a, err := s.request(ctx, query)
	if err != nil {
		slog.Warn("a request to connect stopped working", "error", err)
		return nil, expired
	}
	return a, nil
}

// Answer connects the agent, or refuses it. It returns where to send the
// browser. The caller makes sure that this is the signed-in person. When readOnly is
// nil, the agent gets what it asked for.
func (s *Service) Answer(ctx context.Context, id string, approve bool, name string, readOnly *bool) (string, error) {
	a, err := s.waiting(ctx, id)
	if err != nil {
		return "", err
	}
	var to redirect
	if !approve {
		if err := s.store.EndRequest(ctx, id); err != nil {
			return "", err
		}
		s.provider.WriteAuthorizeError(ctx, &to, a, oauth2.ErrAccessDenied)
		return to.url()
	}
	reads := wantsToRead(a)
	if readOnly != nil {
		reads = *readOnly
	}
	err = s.access.ApproveAgent(ctx, name, nameOf(a.GetClient()), reads, func(ctx context.Context, g access.Agent) error {
		if err := s.store.EndRequest(ctx, id); err != nil {
			return err
		}
		if err := s.store.ApproveClient(ctx, a.GetClient().GetID()); err != nil {
			return err
		}
		for _, scope := range a.GetRequestedScopes() {
			if scope != "write" || !reads {
				a.GrantScope(scope)
			}
		}
		for _, target := range a.GetRequestedResource() {
			a.GrantResource(target)
		}
		res, err := s.provider.NewAuthorizeResponse(ctx, a, &oauth2.DefaultSession{Subject: string(g.ID)})
		if err != nil {
			return err
		}
		s.provider.WriteAuthorizeResponse(ctx, &to, a, res)
		return nil
	})
	if err != nil {
		if e := new(oauth2.RFC6749Error); errors.As(err, &e) && e.CodeField < 500 {
			return "", core.Invalid("The agent’s request can’t be used: %s", e.GetDescription())
		}
		return "", err
	}
	return to.url()
}

// redirect catches where the library would send the browser.
type redirect struct{ head http.Header }

func (r *redirect) Header() http.Header {
	if r.head == nil {
		r.head = http.Header{}
	}
	return r.head
}
func (*redirect) Write(b []byte) (int, error) { return len(b), nil }
func (*redirect) WriteHeader(int)             {}

func (r *redirect) url() (string, error) {
	if to := r.Header().Get("Location"); to != "" {
		return to, nil
	}
	return "", core.Invalid("The agent asked for an answer this app can’t give.")
}

// Tokens

func (s *Service) token(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	var (
		req oauth2.AccessRequester
		res oauth2.AccessResponder
		bad error
	)
	// All or nothing, so that a crash halfway doesn't cost the agent its
	// access. Refusals are kept too: a code or token used twice ends them all.
	err := s.tx.InTx(s.lookedUp(r), func(ctx context.Context) error {
		if req, bad = s.provider.NewAccessRequest(ctx, r, &oauth2.DefaultSession{}); bad == nil {
			res, bad = s.provider.NewAccessResponse(ctx, req)
		}
		return nil
	})
	if bad != nil {
		if e := oauth2.ErrorToRFC6749Error(bad); e.CodeField >= 500 {
			slog.Error("giving an agent access failed", "error", bad)
		}
		s.provider.WriteAccessError(r.Context(), w, req, bad)
		return
	}
	if err != nil {
		s.broken(w, "giving an agent access failed", err)
		return
	}
	s.provider.WriteAccessResponse(r.Context(), w, req, res)
}

func (s *Service) revoke(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	s.provider.WriteRevocationResponse(r.Context(), w, s.provider.NewRevocationRequest(r.Context(), r))
}

// CheckAPI is Check for the API. An agent that asked for access to /mcp only has
// that; the command line tool asks for all of the app.
func (s *Service) CheckAPI(ctx context.Context, token string) (core.Actor, error) {
	a, req, err := s.check(ctx, token)
	if err == nil && !slices.ContainsFunc(req.GetGrantedResource(), func(r string) bool { return strings.TrimRight(r, "/") == s.base }) {
		return core.Actor{}, core.Unauthorized("This access is only for MCP.")
	}
	return a, err
}

// Check returns who an access token belongs to.
func (s *Service) Check(ctx context.Context, token string) (core.Actor, error) {
	a, _, err := s.check(ctx, token)
	return a, err
}

func (s *Service) check(ctx context.Context, token string) (core.Actor, oauth2.AccessRequester, error) {
	session := &oauth2.DefaultSession{}
	use, req, err := s.provider.IntrospectToken(ctx, token, oauth2.AccessToken, session)
	if err != nil {
		if e := oauth2.ErrorToRFC6749Error(err); e.CodeField >= 500 {
			return core.Actor{}, nil, err
		}
		return core.Actor{}, nil, core.Unauthorized("This access has ended. Connect again.")
	}
	if use != oauth2.AccessToken {
		return core.Actor{}, nil, core.Unauthorized("Only access tokens work here.")
	}
	a, err := s.access.CheckAgent(ctx, core.ID(session.Subject))
	return a, req, err
}
