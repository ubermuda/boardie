// Package cli is the command line tool. It only calls the public API: what the
// app allows, and what it says when it refuses, is decided there.
package cli

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/spf13/cobra"
	"golang.org/x/term"
)

// Exit codes, which the help of the main command explains.
const (
	exitFailed   = 1
	exitUsage    = 2
	exitNotFound = 3
	exitSignIn   = 4
)

// failure is an error with its own exit code.
type failure struct {
	code int
	text string
}

func (f *failure) Error() string { return f.text }

func fail(code int, format string, args ...any) error {
	return &failure{code, fmt.Sprintf(format, args...)}
}

const about = `Work with your Boardie boards from the command line.

Sign in once with "boardie login". Without a browser, set BOARDIE_URL and
BOARDIE_KEY instead; a key comes from Settings, under "Agents and scripts".

Boards, lists and cards can be given by name, ID or link, and boards and cards
also by code, such as HOME or HOME-42. Everything else has an
ID, which "boardie card show" prints. A text given as "-" is read from the input.`

const codes = `
Exit codes:
  0  it worked
  1  it failed
  2  the command was not right
  3  nothing, or more than one thing, has that name or ID
  4  you are not signed in
`

type app struct {
	in       io.Reader
	out, err io.Writer
	terminal bool // a person can answer questions
	version  string

	json, yes bool
	board     string
	// open lets a command try without a sign-in. The server then decides, as it
	// does for a browser. Only for commands that change nothing: a change would
	// show under the owner's name.
	open bool

	api *client
}

// Run runs one command and returns its exit code.
func Run(ctx context.Context, version string, args []string, in io.Reader, out, errs io.Writer) int {
	a := &app{in: in, out: out, err: errs, version: version}
	if f, ok := in.(*os.File); ok {
		a.terminal = term.IsTerminal(int(f.Fd()))
	}
	root := a.root()
	root.SetArgs(args)
	root.SetIn(in)
	root.SetOut(out)
	root.SetErr(errs)
	at, err := root.ExecuteContextC(ctx)
	if err == nil {
		return 0
	}
	var f *failure
	if !errors.As(err, &f) {
		// Only cobra's own errors have no code: a wrong flag or argument.
		f = &failure{exitUsage, fmt.Sprintf("%s\nSee: %s --help", err, at.CommandPath())}
	}
	if ctx.Err() != nil {
		f = &failure{exitFailed, "Stopped."}
	}
	fmt.Fprintln(errs, clean(f.text))
	return f.code
}

func (a *app) root() *cobra.Command {
	root := &cobra.Command{
		Use: "boardie", Short: "Work with your Boardie boards", Long: about, Version: a.version,
		SilenceErrors: true, SilenceUsage: true,
	}
	root.SetVersionTemplate("{{.Version}}\n")
	root.CompletionOptions.HiddenDefaultCmd = true
	root.PersistentFlags().BoolVar(&a.json, "json", false, "print the API's answer as JSON")
	root.AddCommand(
		a.boards(), a.lists(), a.cards(), a.checklists(), a.items(), a.comments(), a.files(), a.history(), a.archive(), a.watch(),
		a.login(), a.logout(), a.status(),
	)
	usage := root.UsageTemplate()
	root.SetUsageTemplate(usage + `{{if not .HasParent}}` + codes + `{{end}}`)
	return root
}

// group holds commands about one kind of thing.
func group(use, short string, cmds ...*cobra.Command) *cobra.Command {
	c := &cobra.Command{Use: use, Short: short, RunE: func(c *cobra.Command, args []string) error {
		if len(args) > 0 {
			return fmt.Errorf("there is no command %q", c.CommandPath()+" "+args[0])
		}
		return c.Help()
	}}
	c.AddCommand(cmds...)
	return c
}

type run func(ctx context.Context, args []string) error

func command(use, short, example string, args cobra.PositionalArgs, fn run) *cobra.Command {
	if example != "" {
		example = "  " + strings.ReplaceAll(example, "\n", "\n  ")
	}
	return &cobra.Command{Use: use, Short: short, Example: example, Args: args, DisableFlagsInUseLine: false, RunE: func(c *cobra.Command, args []string) error {
		err := fn(c.Context(), args)
		var f *failure
		if err != nil && !errors.As(err, &f) {
			err = &failure{exitFailed, err.Error()}
		}
		return err
	}}
}

// text returns a value, or what is on the input when it is "-".
func (a *app) text(v string) (string, error) {
	if v != "-" {
		return v, nil
	}
	b, err := io.ReadAll(a.in)
	return strings.TrimRight(string(b), "\r\n"), err
}

// deletes adds the flag that skips the question of sure.
func (a *app) deletes(c *cobra.Command) *cobra.Command {
	c.Flags().BoolVarP(&a.yes, "yes", "y", false, "don't ask first")
	return c
}

// sure asks before something is gone for good.
func (a *app) sure(what string) error {
	if a.yes {
		return nil
	}
	if !a.terminal {
		return fail(exitUsage, "This deletes %s for good. Add --yes to do it.", what)
	}
	fmt.Fprintf(a.err, "Delete %s for good? [y/N] ", clean(what))
	answer, _ := bufio.NewReader(a.in).ReadString('\n')
	switch strings.ToLower(strings.TrimSpace(answer)) {
	case "y", "yes":
		return nil
	}
	return fail(exitFailed, "Nothing was deleted.")
}

// say prints a line for people, or the answer for programs.
func (a *app) say(answer any, format string, args ...any) error {
	if a.json {
		return a.print(answer)
	}
	a.line(format, args...)
	return nil
}

// ok is the answer for programs when the API has none.
var ok = map[string]bool{"ok": true}

func (a *app) print(v any) error {
	e := json.NewEncoder(a.out)
	e.SetEscapeHTML(false)
	e.SetIndent("", "  ")
	return e.Encode(v)
}

func (a *app) line(format string, args ...any) {
	fmt.Fprintln(a.out, clean(fmt.Sprintf(format, args...)))
}

// clean removes what could control the terminal: anyone can write on a card.
func clean(s string) string {
	return strings.Map(func(r rune) rune {
		if r < ' ' && r != '\n' && r != '\t' || r >= 0x7f && r < 0xa0 {
			return -1
		}
		return r
	}, s)
}

// Valid tells whether a command would be understood, without running it. The
// tests check the guides with it.
func Valid(args []string) error {
	a := &app{version: "any"}
	c, rest, err := a.root().Find(args)
	if err != nil {
		return err
	}
	c.InitDefaultHelpFlag()
	c.InitDefaultVersionFlag()
	if err := c.ParseFlags(rest); err != nil {
		return err
	}
	if help, _ := c.Flags().GetBool("help"); help {
		return nil
	}
	if v := c.Flags().Lookup("version"); v != nil && v.Changed {
		return nil
	}
	if c.HasSubCommands() {
		return fmt.Errorf("%s needs a command", c.CommandPath())
	}
	return errors.Join(c.ValidateArgs(c.Flags().Args()), c.ValidateRequiredFlags(), c.ValidateFlagGroups())
}

// Examples returns the examples in the help of every command.
func Examples() string {
	var b strings.Builder
	var walk func(*cobra.Command)
	walk = func(c *cobra.Command) {
		b.WriteString(c.Example + "\n")
		for _, sub := range c.Commands() {
			walk(sub)
		}
	}
	walk((&app{}).root())
	return b.String()
}
