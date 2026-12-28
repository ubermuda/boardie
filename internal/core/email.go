package core

// Email is a message to the person, with one thing to do. How it looks is up to
// whoever sends it.
type Email struct {
	Subject string // also the title above the text
	Text    string
	Button  string
	Link    string // where the button goes
	Code    string // to type instead of using the button
	Note    string // smaller, under the button
	// Other is something else they can do, as a small link under the note.
	Other, OtherLink string
}
