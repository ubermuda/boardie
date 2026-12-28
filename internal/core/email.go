package core

// Email is a message to the person, with one thing to do. How it looks is up to
// whoever sends it.
type Email struct {
	Subject string // also the title above the text
	Text    string
	Code    string // to type somewhere, instead of a button
	Button  string
	Link    string // where the button goes
	Note    string // smaller, under the button
}
