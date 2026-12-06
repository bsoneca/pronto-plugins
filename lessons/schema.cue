// pronto-lessons: guided lessons for any app (PRONTO-1454, design docs/designs/PRONTO-1454.md in pronto).
// A course is parts, a part is chapters, a chapter is a script of opaque move tokens the app's board adapter
// understands (lessons/README.md). Every line a player reads is a #Line: closed over the course's locales, so a
// missing or an extra translation fails `cue vet`.
package lessons

import (
	"list"
	"strconv"
	"strings"
)

#Course: {
	id:   =~"^[a-z][a-z0-9_]*$"
	flag: =~"^[a-z][a-z0-9_]*$"
	// The languages every line carries, exactly.
	locales: [=~"^[a-z]{2}(-[A-Z]{2})?$", ...=~"^[a-z]{2}(-[A-Z]{2})?$"]
	hint: price: int & >=0
	// Whether a guest (an account the auth plane minted with no sign-in) may play. False: `lessons.gate` refuses one. True: the gate
	// leaves guests to the app's price hook (`lessons_app.price(who, course)`: NULL or negative refuses them there).
	guests: bool | *false
	// Whether the app limits what a player may lose and ask for in this course (lessons/README.md, "Budget"): the database asks the app's
	// `lessons_app.budget(who, course)` and calls `lessons_app.spend(who, course, kind, entry)`. False: nothing is asked, nothing spent.
	budget: bool | *false
	// A budget course's hints are limited by the app's hooks, not charged: its hint price is 0.
	if budget {hint: price: 0}
	parts: [#Part, ...#Part]

	// One line of speech: one non-empty text per locale of the course, no more and no fewer.
	#Line: {for l in locales {(l): string & !=""}}

	// No line names a move the player has yet to find (PRONTO-1736). The page holds no answer, but every line of every chapter ships
	// whole in the message catalogues, so no line of the course, whenever it is read, may contain the token of a ply the
	// player moves (from `shown` on, in any chapter), in any locale, whatever its case. An app whose players read moves in another
	// notation (SAN) adds its own check for that notation.
	// The `also` tokens of a step are answers the player may give there, so they are as unspoken as the move itself.
	_playerTokens: list.Concat([
		[for pt in parts for ch in pt.chapters for p in list.Range(ch.shown, len(ch.moves), 1) if mod(p, 2) == pt.player if ch.moves[p] != "" {strings.ToLower(ch.moves[p])}],
		[for pt in parts for ch in pt.chapters for _, st in ch.steps if st.also != _|_ for t in st.also {strings.ToLower(t)}],
	])
	_lines: {for l in locales {(l): list.Concat([
		[for pt in parts for c in pt.complaints {strings.ToLower(c[l])}],
		[for pt in parts for ch in pt.chapters {strings.ToLower(ch.intro[l])}],
		[for pt in parts for ch in pt.chapters {strings.ToLower(ch.outro[l])}],
		[for pt in parts for ch in pt.chapters for _, st in ch.steps if st.say != _|_ {strings.ToLower(st.say[l])}],
		[for pt in parts for ch in pt.chapters for _, st in ch.steps if st.wrong != _|_ for w in st.wrong {strings.ToLower(w[l])}],
	])}}
	_noTokenSpoken: {for l in locales for t in _playerTokens {
		"\(l)/\(t)": true & (len([for x in _lines[l] if strings.Contains(x, t) {x}]) == 0)
	}}

	// A chapter id is unique within the course, whichever part holds it.
	_uniqueChapters: [for p in parts for c in p.chapters {c.id}] & list.UniqueItems()

	#Part: {
		id:      =~"^[a-z][a-z0-9_]*$"
		teacher: string
		army:    string
		side:    string
		// Which plies the player moves: 0 the even plies (0, 2, ...), 1 the odd ones.
		player: 0 | 1
		reward: int & >=0
		bonus:  int & >=0
		// The teacher's complaints for a wrong move: a pool no line of which repeats until all were said.
		complaints: [#Line, #Line, #Line, #Line, #Line, #Line, #Line, #Line, ...#Line]
		chapters: [#Chapter, ...#Chapter]

		// No two complaints say the same in any locale: a repeated text is a repeated line.
		_distinctComplaints: {for l in locales {(l): [for c in complaints {c[l]}] & list.UniqueItems()}}

		#Chapter: {
			id: =~"^[a-z][a-z0-9_]*$"
			// Opaque tokens, one per ply; only the app's adapter reads them.
			moves: [string, ...string]
			// How many leading plies play by themselves; the player has a ply at or after it.
			shown: int & >=0 & <len(moves)
			// Opaque, the app's: what the board starts from, handed to the adapter's `start(setup)` (absent: `start()`).
			setup?: string & strings.MaxRunes(128)
			_hasPlayerPly: true & (len([for p in list.Range(shown, len(moves), 1) if mod(p, 2) == player {p}]) > 0)
			// What the end of the script must be, in the app's words (opaque here).
			claim: string
			intro: #Line
			outro: #Line
			// By ply (index into moves, no leading zero): `say` after the player's right move, `wrong` lines for a
			// wrong one, used in order. A key is a ply the player moves, from `shown` on.
			// `also`: other tokens accepted as right at the ply, besides the script's own (the database judges the token or any of them;
			// the script goes on as written). None may repeat, nor be the ply's own token.
			steps: [=~"^(0|[1-9][0-9]*)$"]: {
				say?: #Line
				wrong?: [...#Line]
				also?: [(string & !=""), ...(string & !="")]
			}
			_alsoDistinct: {for k, st in steps if st.also != _|_ {
				(k): list.Concat([[moves[strconv.Atoi(k)]], st.also]) & list.UniqueItems()
			}}
			_stepKeys: {for k, _ in steps {
				(k): true & (strconv.Atoi(k) >= shown) & (strconv.Atoi(k) < len(moves)) & (mod(strconv.Atoi(k), 2) == player)
			}}
		}
	}

}
