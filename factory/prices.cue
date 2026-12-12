// The factory's list prices, per model, dated (factory/README.md). Written once here and emitted to
// factory/prices.json, which ledger.js reads (`cue export ./factory -e prices --out json > factory/prices.json`;
// the `factory` unit suite holds the committed file equal to this one).
//
// Source: https://platform.claude.com/docs/en/about-claude/pricing (model pricing, prompt caching and long
// context pricing). From it:
//   - a 5-minute cache write is 1.25x the base input price, a 1-hour one 2x, both written below as arithmetic;
//   - a cache read is 0.1x the base input price on most models, 0.05x on Opus 5.5 and Sonnet 5.5, and
//     0.025x on Fable 5.2: each read price is written out, as the page lists it;
//   - Haiku 5.5 is priced by prompt length: a request whose prompt is over 100,000 tokens pays the higher
//     prices, and the prompt counts every input token of that request, cache reads and cache writes
//     included (`over` below; ledger.js promptTokens).
// The page gives no date for a price, so `from` of the first entries is 2026-11-01, the first day the
// ledger reads (the oldest transcripts on this Mac), not the day Anthropic set the price; a row dated
// before a model's first entry is unpriced. Sonnet 5's $2 / $10 is the standard price now, introductory at launch.
//
// Entries are append-only: a model's price changing is a new entry with a later `from`, never an edit of
// the old one, so a row keeps the price in force on its day (America/Sao_Paulo).
package factory

import "list"

#Day: =~"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"

// Dollars per million tokens. A rate may be zero, for a model the meter relays to a server that charges nothing
// (`meter.relay.local`); `_zeroOnlyLocal` below holds it to those models alone.
#Rates: {
	input:        number & >=0
	output:       number & >=0
	cacheRead:    number & >=0
	cacheWrite5m: number & >=0 | *(input * 1.25)
	cacheWrite1h: number & >=0 | *(input * 2)
}

#Entry: {
	from: #Day
	#Rates
	// Prompts longer than `above` tokens pay these rates instead.
	over?: {above: int & >0, #Rates}
}

prices: [string]: [#Entry, ...#Entry]

// Each model's entries, oldest first, `from` strictly rising.
_ordered: {for m, es in prices {(m): {for i, e in es if i > 0 {"\(i)": e.from > es[i-1].from}}}}
_ordered: [string]: [string]: true

// A rate of zero is a local model's alone: a model the meter relays to Anthropic is never free.
_zeroOnlyLocal: true & and([for m, es in prices for e in es for r in [e.input, e.output, e.cacheRead, e.cacheWrite5m, e.cacheWrite1h] {(r != 0) || list.Contains(meter.relay.local.models, m)}])

prices: {
	"claude-opus-5-5": [{from: "2026-11-01", input: 4, output: 20, cacheRead: 0.20}]
	"claude-sonnet-5-5": [{from: "2026-11-01", input: 2, output: 10, cacheRead: 0.10}]
	"claude-sonnet-5": [{from: "2026-11-01", input: 2, output: 10, cacheRead: 0.20}]
	"claude-haiku-5-5": [{
		from: "2026-11-01", input: 0.10, output: 0.50, cacheRead: 0.01
		over: {above: 100000, input: 0.50, output: 2.50, cacheRead: 0.05}
	}]
	"claude-fable-5-2": [{from: "2026-11-01", input: 8, output: 40, cacheRead: 0.20}]
	"claude-opus-4-8": [{from: "2026-11-01", input: 5, output: 25, cacheRead: 0.50}]
	// PRONTO-3671: the factory's implement actor can run code on the owner's Mac (mlx-serve, Qwen4 8-bit), through the meter.
	// It costs the owner's own electricity, so every rate is zero: the run's spend is bounded by the meter's call and output-token
	// caps (`meter.relay.local.caps`), not by dollars. No cache write, no long-prompt tier: the server bills neither.
	"qwen4-local": [{from: "2026-12-12", input: 0, output: 0, cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0}]
}
