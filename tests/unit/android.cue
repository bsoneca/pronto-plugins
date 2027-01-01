// The Android terminal's compiler (android/template/terminal/compile.js, css.js): a page of HTML
// and CSS on linkedom comes out as a DivKit card, and what has no peer on Android is listed.
// A page is built by android.render(body, css, {width, scheme, base}); its root view is `root`,
// the views of the page `items`, the form variables `vars`, the unsupported `whats`.
package unit

// The usual rule for text that only a screen reader is given.
_only: ".only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap }"

// A sheet at the foot of the window over a scrim, and two layers put away: one clear, one moved off the window.
_sheet: """
	.sheet { display: flex; flex-direction: column; position: fixed; inset: auto 0 0 0; z-index: 20; width: 100%; box-sizing: border-box; margin: 0; border: 0; padding: 20px; max-height: 300px; overflow-y: auto; background: #ffffff }
	.scrim, .clear { position: fixed; inset: 0; z-index: 19; background: rgba(0, 0, 0, .5) }
	.clear { opacity: 0; pointer-events: none }
	.off { position: fixed; inset: auto 0 0 0; transform: translateY(100%) }
	"""

cases: {
	"a URL binding cleared by the shell matches an empty href guard, not an ordinary placeholder": {suite: "android", steps: [
		{call: "android.render", args: [#"<p><a href="{url}">bound</a></p><p><a href="">empty</a></p><p><a>plain</a></p><p><a href="/page">open</a></p>"#, #"p:has(a[href=""]) { display: none }"#, {emptyHref: true}]},
		{pick: ["items.length", "items.0.text", "items.1.items.0.text", "whats"], expect: [2, "plain", "open", []]},
	]}

	"auto-fit collapses only unused tracks, while auto-fill reserves them": {suite: "android", steps: [
		{call: "android.render", args: [#"<div><button>A</button><button hidden>B</button><button>C</button><button>D</button></div>"#, "div { display:grid; grid-template-columns:repeat(auto-fit,minmax(64px,1fr)); gap:16px }", {width: 372}]},
		{pick: ["items.0.items.0.items.length", "items.0.items.0.items.0.width.weight", "items.0.items.0.items.2.margins"], expect: [3, 108, null]},
		{call: "android.render", args: ["<div><button>A</button><button>B</button></div>", "div { display:grid; grid-template-columns:repeat(auto-fill,minmax(64px,1fr)); gap:16px }", {width: 372}]},
		{pick: ["items.0.items.0.items.length", "items.0.items.0.items.0.width.weight"], expect: [3, 77]},
		{call: "android.render", args: ["<div><button>A</button><button>B</button></div>", "div { display:grid; grid-template-columns:repeat(auto-fit,minmax(64px,1fr)); gap:16px } button:first-child { grid-column:span 2 }", {width: 372}]},
		{pick: ["items.0.items.0.items.length", "items.0.items.0.items.0.width.weight"], expect: [2, 232]},
	]}

	"a viewport minimum allows scrolling and flex growth consumes space before auto margins": {suite: "android", steps: [
		{call: "android.render", args: ["<main><section><header>title</header><article>body</article><footer>next</footer></section></main>", "main, section { display:flex; flex-direction:column; gap:16px } main { min-height:100dvh; box-sizing:border-box; padding:16px } section, article { flex:1 } footer { margin-top:auto }", {height: 780}]},
		{get: "items.0.items.0"},
		{value: "$", holds: {height: {type: "wrap_content", min_size: {value: 748}}, content_alignment_vertical: "space-between", items: [{item_spacing: 16, items: [{text: "title"}, {text: "body", height: {type: "wrap_content"}}]}, {text: "next"}]}},
	]}

	"automatic margins share the free height of a column with a minimum": {suite: "android", steps: [
		{call: "android.render", args: ["<div><b>a</b><b>b</b><b class=\"m\">c</b><b>d</b></div>", "div { display:flex; flex-direction:column; justify-content:center; gap:8px; min-height:200px } .m { margin-block:auto }"]},
		{get: "items.0"},
		{value: "$", holds: {height: {type: "wrap_content", min_size: {value: 200}}, content_alignment_vertical: "space-between", items: [
			{item_spacing: 8, clip_to_bounds: false, items: [{text: "a"}, {text: "b"}]},
			{margins: {top: 8}, height: {type: "wrap_content"}, items: [{text: "c"}]},
			{margins: {top: 8}, items: [{text: "d"}]},
		]}, why: "DivKit shares no height among weights under a minimum, so it spaces the groups between the margins"},
		{pick: ["item_spacing", "items.length"], expect: [null, 3], why: "the gap is not counted twice"},
		{call: "android.render", args: ["<div><b>a</b></div>", "div { display:flex; flex-direction:column; gap:8px; min-height:200px } b { margin-block:auto }"]},
		{pick: ["items.0.items.length", "items.0.items.0.items.length", "items.0.items.1.items.0.text", "items.0.items.1.margins", "items.0.items.2.items.length"], expect: [3, 0, "a", null, 0], why: "an only child stands halfway, between two empty groups"},
		{call: "android.render", args: ["<div><b>a</b><b>b</b></div>", "div { display:flex; flex-direction:row-reverse } b:first-child { margin-right:auto }"]},
		{pick: ["items.0.items.0.text", "items.0.items.1.text", "items.0.items.2.width.weight"], expect: ["b", "a", 1], why: "in a reversed row a right margin is still on the right"},
		{call: "android.render", args: ["<div><b>a</b></div>", "div { display:flex; flex-direction:column; min-height:100px; max-height:200px } b { height:240px; margin-block:auto }"]},
		{pick: ["items.0.content_alignment_vertical", "items.0.items.length", "items.0.items.1.text"], expect: [null, 3, "a"], why: "spacing apart content taller than a capped column would draw it over itself"},
		{call: "android.render", args: ["<div><b>a</b><p>b</p></div>", "div { display:flex; flex-direction:column; min-height:200px } p { margin:auto 0 0; border-top:1px solid #000 }"]},
		{pick: ["items.0.items.length", "items.0.items.1.items.0.items.0.type", "items.0.items.1.items.0.items.1.text"], expect: [2, "separator", "b"], why: "a child with a border keeps its automatic margin"},
	]}

	"a packaged fallback font and tiled stripes follow the sheet": {suite: "android", steps: [
		{call: "android.render", args: ["<p>hello</p>", "p { font-family: Missing, 'Round Face', sans-serif; background-image: linear-gradient(#aaa 1px, transparent 1px); background-size: 24px 20px }", {fonts: ["round face"], height: 50}]},
		{pick: ["items.0.font_family", "items.0.background.0.color_map.4.position", "items.0.background.0.color_map.11.position", "whats"], expect: ["round face", 0.4, 1, []]},
	]}

	"a bar takes its percentage of the chart content height": {suite: "android", steps: [
		{call: "android.render", args: [#"<div><div style="height:25%"></div><div style="height:0%"></div></div>"#, "body > div { display: flex; align-items: flex-end; height: 140px; padding: 10px; box-sizing: border-box } div div { flex: 1; min-height: 2px; background: blue }"]},
		{pick: ["items.0.items.0.height", "items.0.items.0.alignment_vertical", "items.0.items.1.height", "whats"], expect: [{type: "fixed", value: 30}, "bottom", {type: "fixed", value: 2}, []]},
		{call: "android.render", args: [#"<div><p style="height:25%">x</p></div>"#, "div { min-height: 120px }"]},
		{get: "whats", expect: ["height: 25%"], why: "a minimum alone is not a definite height"},
		{call: "android.render", args: [#"<div><p style="height:100%">x</p><p style="height:75%">y</p></div>"#, "div { height: 120px; padding: 8px }"]},
		{pick: ["items.0.items.0.height", "items.0.items.1.height"], expect: [{type: "match_parent"}, {type: "fixed", value: 90}]},
	]}

	"a flexible track can precede one trailing auto track": {suite: "android", steps: [
		{call: "android.render", args: ["<div><p>a</p><p>b</p><p>c</p></div>", "div { display: grid; grid-template-columns: 120px 1fr auto }"]},
		{pick: ["items.0.items.0.items.0.width", "items.0.items.0.items.1.width.type", "items.0.items.0.items.2.width.type", "whats"], expect: [{type: "fixed", value: 120}, "match_parent", "wrap_content", []]},
		{call: "android.render", args: ["<div><p>a</p></div>", "div { display: grid; grid-template-columns: 2fr auto } p { grid-column: span 2 }"]},
		{get: "whats", expect: ["a grid cell spanning auto and other tracks"]},
	]}

	"two auto tracks keep the equal grid fallback and its report": {suite: "android", steps: [
		{call: "android.render", args: ["<div><p>a</p><p>b</p></div>", "div { display: grid; grid-template-columns: auto auto }"]},
		{pick: ["items.0.type", "items.0.column_count", "items.0.items.0.width.type", "items.0.items.1.width.type", "whats"], expect: ["grid", 2, "match_parent", "match_parent", ["grid-template-columns with tracks of unequal size"]]},
	]}

	"a figure leaves the label the space beside an intrinsic trailing column": {suite: "android", steps: [
		{call: "android.render", args: ["<dl><dt>Twenty-eight day training load</dt><dd>18</dd></dl>", "dl { display: grid; grid-template-columns: 1fr auto; gap: 4px 16px } dd { margin: 0; text-align: right }", {width: 360}]},
		{pick: ["items.0.items.0.items.0.width.type", "items.0.items.0.items.0.margins.right", "items.0.items.0.items.1.width.type", "items.0.items.0.items.1.text", "whats"], expect: ["match_parent", 16, "wrap_content", "18", []], why: "only the label stretches; the two digits occupy their own width instead of half the row"},
	]}

	"what is hidden, closed or inert is not drawn": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<p>shown</p><p hidden>a</p><p style="display:none">b</p><p class="gone">c</p><p style="visibility:hidden">d</p>
			<template><p>t</p></template><script>x</script><style>p{}</style>
			<dialog><p>dlg</p></dialog><dialog open><p>open dlg</p></dialog>
			<div popover><p>pop</p></div><div popover data-popover-open><p>pop open</p></div>
			<input type="hidden" name="h" value="1">
			<details><summary>sum</summary><p>inner</p></details>
			<details open><summary>sum2</summary><p>inner2</p></details>
			"""#, ".gone { display: none }"]},
		{keep: "page"},
		{get: "root"},
		{call: "android.texts", args: ["$"]},
		{value: "$", expect: ["shown", "open dlg", "pop open", "▸ sum", "▾ sum2", "inner2"], why: "hidden, display:none by cascade, visibility:hidden, template, script, style, closed dialog and popover, a closed details' body: none drawn; a hidden input has no variable"},
		{use: "page"},
		{get: "vars", expect: {}},
	]}

	"specificity, order, !important and the style attribute decide the colour": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<p class="a">1</p><p class="a" id="x">2</p><p class="a b">3</p><p class="a" style="color:#666666">4</p><p class="a b" style="color:#777777 !important">5</p><p>6</p>
			"""#, #"""
			p { color: #111111; }
			p.a { color: #222222; }
			#x { color: #333333; }
			p.b { color: #444444 !important; }
			.b { color: #555555; }
			"""#]},
		{get: "items"},
		{map: {get: "text_color"}},
		{value: "$", expect: ["#FF222222", "#FF333333", "#FF444444", "#FF666666", "#FF777777", "#FF111111"]},
	]}

	"layers rank by first appearance and unlayered rules beat any layer": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>a</p><p class="u">b</p>"#, #"""
			@layer base, theme;
			@layer theme { p { color: #0000ff; } }
			@layer base { p { color: #ff0000; font-size: 20px; } }
			p.u { font-size: 30px; }
			"""#]},
		{get: "items"},
		{pick: ["0.text_color", "0.font_size", "1.font_size"], expect: ["#FF0000FF", 20, 30]},
		{call: "android.render", args: [#"<p>a</p>"#, #"""
			@layer theme { p { color: #0000ff; } }
			@layer base { p { color: #ff0000; } }
			"""#]},
		{get: "items.0.text_color", expect: "#FFFF0000", why: "the layer met last wins when no order was declared"},
	]}

	"media queries read the width and the scheme; supports applies": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>a</p>"#, #"""
			@media (min-width: 500px) { p { background: #00ff00; } }
			@media (max-width: 500px) { p { border: 1px solid #000000; } }
			@media (prefers-color-scheme: dark) { p { color: #abcdef; } }
			@media (prefers-reduced-motion: reduce) { p { color: #123456; } }
			@media (400px <= width <= 450px) and (hover: none) { p { margin-top: 7px; } }
			@supports (display: grid) { p { margin-bottom: 3px; } }
			"""#, {}]},
		{get: "items.0"},
		{value: "$", holds: {border: {stroke: {color: "#FF000000", width: 1}}, margins: {top: 7, bottom: 3}}},
		{pick: ["background", "text_color"], expect: [null, "#FF000000"], why: "min-width 500 is false at 411; the scheme is light; reduced motion is not asked for"},
		{call: "android.render", args: [#"<p>a</p>"#, "@media (min-width: 500px) { p { background: #00ff00; } } @media (prefers-color-scheme: dark) { p { color: #abcdef; } }", {width: 600, scheme: "dark"}]},
		{get: "items.0"},
		{value: "$", holds: {background: [{type: "solid", color: "#FF00FF00"}], text_color: "#FFABCDEF"}},
	]}

	"custom properties inherit, take a fallback, and an unknown one drops the declaration": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="card"><p class="inner">hi</p></div><p class="x">x</p>"#, #"""
			:root { --brand: #112233; --pad: 4px; }
			.card { --pad: 12px; padding: var(--pad); color: var(--brand); border-radius: var(--r, 6px); }
			.card .inner { padding: calc(var(--pad) * 2); margin-top: var(--missing, 3px); }
			.x { padding: var(--nope); margin: 5px; }
			"""#]},
		{keep: "page"},
		{get: "items.0"},
		{value: "$", holds: {paddings: {top: 12, left: 12}, border: {corner_radius: 6}, items: [{text: "hi", text_color: "#FF112233", paddings: {top: 24}, margins: {top: 3}}]}},
		{use: "page"},
		{get: "items.1"},
		{value: "$", holds: {margins: {top: 5}}},
		{pick: ["paddings"], expect: [null], why: "padding: var(--nope) is invalid at computed-value time, so it is unset"},
	]}

	"nesting, :is, :where and the source order among equal specificities": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="a"><p class="b">b</p><p class="c">c</p></div><p class="z">z</p>"#, #"""
			.a { color: #111111; & .b { color: #222222; } .c { color: #333333; } &:hover { color: #999999; } @media (min-width: 300px) { background: #010203; } }
			p.z:where(.z) { color: #aaaaaa; }
			p:where(.z) { color: #bbbbbb; }
			"""#]},
		{keep: "page"},
		{get: "items.0"},
		{value: "$", holds: {background: [{color: "#FF010203"}], items: [{text_color: "#FF222222"}, {text_color: "#FF333333"}]}},
		{use: "page"},
		{get: "items.1.text_color", expect: "#FFAAAAAA", why: "p.z:where(.z) weighs (0,1,1), p:where(.z) (0,0,1)"},
	]}

	"colours of every form the apps write come out as #AARRGGBB": {suite: "android", steps: [
		{call: "android.colour", args: ["#fff"], expect: "#FFFFFFFF"},
		{call: "android.colour", args: ["#11223344"], expect: "#44112233"},
		{call: "android.colour", args: ["rgb(0 0 0 / 50%)"], expect: "#80000000"},
		{call: "android.colour", args: ["rgba(255, 0, 0, .5)"], expect: "#80FF0000"},
		{call: "android.colour", args: ["hsl(120 100% 50%)"], expect: "#FF00FF00"},
		{call: "android.colour", args: ["hsl(220 3% 15% / 3%)"], expect: "#08252627"},
		{call: "android.colour", args: ["oklch(1 0 0)"], expect: "#FFFFFFFF"},
		{call: "android.colour", args: ["oklch(0 0 0)"], expect: "#FF000000"},
		{call: "android.colour", args: ["oklch(0.628 0.2577 29.23)"], expect: "#FFFF0000", why: "sRGB red in oklch"},
		{call: "android.colour", args: ["oklch(0.452 0.313 264.05)"], expect: "#FF0000FF", why: "sRGB blue in oklch"},
		{call: "android.colour", args: ["oklab(0.5 0 0)"], expect: "#FF636363"},
		{call: "android.colour", args: ["color-mix(in srgb, #ff0000 50%, #0000ff)"], expect: "#FF800080"},
		{call: "android.colour", args: ["color-mix(in oklab, white, black)"], expect: "#FF636363"},
		{call: "android.colour", args: ["color-mix(in srgb, #ff0000 25%, transparent)"], expect: "#40FF0000", why: "percentages short of 100 scale the alpha"},
		{call: "android.colour", args: ["transparent"], expect: "#00000000"},
		{call: "android.colour", args: ["red"], expect: "#FFFF0000"},
		{call: "android.colour", args: ["currentColor"], expect: "#FF336699"},
		{call: "android.colour", args: ["light-dark(#ffffff, #000000)", false], expect: "#FFFFFFFF"},
		{call: "android.colour", args: ["light-dark(#ffffff, #000000)", true], expect: "#FF000000"},
		{call: "android.colour", args: ["no-such-colour"], expect: null},
	]}

	"lengths in dp: rem, calc, min, max, clamp, viewport and percentage": {suite: "android", steps: [
		{call: "android.dp", args: ["1rem"], expect: 16},
		{call: "android.dp", args: ["-0.5rem"], expect: -8},
		{call: "android.dp", args: ["calc(1rem + 8px)"], expect: 24},
		{call: "android.dp", args: ["calc(100% - 2rem)"], expect: 168, why: "the basis is 200"},
		{call: "android.dp", args: ["calc(2 * 3px)"], expect: 6},
		{call: "android.dp", args: ["calc(10px / 4)"], expect: 2.5},
		{call: "android.dp", args: ["clamp(1rem, 2rem, 3rem)"], expect: 32},
		{call: "android.dp", args: ["clamp(1rem, 0px, 3rem)"], expect: 16},
		{call: "android.dp", args: ["min(10px, 2rem)"], expect: 10},
		{call: "android.dp", args: ["max(10px, 2rem)"], expect: 32},
		{call: "android.dp", args: ["12pt"], expect: 16},
		{call: "android.dp", args: ["0"], expect: 0},
		{call: "android.dp", args: ["5"], expect: null, why: "a bare number is no length"},
		{call: "android.dp", args: ["calc(1px + 2)"], expect: null},
		{call: "android.dp", args: ["100vw"], expect: 411},
		{call: "android.dp", args: ["10vh"], expect: null, why: "the card knows no viewport height"},
	]}

	"inline runs become one text with ranges where the style differs; whitespace collapses as HTML's": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>Hello <b>big</b>   <i>world</i> and <a href="/x">link</a>!</p>"#, "b { font-size: 20px } a { color: #0000ff; text-decoration: none }"]},
		{get: "items.0"},
		{keep: "text"},
		{value: "$", holds: {type: "text", text: "Hello big world and link!"}},
		{pick: ["ranges.0.start", "ranges.0.end", "ranges.0.font_size", "ranges.0.font_weight", "ranges.1.start", "ranges.1.end", "ranges.1.text_color", "ranges.length"], expect: [6, 9, 20, "bold", 20, 24, "#FF0000FF", 2], why: "the <i> differs in nothing Android draws, so it has no range of its own"},
		{use: "text"},
		{get: "ranges.1.actions.0.url", matches: "^pronto://tap/e[0-9]+$", why: "a link among words is a range that taps"},
	]}

	"line breaks, text-transform and surrounding whitespace": {suite: "android", steps: [
		{call: "android.render", args: ["<h4 style=\"text-transform: uppercase\">  a   b <br> c  </h4>", ""]},
		{get: "items.0.text", expect: "A B\nC"},
		{call: "android.render", args: ["<pre>x  y\nz</pre>", ""]},
		{get: "items.0", holds: {text: "x  y\nz", font_family: "monospace"}, why: "a pre keeps its spaces and lines"},
	]}

	"form fields become input views with a variable holding the current value": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<label for="n">Name</label><input id="n" type="text" value="Ana" placeholder="Your name" maxlength="20">
			<input type="email"><input type="password" value="s3"><input type="number"><input type="tel"><input type="url" inputmode="url">
			<textarea rows="4">line</textarea><select><option value="a">A</option><option value="b" selected>B</option></select>
			"""#, ""]},
		{keep: "page"},
		{get: "card.variables"},
		{map: {get: "value"}},
		{value: "$", expect: ["Ana", "", "s3", "", "", "", "line", "b"]},
		{use: "page"},
		{get: "root"},
		{call: "android.findAll", args: ["$", {type: "input"}]},
		{map: {get: "keyboard_type"}},
		{value: "$", expect: ["single_line_text", "email", "password", "number", "phone", "uri", "multi_line_text"]},
		{use: "page"},
		{get: "root"},
		{call: "android.find", args: ["$", {type: "input", hint_text: "Your name"}]},
		{value: "$", holds: {max_length: 20, accessibility: {description: "Name", type: "edit_text"}}},
		{get: "text_variable", matches: "^v_e[0-9]+$"},
		{use: "page"},
		{get: "root"},
		{call: "android.find", args: ["$", {type: "select"}]},
		{value: "$", holds: {options: [{value: "a", text: "A"}, {value: "b", text: "B"}]}},
		{get: "value_variable", matches: "^v_e[0-9]+$"},
	]}

	"a field's variable is named v_ and the id of its view, and every variable is a field's": {suite: "android", steps: [
		{call: "android.render", args: [#"<input name="a" value="1"><select><option>x</option></select><textarea>t</textarea>"#, ""]},
		{call: "android.variablesNamedByIds", args: ["$"], expect: true},
	]}

	"taps: buttons, links, routes, handlers; none when disabled; long press for a context menu": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<button>Go</button><button disabled>No</button><p><a href="/x">Link</a></p><p><a>Plain</a></p><div data-route="/y">Route</div>
			<div data-on-click="x" data-on-contextmenu="menu">Press</div><p>idle</p><button type="submit" aria-disabled="true">Off</button>
			"""#, ""]},
		{get: "root"},
		{call: "android.taps", args: ["$"]},
		{value: "$", expect: [
			{text: "Go", tap: true, long: false}, {text: "No", tap: false, long: false}, {text: "Link", tap: true, long: false}, {text: "Plain", tap: false, long: false},
			{text: "Route", tap: true, long: false}, {text: "Press", tap: true, long: true}, {text: "idle", tap: false, long: false}, {text: "Off", tap: false, long: false},
		]},
	]}

	"checkboxes and radios draw as marks that tap and say whether they are checked": {suite: "android", steps: [
		{call: "android.render", args: [#"<label><input type="checkbox" checked> Remember</label><input type="radio"><input type="checkbox" disabled>"#, ""]},
		{get: "root"},
		{call: "android.findAll", args: ["$", {accessibility: {type: "checkbox"}}]},
		{map: {get: "accessibility.is_checked"}},
		{value: "$", expect: [true, false]},
		{call: "android.render", args: [#"<input type="radio" checked><input type="checkbox">"#, ""]},
		{get: "items.0"},
		{value: "$", holds: {accessibility: {type: "radio", is_checked: true}, border: {corner_radius: 10}}},
		{get: "actions.0.url", matches: "^pronto://tap/e[0-9]+$"},
		{call: "android.render", args: [#"<input type="radio" checked>"#, "input { padding: 8px }"]},
		{get: "items.0"},
		{get: "paddings", matches: "^undefined$", why: "an app's padding for its text fields leaves the mark its room"},
	]}

	"ids are stable across compiles and name the element": {suite: "android", steps: [
		{call: "android.twice", args: [#"<div><p>t</p><input name="q"></div><button>b</button>"#, ""]},
		{value: "$", holds: {kept: true, newOne: 1, sameInput: true, unknown: null, elementTag: "BUTTON"}},
		{keep: "ids"},
		{get: "count", expect: 5, why: "body, div, p, input and button"},
		{use: "ids"},
		{get: "inputId", matches: "^e[0-9]+$"},
		{call: "android.repeats", args: [#"<div class="x"><p>t</p><input name="q" value="v"></div>"#, ".x { padding: 4px }"], expect: true, why: "the same page is the same card"},
	]}

	"window capture can claim a nested link before the target and stop a later tap": {suite: "android", steps: [
		{call: "android.linkTaps", args: [], expect: ["/next", true, "document", "span", false, "document"]},
	]}

	"a form's submit goes from the window down to the form and back up, so a page may stop it there, and none whose signal aborted": {suite: "android", steps: [
		{call: "android.formSubmit", args: [], expect: {seen: ["window, down", "main, down", "form, down", "form", "main", "window"], goes: false}},
		{call: "android.formSubmit", args: [{stopped: true}], expect: {seen: ["window, down", "main, down"], goes: false}},
		{call: "android.formSubmit", args: [{left: true}], expect: {seen: ["window, down", "form, down", "form", "window"], goes: true}},
		{call: "android.formSubmit", args: [{bubbles: false}], expect: {seen: ["window, down", "main, down", "form, down", "form"], goes: false}},
	]}

	"a page that listens through document.defaultView listens on the window, whose own listeners still hear every event": {suite: "android", steps: [
		{call: "android.viewClicks", args: [], expect: ["view, down", "window"]},
	]}

	"a listener that throws keeps the event from no other, and an event stopped once is heard when it is sent again": {suite: "android", steps: [
		{call: "android.sentTwice", args: [], expect: {seen: ["link", "link", "main"], later: ["first"]}},
	]}

	"a field's pattern holds its whole value; one the engine refuses with the v flag is read with u, and one no flag takes is ignored": {suite: "android", steps: [
		{call: "android.fits", args: ["[^@ ]+@[^@ ]+", ["a@b", "a b@c", "a@b "]], expect: [true, false, false]},
		{call: "android.fits", args: ["[^@ ]+@[^@ ]+", ["a@b", "a b@c", "a@b "], {engine: true}], expect: [true, false, false]},
		{call: "android.fits", args: ["(", ["a"]], expect: null, why: "a browser sends such a form"},
	]}

	"a selector compiled once answers as linkedom does, also after the page changed": {suite: "android", steps: [
		{call: "android.selectors", args: [
			#"<div id="a" class="on"><p>1</p><p class="x" lang="pt">2</p><section><p>3</p></section></div><div id="b"><p>4</p><i></i></div>"#,
			[".on p", "#b > p", "p + p", "p:nth-child(2)", "div:has(> section)", ":is(.x, i):not(.on *)", "[lang|=pt]", "P", ":scope", "i:empty"],
			{"#a": "", "#b": "on"},
		]},
		{pick: ["same", "before", "after"], expect: [true, [3, 1, 1, 1, 1, 1, 1, 4, 11, 1], [1, 1, 1, 1, 1, 1, 1, 4, 11, 1]], why: "an answer kept from before the change would be wrong after it"},
	]}

	"a list in order is passed over once, any other is sorted as the engine sorts it": {suite: "android", steps: [
		{call: "android.sorted", args: [[[1, "a"], [2, "b"], [2, "c"], [5, "d"], [9, "e"]]], expect: {rows: [[1, "a"], [2, "b"], [2, "c"], [5, "d"], [9, "e"]], itself: true, asked: 4}},
		{call: "android.sorted", args: [[[1, "a"], [2, "b"], [9, "c"], [2, "d"]]]},
		{pick: ["rows", "itself"], expect: [[[1, "a"], [2, "b"], [2, "d"], [9, "c"]], true], why: "only the last row is out of place, and equal rows keep their order"},
		{call: "android.sorted", args: [[[1, "a"], null, [0, "b"]]]},
		{get: "rows", expect: [[0, "b"], [1, "a"], null], why: "an undefined goes last, and the comparator never sees it"},
		{call: "android.sorted", args: [[[1, "a"], [2, "b"]], true], throws: "read only|read-only", why: "a frozen list is refused as in a browser, in order or not"},
		{call: "android.sorted", args: [[]], expect: {rows: [], itself: true, asked: 0}},
	]}

	"equal grid tracks share the row even on a short last line": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="g"><div>1</div><div>2</div><div>3</div><div>4</div><div>5</div></div>"#, ".g { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px }"]},
		{get: "items.0"},
		{value: "$", holds: {type: "container", orientation: "vertical", item_spacing: 10}},
		{pick: ["items.length", "items.0.orientation", "items.0.items.0.margins", "items.0.items.1.margins", "items.0.items.0.width.weight", "items.0.items.1.width.weight", "items.2.items.0.width.weight", "items.2.items.1.width.weight"], expect: [3, "horizontal", {right: 10}, null, 192.5, 192.5, 192.5, 192.5]},
		{call: "android.render", args: [#"<div><button>1</button><button>2</button><button>3</button><button style="grid-column: 1 / -1">next</button></div>"#, "div { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px }"]},
		{pick: ["items.0.items.0.items.length", "items.0.items.0.items.2.width.weight", "items.0.items.1.items.length", "items.0.items.1.items.0.width.weight"], expect: [3, 125, 1, 395]},
	]}

	"repeat(auto-fit, minmax(x, 1fr)) is as many columns as the width holds": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="g"><p>1</p><p>2</p><p>3</p><p>4</p></div>"#, ".g { display: grid; grid-template-columns: repeat(auto-fit, minmax(120px, 1fr)); gap: 16px }", {width: 411}]},
		{pick: ["items.0.items.length", "items.0.items.0.items.length", "items.0.items.0.items.0.width.weight"], expect: [2, 3, 121], why: "395 dp holds three tracks of 121 with two 16 dp gaps"},
		{call: "android.render", args: [#"<div class="g"><p>1</p><p>2</p></div>"#, ".g { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 14rem), 1fr)); gap: 1rem }", {width: 300}]},
		{get: "items.0.type", expect: "container", why: "14rem = 224 and 300 holds one column: a vertical container, not a grid"},
	]}

	"a grid of fixed and flexible tracks is rows of weighted and fixed cells": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="g"><p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>"#, ".g { display: grid; grid-template-columns: 1fr 2fr; gap: 10px 6px } .g p { margin: 0 }"]},
		{keep: "page"},
		{get: "items.0"},
		{value: "$", holds: {type: "container", orientation: "vertical", item_spacing: 10}},
		{pick: ["items.length", "items.0.items.0.width", "items.0.items.0.margins", "items.0.items.1.width", "items.0.items.1.margins", "items.2.items.0.width", "items.2.items.1.width"], expect: [3, {type: "match_parent", weight: 129.67}, {right: 6}, {type: "match_parent", weight: 259.33}, null, {type: "match_parent", weight: 129.67}, {type: "match_parent", weight: 259.33}], why: "five cells in two columns: three rows; a weight is the track's width in dp, (395 - 6) / 3 a fraction; the last row's empty track keeps its share"},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
		{call: "android.render", args: [#"<div class="g"><p>a</p><p>b</p></div>"#, ".g { display: grid; grid-template-columns: 120px 1fr }"]},
		{pick: ["items.0.items.0.items.0.width", "items.0.items.0.items.1.width"], expect: [{type: "fixed", value: 120}, {type: "match_parent", weight: 275}]},
		{call: "android.render", args: [#"<div class="g"><p>a</p><p>b</p><p>c</p></div>"#, ".g { display: grid; grid-template-columns: repeat(2, 1fr) 5rem }"]},
		{pick: ["items.0.items.0.items.length", "items.0.items.0.items.0.width", "items.0.items.0.items.2.width"], expect: [3, {type: "match_parent", weight: 157.5}, {type: "fixed", value: 80}]},
		{call: "android.render", args: [#"<div class="g"><p>a</p><p>b</p></div>"#, ".g { display: grid; grid-template-columns: auto 1fr }"]},
		{call: "android.reported", args: ["$"], expect: ["grid-template-columns with tracks of unequal size | div.g"], why: "auto has no peer: still reported"},
	]}

	"in a grid of unequal tracks a cell spanning tracks counts the gaps it spans; a bordered cell stays in its row; display: contents is reported": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="g"><p style="grid-column: span 2">a</p><p>b</p></div>"#, ".g { display: grid; grid-template-columns: 1fr 2fr 1fr; gap: 10px } .g p { margin: 0 }"]},
		{pick: ["items.0.items.length", "items.0.items.0.items.0.width", "items.0.items.0.items.0.margins", "items.0.items.0.items.1.width"], expect: [1, {type: "match_parent", weight: 291.25}, {right: 10}, {type: "match_parent", weight: 93.75}], why: "(395 - 20) / 4 = 93.75 a fr: the spanning cell is three of them and the gap it spans, so the edges meet the single cells' below"},
		{call: "android.render", args: [#"<div class="g"><p class="b">1</p><p class="b">2</p></div>"#, ".g { display: grid; grid-template-columns: 1fr 2fr } .g p { margin: 0 } .b { border: 2px solid; border-color: #ffffff #404040 #404040 #ffffff; padding: 2px; background: #c0c0c0 }"]},
		{pick: ["items.0.items.length", "items.0.items.0.items.length", "items.0.items.0.items.0.orientation", "items.0.items.0.items.0.width", "items.0.items.0.items.1.width"], expect: [1, 2, "overlap", {type: "match_parent", weight: 131.67}, {type: "match_parent", weight: 263.33}], why: "the bevel's wrapper is the cell, sized as one, and no view is left over"},
		{call: "android.render", args: [#"<div class="g"><div style="display:contents"><p>a</p><p>b</p></div><p>c</p></div>"#, ".g { display: grid; grid-template-columns: 1fr 2fr }"]},
		{keep: "page"},
		{get: "items.0.items.length", expect: 2},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["display: contents inside a weighted grid | div"]},
	]}

	"on a fullscreen page, position: fixed with every inset is a layer over the screen; one edge pinned is pinned; one with no place is reported": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>page</p><div class="m"><p>modal</p></div>"#, ".m { position: fixed; inset: 0; background: #000000 }", {fullscreen: true}]},
		{keep: "page"},
		{pick: ["root.orientation", "root.items.length", "root.items.0.id", "root.items.0.items.0.items.0.text", "root.items.1.width", "root.items.1.height", "root.items.1.margins", "root.items.1.items.0.text"], expect: ["overlap", 2, "page", "page", {type: "match_parent"}, {type: "match_parent"}, null, "modal"]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
		{call: "android.render", args: [#"<p>page</p><nav class="b">bar</nav><aside class="c">x</aside>"#, ".b { position: fixed; left: 0; right: 0; bottom: 0; height: 48px } .c { position: fixed; top: 8px; right: 12px }", {fullscreen: true}]},
		{keep: "page"},
		{pick: ["root.items.length", "root.items.1.width", "root.items.1.alignment_vertical", "root.items.1.height", "root.items.2.alignment_horizontal", "root.items.2.alignment_vertical", "root.items.2.margins", "root.items.2.width"], expect: [3, {type: "match_parent"}, "bottom", {type: "fixed", value: 48}, "right", "top", {right: 12, top: 8}, {type: "wrap_content"}]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
		{call: "android.render", args: [#"<p>page</p><p class="n">no inset</p>"#, ".n { position: fixed; top: 0 }", {fullscreen: true}]},
		{keep: "page"},
		{pick: ["root.orientation", "root.items.length"], expect: ["vertical", 1]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["position: fixed | p.n"], why: "no horizontal inset: where it would stand is unknown, so not drawn as a layer"},
	]}

	"a display: contents element has no box, so its position is nothing: what it holds stands in the flow": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>before</p><dialog class="s"><section>card</section></dialog><header><b>bar</b></header><p>after</p>"#, ".s { position: fixed; inset: auto 0 0 } .s:not([open]) { display: contents } header { display: contents; position: sticky; top: 0 }"]},
		{keep: "page"},
		{pick: ["card.pronto_layers", "card.pronto_sticky"], expect: [null, null]},
		{use: "page"},
		{get: "root"},
		{call: "android.texts", args: ["$"], expect: ["before", "card", "bar", "after"]},
	]}

	"an SVG background and a mask's shape are pictures drawn for their box, of an element and of a ::before or ::after": {suite: "android", steps: [
		{call: "android.pictures", args: [#"<header>a</header><i class="icon"></i>"#, ".icon { display: block; width: 24px; height: 20px; color: #112233; background: currentColor; mask: url(tick.svg) center / contain no-repeat } header { height: 52px; box-sizing: border-box; background: image-set(\"/logo.svg\" 1x) no-repeat 16px center / auto 26px, #000000 }", {width: 400, base: "https://app.invalid/shell/"}]},
		{value: "$", expect: [
			{w: "384", h: "52", x: "16", y: "50p", size: "0x26", src: "https://app.invalid/logo.svg"},
			{w: "24", h: "20", x: "50p", y: "50p", size: "contain", color: "#FF112233", src: "https://app.invalid/shell/tick.svg"},
		]},
		{call: "android.render", args: [#"<div><details><summary>Q</summary></details></div>"#, "summary { display: flex } summary::after { content: \"\"; margin-left: auto; width: 1em; height: 1em; background: #ff0000; mask: url(\"data:image/svg+xml,%3Csvg/%3E\") right top / 50% 8px }"]},
		{get: "items.0.items.0.items.0.items"},
		{map: {pick: ["type", "text", "width.value", "width.weight", "background.0.type"]}},
		{value: "$", expect: [["text", "Q", null, null, null], ["container", null, null, 1, null], ["container", null, 16, null, "image"]], why: "the automatic margin before the mark takes the free room"},
		{call: "android.render", args: [#"<p class="a">a</p><p class="b">b</p>"#, ".a { background: url(x.svg) } .b { background: url(x.png) center / contain; mask: linear-gradient(#000, #fff) }"]},
		{call: "android.reported", args: ["$"], expect: ["an SVG background of a box with no fixed size | p.a", "mask | p.b"]},
	]}

	"only DeviceLog writes to the device's log, so a release's holds what it lets through": {suite: "android", steps: [
		{call: "android.logsPastDeviceLog", args: [], expect: []},
		for line in [
			#"qjs.function("__native_log") { a -> Log.i("pronto", "${a[0]}: ${a[1]}"); null }"#,
			#"Log.w("pronto", "PRONTO STORE refused $ns/$k")"#,
			"import android.util.Log",
			"import android.util.Log as Trace",
			"import android.util.*",
			"android.util.Log.wtf(tag, text)",
			"println(e)",
			"e.printStackTrace()",
			"System.err.write(bytes)",
		] {call: "android.logsItself", args: [line], expect: [line]},
		{call: "android.logsItself", args: [#"DeviceLog.warn(driven, "it failed", e)"#], expect: []},
	]}
	"a bound hatch's flags are those of the person signed in, whose session omnishell keeps in localStorage": {suite: "android", steps: [
		{call: "android.flagsAskedAs", args: [[{sub: "u-1"}]], expect: {door: ["u-1"], got: ["u-1"]}},
		{call: "android.flagsAskedAs", args: [[{sub: "g-1", guest: true}]], expect: {door: ["a guest"], got: ["a guest"]}},
		{call: "android.flagsAskedAs", args: [[{sub: "g-2", acr: "0"}]], expect: {door: ["a guest"], got: ["a guest"]}, why: "a guest is marked by either claim"},
		{call: "android.flagsAskedAs", args: [[{sub: "u-2", acr: "1"}]], expect: {door: ["u-2"], got: ["u-2"]}},
		{call: "android.flagsAskedAs", args: [["not json"]], expect: {door: [], got: ["SyntaxError"]}, why: "a session that cannot be read is a fault, never a guest's"},
		{call: "android.flagsAskedAs", args: [[{sub: "u-1"}, {sub: "u-1"}, null, {sub: "u-2"}]], expect: {door: ["u-1", "a guest", "u-2"], got: ["u-1", "u-1", "a guest", "u-2"]}, why: "asked once for each: the same person, signed out, then another"},
		{call: "android.flagsAskedAs", args: [[{sub: "u-1"}, {sub: "u-2"}], true], expect: {door: ["u-1", "u-2"], got: ["u-2", "u-2"]}, why: "an answer that comes after the person changed is not used"},
		{call: "android.flagsAskedAs", args: [[{sub: "u-1"}, "not json"], true], expect: {door: ["u-1"], got: ["SyntaxError", "SyntaxError"]}},
	]}
	"the session a page holds is a guest's by either claim that marks one": {suite: "android", steps: [
		{call: "android.sessionOf", args: [{sub: "g-1", guest: true}], expect: {id: "g-1", guest: true}},
		{call: "android.sessionOf", args: [{sub: "g-2", acr: "0"}], expect: {id: "g-2", guest: true}},
		{call: "android.sessionOf", args: [{sub: "u-1", acr: "1"}], expect: {id: "u-1", guest: false}},
		{call: "android.sessionOf", args: [{sub: "u-2"}], expect: {id: "u-2", guest: false}},
		{call: "android.sessionOf", args: [null], expect: null},
	]}
	"launch@android runs on the device named, or on the only one there is, and refuses to choose": {suite: "android", steps: [
		{call: "android.device", args: [["emulator-5554 device"]], expect: "ok"},
		{call: "android.device", args: [["0A1B device", "emulator-5554 device"], "emulator-5554"], expect: "ok"},
		{call: "android.device", args: [["0A1B unauthorized", "emulator-5554 device"]], expect: "ok", why: "one that is not ready cannot be meant"},
		{call: "android.device", args: [["0A1B device", "emulator-5554 device"]], expect: "launch@android: several devices are connected. Name one: ANDROID_SERIAL=<serial> ./saytw launch@android\nConnected: 0A1B emulator-5554"},
		{call: "android.device", args: [["emulator-5554 device"], "emulator-555"], expect: "launch@android: ANDROID_SERIAL is emulator-555, which is not a connected device that is ready.\nConnected: emulator-5554"},
		{call: "android.device", args: [null], expect: "adb: no server", why: "adb that fails is its own error, never an empty list"},
		{call: "android.device", args: [[]], expect: "launch@android: no device is connected. Start an emulator or connect a phone."},
	]}

	"the colour behind the system bars is the page's own": {suite: "android", steps: [
		{call: "android.canvases", args: [["body { background: #fafafa }", "html { background: linear-gradient(red, blue), #102030 } body { background: #ffffff }", ""]]},
		{value: "$", expect: ["#FFFAFAFA", "#FF102030", "#FFFFFFFF"]},
		{call: "android.canvases", args: [[":root { color-scheme: light dark }"], "dark"]},
		{value: "$", expect: ["#FF121212"]},
	]}

	"a grid's only item is placed down its box as well as across, and several start at its top": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="a"><i></i></div><div class="b"><i></i><i></i></div><div class="c"><i></i><i></i></div><div class="d"><i></i></div>"#, "div { display: grid; height: 48px } i { display: block; width: 24px; height: 24px; background: #ff0000 } .a, .b { place-items: center } .c { place-content: center } .d { align-items: end }"]},
		{get: "items"},
		{map: {get: "content_alignment_vertical"}},
		{value: "$", expect: ["center", null, "center", "bottom"]},
	]}

	"a sticky element is drawn in its place, and the host is told how near the window's edge it may come": {suite: "android", steps: [
		{call: "android.render", args: [#"<header>a</header><p class="foot">b</p><p class="none">c</p>"#, "header { position: sticky; top: 1em } .foot { position: sticky; inset-block-end: 12px } .none { position: sticky } body::before { content: \"\"; display: block; height: 52px; background: #000000; position: sticky; inset-block-start: 0 }"]},
		{keep: "page"},
		{pick: ["items.length", "items.1.text", "items.2.text"], expect: [4, "a", "b"]},
		{use: "page"},
		{get: "card.pronto_sticky"},
		{map: {pick: ["top", "bottom"]}},
		{value: "$", expect: [[16, null], [null, 12], [0, null]]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["position: sticky | p.none"], why: "with no edge to keep to it does not stick"},
		{call: "android.render", args: ["<header>a</header>", "header { position: sticky; top: 0 }", {fullscreen: true}]},
		{pick: ["card.pronto_sticky"], expect: [null], why: "a page that is the screen does not scroll"},
	]}

	"on a page that scrolls the fixed elements are a card of their own, by z-index, without the ones put away": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>page</p><dialog class="sheet" role="group"><p>filters</p></dialog><div class="scrim"></div><div class="clear"></div><div class="off">off</div>"#, _sheet]},
		{keep: "page"},
		{pick: ["root.orientation", "root.items.length", "items.length", "items.0.text"], expect: ["vertical", 1, 1, "page"], why: "nothing of a layer is left in the page's flow"},
		{use: "page"},
		{get: "card.pronto_layers.states.0.div"},
		{pick: ["orientation", "items.length", "items.0.height", "items.0.actions.length", "items.1.actions.length", "items.1.items.0.type", "items.1.alignment_vertical", "items.1.width", "items.1.height.max_size.value", "items.1.items.0.items.0.items.0.text"], expect: ["overlap", 2, {type: "match_parent"}, 1, 1, "gallery", "bottom", {type: "match_parent"}, 300, "filters"], why: "the scrim comes later in the page and lies under the sheet; it takes a tap; the sheet scrolls what is higher than it"},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
		{call: "android.render", args: [#"<p>page</p><dialog><p>shut</p></dialog>"#, ""]},
		{pick: ["items.length", "card.pronto_layers"], expect: [1, null], why: "a dialog the page does not show itself is hidden until it is open"},
	]}

	"a fixed element inside a fixed one lies over it": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>page</p><div class="m"><div class="n">in</div></div>"#, ".m { position: fixed; inset: 0; background: #000000 } .n { position: fixed; top: 0; left: 0 }", {fullscreen: true}]},
		{pick: ["root.items.length", "root.items.1.background.0.color", "root.items.1.items.length", "root.items.2.text"], expect: [3, "#FF000000", 0, "in"], why: "the outer layer is placed before its children's, so its backdrop is under the inner one"},
	]}

	"a fixed element whose conversion fails leaves no hole among the layers": {suite: "android", steps: [
		{call: "android.layersAfterFault", args: [#"<p>page</p><div class="boom">x</div><div class="ok">y</div>"#, ".boom, .ok { position: fixed; inset: 0 }"], expect: {count: 2, holes: 0, whats: ["compile error: boom"]}, why: "the page and the second layer; the failed one's slot is given up and the fault is reported"},
	]}

	"a stylesheet's leading @imports are inlined where they stood, by file, inside the shell directory": {suite: "android", steps: [
		{call: "android.inlined", args: ["screens/a.css", {
			"screens/a.css": "@charset \"utf-8\";\n@layer base;\n/* @import \"commented.css\"; */\n@import url(\"shared/strip.css\");\n@import 'b.css';\n.a { color: red }\n@import 'late.css';\n.b::after { content: \"@import 'late.css';\" }\n",
			"screens/shared/strip.css": ".strip { color: blue }\n@import \"../deep.css\";",
			"screens/b.css": ".b { color: green }",
			"screens/late.css": "LATE",
			"screens/deep.css": ".deep { color: pink }",
			"commented.css": "SHOULD NOT APPEAR",
		}], expect: "@charset \"utf-8\";\n@layer base;\n/* @import \"commented.css\"; */\n.strip { color: blue }\n@import \"../deep.css\";\n.b { color: green }\n.a { color: red }\n@import 'late.css';\n.b::after { content: \"@import 'late.css';\" }\n", why: "each leading import sits where it was, relative to the importing file, after @charset, @layer and comments; one after a rule is invalid CSS, and so is one in a string: left. An import inside an imported sheet follows the imported sheet's own leading run: here after a rule, so left"},
		{call: "android.inlined", args: ["x.css", {"x.css": "@import \"y.css\"; .x{}", "y.css": "@import \"x.css\"; .y{}"}], expect: "@import \"x.css\"; .y{} .x{}", why: "a cycle is cut at the sheet being inlined: that import stays, and is reported"},
		{call: "android.inlined", args: ["u.css", {"u.css": "@IMPORT \"b.css\";.u{}", "b.css": ".b{}"}], expect: ".b{}.u{}", why: "at-rule names are not case sensitive"},
		{call: "android.inlined", args: ["n.css", {"n.css": "@import \"y.css\";.n{}", "y.css": "@import \"z.css\";.y{}", "z.css": ".z{}"}], expect: ".z{}.y{}.n{}", why: "an imported sheet's own leading imports are inlined too"},
		{call: "android.inlined", args: ["screens/p.css", {"screens/p.css": "@import url(\"shared/s.css\");.p{}", "shared/s.css": ".s{}"}], expect: ".s{}.p{}", why: "a screen's sheet is injected as a style on the web, so its relative import is also tried from the shell directory"},
		{call: "android.inlined", args: ["s/x.css", {"s/x.css": "@import \"../../../out.css\"; @import \"/etc/p.css\"; @import url(https://e.com/a.css); @import \"gone.css\"; @import \"/shell/s/z.css\"; @import \"y.css\" screen; @import \"s/z.css\";", "s/z.css": ".z{}", "out.css": "OUT"}], expect: "@import \"../../../out.css\"; @import \"/etc/p.css\"; @import url(https://e.com/a.css); @import \"gone.css\"; .z{} @import \"y.css\" screen; @import \"s/z.css\";", why: "outside the shell directory, another origin, a missing file: left, so reported; /shell/ is the root; one with a condition ends the run"},
		{call: "android.render", args: ["<p>a</p>", "@import url(\"shared/strip.css\"); p { color: red }"]},
		{call: "android.reported", args: ["$"], expect: ["@import | url(\"shared/strip.css\")"], why: "one that was not inlined is still reported"},
	]}

	"a single-column grid is a vertical container spaced by the row gap; justify-self places a child": {suite: "android", steps: [
		{call: "android.render", args: [#"<form class="f"><label>Name <input></label><button>Go</button></form>"#, ".f { display: grid; gap: 12px } .f label { display: grid; gap: 4px } .f button { justify-self: start; min-height: 2.75rem }"]},
		{get: "items.0"},
		{value: "$", holds: {type: "container", orientation: "vertical", item_spacing: 12, items: [{orientation: "vertical", item_spacing: 4}, {type: "text", text: "Go", alignment_horizontal: "left", width: {type: "wrap_content"}, height: {type: "wrap_content", min_size: {value: 44}}}]}, why: "min-height 2.75rem is the button's border box, padding and border in it, as a browser's default is"},
	]}

	"flex rows and columns: direction, gap, justify, align, grow, wrap": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<div class="r"><span>a</span><span>b</span></div>
			<div class="c"><p>x</p><p class="f">y</p></div>
			<div class="g"><p>1</p><p class="grow">2</p></div>
			<div class="w"><i>1</i><i>2</i></div>
			"""#, #"""
			.r { display: flex; gap: 8px; justify-content: center; align-items: center }
			.c { display: flex; flex-direction: column; gap: 4px } .c .f { flex: 1 }
			.g { display: flex } .g .grow { flex-grow: 2 }
			.w { display: flex; flex-wrap: wrap; gap: 8px 4px }
			"""#]},
		{keep: "page"},
		{get: "items.0"},
		{value: "$", holds: {orientation: "horizontal", item_spacing: 8, content_alignment_horizontal: "center", items: [{alignment_vertical: "center", width: {type: "wrap_content"}}, {alignment_vertical: "center"}]}},
		{use: "page"},
		{get: "items.1"},
		{value: "$", holds: {orientation: "vertical", item_spacing: 4, items: [{width: {type: "match_parent"}}, {height: {type: "match_parent", weight: 1}}]}},
		{use: "page"},
		{get: "items.2"},
		{value: "$", holds: {orientation: "horizontal", items: [{width: {type: "wrap_content"}}, {width: {type: "match_parent", weight: 2}}]}},
		{use: "page"},
		{get: "items.3"},
		{value: "$", holds: {layout_mode: "wrap", item_spacing: 4, line_spacing: 8}},
		{call: "android.render", args: [#"<div class="w"><b class="chip">Mathematics</b><i class="line">bar</i></div>"#,
			".w { display: flex; flex-wrap: wrap } .w > * { flex: 1 } .w .chip { max-width: 90px } .w .line { flex-basis: 100% }"]},
		{get: "items.0.items"},
		{map: {get: "width"}},
		{value: "$", expect: [{type: "wrap_content", max_size: {value: 90}, constrained: true}, {type: "match_parent"}], why: "a wrapping row has no width to share: its child has its content's or, by its basis, a whole line"},
		{call: "android.render", args: [#"<div class="w"><button>Go</button></div>"#, ".w { display: flex; flex-wrap: wrap } button { padding: 8px; min-height: 44px }"]},
		{get: "items.0.items.0.height", expect: {type: "wrap_content", min_size: {value: 44}}, why: "a wrapping line has no height to stretch to before its children give it one"},
		{call: "android.render", args: [#"<div class="c"><i></i><i class="end"></i></div>"#, ".c { display: flex; flex-direction: column; align-items: center } i { width: 56px; height: 56px; background: #f00 } .end { align-self: flex-end }"]},
		{get: "items.0.items"},
		{map: {get: "alignment_horizontal"}, expect: ["center", "right"], why: "a child of a set width is placed as the column says, as one of its content's width is"},
	]}

	"an auto margin in a flex row stands for the free space": {suite: "android", steps: [
		{call: "android.render", args: [#"<nav class="n"><a href="/">Home</a><span class="me">me</span></nav>"#, ".n { display: flex; align-items: center } .n .me { margin-inline-start: auto }"]},
		{get: "items.0.items"},
		{keep: "row"},
		{map: {get: "type"}, expect: ["text", "container", "text"]},
		{use: "row"},
		{get: "1.width", expect: {type: "match_parent", weight: 1}},
	]}

	"sizes: fixed, border-box, max-width with auto margins, min-height, percentages": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="a">a</div><div class="b">b</div><div class="m">m</div><div class="h">h</div><div class="p">p</div>"#, #"""
			.a { width: 100px; height: 40px; padding: 10px }
			.b { width: 100px; height: 40px; padding: 10px; box-sizing: border-box }
			.m { max-width: 20rem; margin-inline: auto }
			.h { min-height: 3rem }
			.p { width: 50% }
			"""#]},
		{get: "items"},
		{pick: ["0.width.value", "0.height.value", "1.width.value", "1.height.value", "2.width.value", "2.alignment_horizontal", "3.height.min_size.value", "3.width.type", "4.width.value"], expect: [120, 60, 100, 40, 320, "center", 48, "match_parent", 198], why: "content-box adds the padding; max-width on a stretching block with auto margins is fixed and centred; 50% is of the 395 the body's 8px margins leave"},
		{call: "android.render", args: [#"<div class="m">m</div>"#, ".m { max-width: 20rem; margin-inline: auto }", {width: 300}]},
		{get: "items.0.width.type", expect: "match_parent", why: "the screen is narrower than the max-width"},
	]}

	"block siblings' vertical margins collapse to the larger": {suite: "android", steps: [
		{call: "android.render", args: [#"<h3 style="margin:0 0 20px">t</h3><p style="margin:10px 0 0">p</p><p style="margin:5px 0 0">q</p>"#, ""]},
		{get: "items"},
		{pick: ["0.margins.bottom", "1.margins", "2.margins.top"], expect: [20, null, 5]},
	]}

	"paint: gradient, border, radii, shadow, opacity, clipping": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="p">x</div><div class="q">y</div>"#, #"""
			.p { background: linear-gradient(to right, #ff0000, #0000ff); border: 2px solid #00ff00; border-radius: 8px 4px;
			     box-shadow: 0 2px 6px rgba(0, 0, 0, .25); opacity: .5; overflow: hidden; padding: 4px }
			.q { background: linear-gradient(to bottom, #fff 0%, #000 100%); border-radius: 50% }
			"""#]},
		{get: "items.0"},
		{value: "$", holds: {
			background: [{type: "gradient", angle: 0, colors: ["#FFFF0000", "#FF0000FF"]}],
			border: {stroke: {color: "#FF00FF00", width: 2}, corners_radius: {"top-left": 8, "top-right": 4, "bottom-right": 8, "bottom-left": 4}, has_shadow: true, shadow: {alpha: 0.25, blur: 6, color: "#000000", offset: {x: 0, y: 2}}},
			alpha: 0.5, clip_to_bounds: true, paddings: {top: 6, left: 6},
		}},
		{call: "android.render", args: [#"<div class="q">y</div>"#, ".q { background: linear-gradient(to bottom, #fff 0%, #000 100%); border-radius: 50% }"]},
		{get: "items.0"},
		{value: "$", holds: {background: [{type: "gradient", angle: 270, color_map: [{color: "#FFFFFFFF", position: 0}, {color: "#FF000000", position: 1}]}], border: {corner_radius: 999}}},
	]}

	"a border on top or bottom alone is a separator beside the view": {suite: "android", steps: [
		{call: "android.render", args: [#"<nav class="n">Menu</nav><p>after</p>"#, ".n { border-bottom: 2px solid #336699; margin-bottom: 8px }"]},
		{get: "items.0"},
		{value: "$", holds: {type: "container", margins: {bottom: 8}, items: [{type: "text", text: "Menu", width: {type: "match_parent"}}, {type: "separator", delimiter_style: {color: "#FF336699"}, height: {type: "fixed", value: 2}}]}},
	]}

	"a border on one side or the left alone has no peer and is reported": {suite: "android", steps: [
		{call: "android.render", args: [#"<p class="l">x</p>"#, ".l { border-left: 3px solid #336699; padding: 2px }"]},
		{keep: "page"},
		{pick: ["items.0.border", "items.0.paddings"], expect: [null, {top: 2, right: 2, bottom: 2, left: 2}]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["border on some sides only | p.l"]},
	]}

	"a bevel (light above and left, dark below and right) is four edge strips over the face, under the view": {suite: "android", steps: [
		{call: "android.render", args: [#"<p class="b">x</p>"#, ".b { border: 2px solid; border-color: #ffffff #404040 #404040 #ffffff; padding: 2px; background: #c0c0c0 }"]},
		{keep: "page"},
		{pick: ["items.0.orientation", "items.0.items.0.background.0.color", "items.0.items.1.background.0.color", "items.0.items.1.height", "items.0.items.2.background.0.color", "items.0.items.3.background.0.color", "items.0.items.3.alignment_vertical", "items.0.items.4.background.0.color", "items.0.items.4.alignment_horizontal", "items.0.items.5.paddings", "items.0.items.5.background"], expect: ["overlap", "#FFC0C0C0", "#FFFFFFFF", {type: "fixed", value: 2}, "#FFFFFFFF", "#FF404040", "bottom", "#FF404040", "right", {top: 4, right: 4, bottom: 4, left: 4}, null]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
	]}

	"an edge colour pair that is not a bevel is drawn as one outline, half the width, in the dark colour": {suite: "android", steps: [
		{call: "android.render", args: [#"<p class="b">x</p>"#, ".b { border: 2px solid; border-color: #ffffff #404040 #808080 #ffffff; padding: 2px }"]},
		{keep: "page"},
		{pick: ["items.0.border", "items.0.paddings"], expect: [{stroke: {color: "#FF808080", width: 1}}, {top: 4, right: 4, bottom: 4, left: 4}]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["border on some sides only (drawn as one outline) | p.b"]},
	]}

	"a content-sized width (max-content) is a wrap_content box at the start and is not reported": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="f">x</div><p>after</p>"#, ".f { width: max-content; padding: 4px }"]},
		{keep: "page"},
		{pick: ["items.0.width", "items.0.alignment_horizontal"], expect: [{type: "wrap_content"}, null]},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: []},
	]}

	"typography: font shorthand, weight, line height, letter spacing, text-align, nowrap": {suite: "android", steps: [
		{call: "android.render", args: [#"<p class="t">Hi</p><p class="u">there</p>"#, #"""
			.t { font: italic 700 1.25rem/1.6 monospace; letter-spacing: .1em; text-align: center; text-decoration: underline }
			.u { white-space: nowrap; text-align: right }
			"""#]},
		{keep: "page"},
		{get: "items.0"},
		{value: "$", holds: {font_size: 20, font_weight: "bold", font_weight_value: 700, line_height: 32, letter_spacing: 2, font_family: "monospace", text_alignment_horizontal: "center", underline: "single"}},
		{use: "page"},
		{get: "items.1"},
		{value: "$", holds: {max_lines: 1, text_alignment_horizontal: "right"}},
		{use: "page"},
	]}

	"an inline-flex button is a text view centred in a box": {suite: "android", steps: [
		{call: "android.render", args: [#"<button class="btn">OK</button>"#, ".btn { display: inline-flex; align-items: center; justify-content: center; min-height: 44px; padding: 0 16px; background: #123456; color: #fff; border-radius: 22px; border: 0 }"]},
		{get: "items.0"},
		{value: "$", holds: {
			type: "text", text: "OK", text_alignment_vertical: "center", text_alignment_horizontal: "center", text_color: "#FFFFFFFF",
			height: {type: "wrap_content", min_size: {value: 44}}, paddings: {left: 16, right: 16}, border: {corner_radius: 22},
			background: [{type: "solid", color: "#FF123456"}], accessibility: {type: "button"},
		}},
	]}

	"images resolve against the base and speak their alt; headings and labels reach accessibility": {suite: "android", steps: [
		{call: "android.render", args: [#"<img src="pic.png" alt="A picture"><img src="/abs/x.png" alt=""><h2 aria-label="Title!">T</h2><p aria-hidden="true">no</p><div role="heading">R</div>"#, "", {base: "https://app.test/shell/home/"}]},
		{get: "items"},
		{pick: ["0.image_url", "0.accessibility.description", "0.accessibility.type", "1.image_url", "1.accessibility.mode", "2.accessibility.description", "2.accessibility.type", "3.accessibility.mode", "4.accessibility.type"], expect: [
			"https://app.test/shell/home/pic.png", "A picture", "image", "https://app.test/abs/x.png", "exclude", "Title!", "header", "exclude", "header",
		]},
	]}

	"a picture narrowed to fit keeps its shape and leaves room in its row": {suite: "android", steps: [
		{call: "android.render", args: [#"<figure><img src="a.png" alt="" width="600" height="200"></figure><p class="row"><b>A</b><img src="a.png" alt="" width="600" height="200"></p><figure><img class="tall" src="a.png" alt="" width="600" height="200"></figure><figure><img class="full" src="a.png" alt="" width="600" height="200"></figure><p class="row"><b>A</b><img class="square" src="a.png" alt="" width="600" height="200"></p>"#,
			"figure, p { margin: 0 } img { max-width: 100%; height: auto; min-width: 0 } .row { display: flex; width: 300px } figure { width: 300px } .tall { height: 50px } .full { width: 100% } .square { aspect-ratio: 1 }"]},
		{keep: "page"},
		{get: "items.0.items.0"},
		{value: "$", holds: {type: "image", width: {type: "fixed", value: 300}, height: {type: "fixed", value: 100}}, why: "height: auto follows the width the picture is drawn at, not its height attribute"},
		{use: "page"},
		{get: "items.1.items.0.width", expect: {type: "wrap_content", constrained: false}, why: "a word is not broken to make room for a picture"},
		{use: "page"},
		{get: "items.1.items.1"},
		{value: "$", holds: {width: {type: "wrap_content", constrained: true}, items: [{width: {type: "fixed", value: 300}, height: {type: "fixed", value: 0}}, {type: "image", width: {type: "match_parent"}, aspect: {ratio: 3}}]}, why: "beside other content the picture shrinks further, its size known before it loads"},
		{use: "page"},
		{get: "items.2.items.0.height", expect: {type: "fixed", value: 50}, why: "a height the page sets stays"},
		{use: "page"},
		{get: "items.3.items.0"},
		{value: "$", holds: {width: {type: "match_parent"}, height: {type: "wrap_content"}, aspect: {ratio: 3}}, why: "a picture as wide as its box follows it too"},
		{use: "page"},
		{get: "items.4.items.1.aspect.ratio", expect: 1, why: "the page's own ratio wins"},
		{call: "android.render", args: [#"<figure><img src="a.png" alt="" width="600" height="200"></figure>"#, "figure { margin: 0; width: 300px } img { max-width: 100% }"]},
		{get: "items.0.items.0.height", expect: {type: "fixed", value: 200}, why: "without height: auto the attribute is the height"},
	]}

	"max-height caps a picture whose size is known": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<figure><img src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="auto" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="full" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="square" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="roomy" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="least" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="full roomy" src="a.png" alt="" width="600" height="200"></figure>
			<figure><img class="padded" src="a.png" alt="" width="600" height="200"></figure>
			<p class="row"><b>A</b><img src="a.png" alt="" width="600" height="200"></p>
			<p class="row"><b>A</b><img class="auto" src="a.png" alt="" width="600" height="200"></p>
			"""#,
			"figure, p { margin: 0; width: 300px } img { max-width: 100%; height: auto; min-width: 0; max-height: 50px } .row { display: flex } .auto { width: auto } .full { width: 100% } .square { aspect-ratio: 1 } .roomy { max-height: 150px } .least { width: auto; min-height: 70px } .full.roomy { width: 100% } .padded { width: auto; box-sizing: content-box; padding: 10px }"]},
		{keep: "page"},
		{get: "items.0.items.0"},
		{value: "$", holds: {width: {type: "fixed", value: 300}, height: {type: "fixed", value: 50}}, why: "the width attribute is a width: only the height is cut"},
		{use: "page"},
		{get: "items.1.items.0"},
		{value: "$", holds: {width: {type: "fixed", value: 150}, height: {type: "fixed", value: 50}}, why: "with width: auto the picture keeps its shape"},
		{use: "page"},
		{get: "items.2.items.0"},
		{pick: ["width.type", "height", "aspect"], expect: ["match_parent", {type: "fixed", value: 50}, null], why: "a ratio would overrule the height"},
		{use: "page"},
		{get: "items.3.items.0"},
		{pick: ["height", "aspect"], expect: [{type: "fixed", value: 50}, null], why: "the page's own ratio is capped too"},
		{use: "page"},
		{get: "items.4.items.0.height", expect: {type: "fixed", value: 100}, why: "a cap it does not reach changes nothing"},
		{use: "page"},
		{get: "items.5.items.0"},
		{value: "$", holds: {width: {type: "fixed", value: 210}, height: {type: "fixed", value: 70}}, why: "min-height wins over max-height"},
		{use: "page"},
		{get: "items.6.items.0.aspect.ratio", expect: 3, why: "a ratio under the cap stays"},
		{use: "page"},
		{get: "items.7.items.0"},
		{value: "$", holds: {width: {type: "fixed", value: 170}, height: {type: "fixed", value: 70}}, why: "the cap and the shape are the content's, the padding is around them"},
		{use: "page"},
		{get: "items.8.items.1.items.1"},
		{pick: ["width.type", "height", "aspect"], expect: ["match_parent", {type: "fixed", value: 50}, null], why: "DivKit holds a ratio or a cap, not both: narrowed further in its row, the picture keeps the cap"},
		{use: "page"},
		{get: "items.9.items.1.items"},
		{value: "$", holds: [{width: {type: "fixed", value: 150}}, {aspect: {ratio: 3}}]},
	]}

	"an hr is a separator; list items carry their markers": {suite: "android", steps: [
		{call: "android.render", args: [#"<ul><li>One</li><li>Two</li></ul><ol><li>A</li><li>B</li></ol><hr>"#, ""]},
		{keep: "page"},
		{get: "root"},
		{call: "android.texts", args: ["$"], expect: ["• One", "• Two", "1. A", "2. B"]},
		{use: "page"},
		{get: "root"},
		{call: "android.types", args: ["$"]},
		{call: "android.count", args: ["$", "separator"], expect: 1},
	]}

	"::before and ::after with a string content are text; other content is reported": {suite: "android", steps: [
		{call: "android.render", args: [#"<p class="q">hi</p><p class="k">k</p>"#, #"""
			.q::before { content: "\201C" } .q::after { content: "\201D" }
			.k::after { content: counter(n) }
			"""#]},
		{keep: "page"},
		{get: "items.0.text", expect: "“hi”"},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: ["content: counter(n) | p.k::after"]},
	]}

	"what has no peer is reported once, with its selector, and never dropped silently": {suite: "android", steps: [
		{call: "android.render", args: [#"""
			<svg width="10" height="10"></svg>
			<p class="a" style="position:fixed;transform:rotate(1deg)">x</p><p class="a" style="transform:rotate(2deg)">y</p>
			<div style="font-family:Georgia, serif">z</div><em>e</em><nav class="s" style="overflow-x:auto">n</nav><canvas></canvas>
			"""#, #"""
			@import url("more.css");
			@container (min-width: 10px) { p { color: red } }
			p.a::first-line { color: red }
			p:not-a-real-pseudo(1) { color: red }
			@font-face { font-family: X; src: url(x.woff) }
			@keyframes spin { to { opacity: 0 } }
			a:hover, button:focus-visible, li:active { color: red }
			"""#]},
		{call: "android.reported", args: ["$"], expect: [
			"@import | url(\"more.css\")", "@container | (min-width: 10px)", "pseudo-element ::first-line | p.a::first-line", "selector not understood | p:not-a-real-pseudo(1)",
			"inline svg | svg", "position: fixed | p.a", "transform | p.a", "font-family: georgia | div", "font-style: italic | em", "overflow: auto (no inner scrolling) | nav.s", "canvas | canvas",
		]},
	]}

	"interaction states are silent non-matches and :not(:hover) matches": {suite: "android", steps: [
		{call: "android.render", args: [#"<a href="/x">l</a><p>p</p>"#, #"""
			a:hover { color: #ff0000 } button:focus-visible { outline: 2px solid red } a:active { color: #00ff00 }
			p:not(:hover) { color: #123456 } p:hover { color: #ff0000 }
			"""#]},
		{keep: "page"},
		{get: "items.1.text_color", expect: "#FF123456"},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: [], why: ":hover, :focus-visible and :active are never matched, and say nothing"},
	]}

	"the scheme: light-dark() follows color-scheme, and a subtree can force one": {suite: "android", steps: [
		{call: "android.render", args: [#"<p>a</p><div class="f"><p>b</p></div>"#, #"""
			:root { color-scheme: light dark; --fg: light-dark(#111111, #eeeeee) }
			body { color: var(--fg); background: light-dark(#ffffff, #000000) }
			.f { color-scheme: dark; color: var(--fg) }
			"""#, {scheme: "dark"}]},
		{keep: "dark"},
		{get: "root.background.0.color", expect: "#FF000000"},
		{use: "dark"},
		{get: "items.0.text_color", expect: "#FFEEEEEE"},
		{call: "android.render", args: [#"<p>a</p><div class="f"><p>b</p></div>"#, #"""
			:root { color-scheme: light dark; --fg: light-dark(#111111, #eeeeee) }
			body { color: var(--fg); background: light-dark(#ffffff, #000000) }
			.f { color-scheme: dark; color: var(--fg) }
			"""#, {scheme: "light"}]},
		{keep: "light"},
		{get: "items.0.text_color", expect: "#FF111111"},
		{use: "light"},
		{get: "items.1.items.0.text_color", expect: "#FFEEEEEE", why: "a dark subtree in a light page"},
		{call: "android.render", args: [#"<p>a</p>"#, "body { color: light-dark(#111111, #eeeeee) }", {scheme: "dark"}]},
		{get: "items.0.text_color", expect: "#FF111111", why: "without color-scheme the page is light, and light-dark() takes its first"},
	]}

	"the root has the background of html, else of body": {suite: "android", steps: [
		{call: "android.render", args: ["<p>a</p>", "html { background: #abcdef }"]},
		{get: "root.background", expect: [{type: "solid", color: "#FFABCDEF"}]},
		{call: "android.render", args: ["<p>a</p>", "body { background: #123456 }"]},
		{keep: "page"},
		{get: "root.background", expect: [{type: "solid", color: "#FF123456"}]},
		{use: "page"},
		{pick: ["body.background"], expect: [null], why: "body's background went to the canvas"},
		{call: "android.render", args: ["<p>a</p>", "html { background: #abcdef } body { background: #123456; margin: 8px }"]},
		{keep: "both"},
		{get: "body.background", expect: [{type: "solid", color: "#FF123456"}]},
		{use: "both"},
		{get: "body.margins", expect: {top: 8, right: 8, bottom: 8, left: 8}},
		{call: "android.render", args: ["<p>a</p>", ""]},
		{get: "root.background", expect: [{type: "solid", color: "#FFFFFFFF"}]},
	]}

	"the guestbook's home screen comes out as a heading, a form card and the wall's entry cards": {suite: "android", steps: [
		{call: "android.guestbook", args: []},
		{keep: "page"},
		{get: "root"},
		{call: "android.texts", args: ["$"]},
		{value: "$", expect: ["Guestbook", "Leave a name and a few words. Everyone who opens this page reads them.", "Your name", "Your note", "Sign the guestbook", "The wall", "Ana Nov 5", "Hello from Recife", "Bruno Nov 4", "First!"], why: "the hidden error line and the item template draw nothing"},
		{use: "page"},
		{get: "root"},
		{call: "android.find", args: ["$", {text: "Guestbook"}]},
		{value: "$", holds: {accessibility: {type: "header"}, font_weight: "bold"}},
		{use: "page"},
		{get: "root"},
		{call: "android.findAll", args: ["$", {type: "input"}]},
		{value: "$", holds: [{keyboard_type: "single_line_text", max_length: 40, accessibility: {description: "Your name"}}, {keyboard_type: "multi_line_text", max_length: 280, accessibility: {description: "Your note"}}]},
		{use: "page"},
		{get: "root"},
		{call: "android.find", args: ["$", {text: "Sign the guestbook"}]},
		{keep: "button"},
		{value: "$", holds: {accessibility: {type: "button"}}, why: "the primary button"},
		{use: "button"},
		{get: "actions.0.url", matches: "^pronto://tap/e[0-9]+$"},
		{use: "page"},
		{get: "card.variables"},
		{map: {get: "name"}},
		{get: "length", expect: 2, why: "the name and the note"},
		{use: "page"},
		{get: "root"},
		{call: "android.findAll", args: ["$", {type: "container", border: {stroke: {width: 1}}}]},
		{get: "length", expect: 4, why: "the form card, the wall, and the two entries"},
		{use: "page"},
		{call: "android.reported", args: ["$"], expect: [], why: "nothing the home screen uses lacks a peer"},
		{call: "android.guestbook", args: [{scheme: "dark"}]},
		{keep: "dark"},
		{get: "root.background", expect: [{type: "solid", color: "#FF15130F"}], why: "the shell's --neutral, dark"},
		{use: "dark"},
		{get: "root"},
		{call: "android.find", args: ["$", {text: "Guestbook"}]},
		{get: "text_color", expect: "#FFF5F0E6"},
	]}

	"a 400-rule sheet over a 200-element screen compiles in under 100 ms": {suite: "android", steps: [
		{call: "android.perf", args: [400, 200]},
		{keep: "run"},
		{get: "under", expect: true, why: "QuickJS is about 50 times slower than V8 and this runs on every DOM change"},
		{use: "run"},
		{get: "rules", expect: 401, why: "400 rules and the root's custom properties"},
		{use: "run"},
		{get: "elements", expect: 201, why: "a main, and 50 sections of a div, a span and a p"},
		{use: "run"},
		{get: "drawn", near: {value: 160, within: 10}, why: "the screen was drawn, not skipped"},
	]}

	"passkey options reach the host as WebAuthn's JSON: every buffer a base64url string": {suite: "android", steps: [
		{call: "android.passkeyOptions", args: ["create"], expect: {
			rp: {name: "App", id: "localhost"}, user: {id: "Bwg", name: "ana", displayName: "Ana"}, challenge: "AQID",
			pubKeyCredParams: [{type: "public-key", alg: -7}], excludeCredentials: [{type: "public-key", id: "_w", transports: ["internal"]}], timeout: 60000,
		}},
		{call: "android.passkeyOptions", args: ["get"], expect: {challenge: "-__-", allowCredentials: [{type: "public-key", id: "AAA"}], userVerification: "preferred"}},
	]}
	"base64url is unpadded and url-safe, and reads padded text and plain base64 too": {suite: "android", steps: [
		{call: "android.passkeyBase64", args: [[]], expect: {text: "", back: "", padded: ""}},
		{call: "android.passkeyBase64", args: [[251, 255]], expect: {text: "-_8", back: "fbff", padded: "fbff"}},
		{call: "android.passkeyBase64", args: [[1, 2, 3, 4]], expect: {text: "AQIDBA", back: "01020304", padded: "01020304"}},
	]}
	"a registration answer is a credential: buffers for the page, transports from a call, no user handle": {suite: "android", steps: [
		{call: "android.passkeyCredential", args: [{id: "AQI", rawId: "AQI", type: "public-key", authenticatorAttachment: "platform", clientExtensionResults: {}, response: {clientDataJSON: "e30", attestationObject: "oA", transports: ["internal"]}}], expect: {
			id: "AQI", type: "public-key", rawId: "0102", attachment: "platform", extensions: {}, buffers: {clientDataJSON: "7b7d", attestationObject: "a0"}, transports: ["internal"],
		}},
	]}
	"an assertion answer is a credential with the authenticator data, signature and user handle": {suite: "android", steps: [
		{call: "android.passkeyCredential", args: [{id: "AQI", rawId: "AQI", type: "public-key", clientExtensionResults: {}, response: {clientDataJSON: "e30", authenticatorData: "AQ", signature: "Ag", userHandle: "Aw"}}], holds: {
			attachment: null, buffers: {clientDataJSON: "7b7d", authenticatorData: "01", signature: "02", userHandle: "03"},
		}},
	]}
	"a refusal is an Error named as a browser names it, NotAllowedError when the host does not say": {suite: "android", steps: [
		{call: "android.passkeyError", args: [{name: "InvalidStateError", message: "held"}], expect: {name: "InvalidStateError", message: "held", error: true}},
		{call: "android.passkeyError", args: ["not json"], holds: {name: "NotAllowedError", error: true}},
	]}
	"atob and btoa, which QuickJS lacks, are a browser's: padded base64 of Latin1 text": {suite: "android", steps: [
		{call: "android.passkeyAtob", args: ["Ana\u00ff?>"], expect: {encoded: "QW5h/z8+", back: "Ana\u00ff?>", unpadded: "Ana\u00ff?>", refused: "InvalidCharacterError"}},
		{call: "android.passkeyAtob", args: ["a"], expect: {encoded: "YQ==", back: "a", unpadded: "a", refused: "InvalidCharacterError"}},
	]}

	"a good scene compiles to one pronto-scene custom div, typed, defaults applied": {suite: "android", steps: [
		{call: "android.sceneDrawn", args: [[
			{tag: "model", key: "king", class: ["model"], attrs: {shape: "cube", color: "#ff0000", x: 1, ry: 90}},
			{tag: "model", key: "pawn", class: ["model"], attrs: {prefab: "pawn", sx: 2, sy: 2, sz: 2}},
			{tag: "anim", key: "anim-1", class: ["anim"], attrs: {target: "king", clip: "slap", dx: 1, spin: 180}},
			{tag: "camera", key: "cam", attrs: {y: 3, "look-y": 1, fov: 70}},
			{tag: "audio", key: "audio-1", class: ["audio"], attrs: {clip: "slap", volume: 0.5}},
		], {background: "#102030", "data-fight": "fight_slap_fight"}, "#scene { height: 200px }"]},
		{keep: "scene"},
		{get: "customs.length", expect: 1},
		{use: "scene"},
		{get: "customs.0", holds: {type: "custom", custom_type: "pronto-scene", height: {type: "fixed", value: 200}, width: {type: "match_parent"}, custom_props: {
			background: "#102030"
			camera: {x: 0, y: 3, z: 0, lookX: 0, lookY: 1, lookZ: 0, fov: 70}
			models: [
				{key: "king", shape: "cube", prefab: "", color: "#ff0000", x: 1, y: 0, z: 0, rx: 0, ry: 90, rz: 0, sx: 1, sy: 1, sz: 1},
				{key: "pawn", shape: "", prefab: "pawn", color: "", x: 0, y: 0, z: 0, rx: 0, ry: 0, rz: 0, sx: 2, sy: 2, sz: 2},
			]
			anims: [{key: "anim-1", target: "king", clip: "slap", duration: 0.5, dx: 1, dy: 0, dz: 0, spin: 180, loop: false}]
			audios: [{key: "audio-1", clip: "slap", volume: 0.5, loop: false}]
		}}},
	]}

	"a scene with no camera, size or colour gets the contract's defaults and a square": {suite: "android", steps: [
		{call: "android.sceneDrawn", args: [[{tag: "model", key: "m", attrs: {shape: "sphere"}}], {}]},
		{get: "customs.0", holds: {custom_type: "pronto-scene", width: {type: "match_parent"}, aspect: {ratio: 1}, custom_props: {
			background: ""
			camera: {x: 0, y: 5, z: -8, lookX: 0, lookY: 0, lookZ: 0, fov: 45}
			anims: []
			audios: []
		}}},
	]}

	"the scene is not hidden, keeps its id and its children, which stay countable": {suite: "android", steps: [
		{call: "android.sceneDrawn", args: [[
			{tag: "model", key: "a", attrs: {shape: "cube"}},
			{tag: "model", key: "b", attrs: {shape: "quad"}},
			{tag: "anim", key: "n", attrs: {target: "a", clip: "hop"}},
			{tag: "camera", key: "c"},
			{tag: "audio", key: "u", attrs: {clip: "x"}},
		], {"data-fight": "slap"}]},
		{pick: ["hidden", "fight", "models", "tags", "idMatches", "unsupported"], expect: [false, "slap", 2, ["model", "model", "anim", "camera", "audio"], true, []]},
	]}

	"a scene the contract refuses is a fault, in the contract's words": {suite: "android", steps: [
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube"}}]], expect: ""},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube", glow: 1}}]], matches: "m: a model has no attribute glow"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube", x: "far"}}]], matches: #"m: x is a number, not "far""#},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube", x: true}}]], matches: "m: x is a number"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {}}]], matches: "a model has a shape or a prefab, one of them"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube", prefab: "p"}}]], matches: "a model has a shape or a prefab, one of them"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "torus"}}]], matches: "shape torus is not one of cube, sphere"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube", color: "red"}}]], matches: "m: color is #rrggbb"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube"}}], {background: "blue"}], matches: "scene: background is #rrggbb"},
		{call: "android.sceneFault", args: [[{tag: "p", key: "m", text: "hi"}]], matches: "a scene holds model, anim, camera and audio, not p"},
		{call: "android.sceneFault", args: [[{tag: "model", key: "m", attrs: {shape: "cube"}, children: [{tag: "model", key: "k", attrs: {shape: "cube"}}]}]], matches: "m: a model has no children"},
		{call: "android.sceneFault", args: [[{tag: "anim", key: "n", attrs: {target: "a"}}]], matches: "an anim needs a target"},
		{call: "android.sceneFault", args: [[{tag: "audio", key: "u", attrs: {clip: "x", volume: 2}}]], matches: "volume is 0..1"},
	]}

	"text only for a screen reader is not drawn, and is said by its line, its button or a view that takes no room": {suite: "android", steps: [
		{call: "android.render", args: [#"<p><span class="only">Price per month</span><span aria-hidden="true">$ 25</span></p>"#, _only]},
		{get: "items.0"},
		{pick: ["text", "accessibility.description"], expect: ["$ 25", "Price per month"]},
		{call: "android.render", args: [#"<button><i>x</i><span class="only">Close</span></button>"#, _only + " button { display: flex }"]},
		{get: "items.0"},
		{pick: ["type", "items.length", "items.0.text", "accessibility.description"], expect: ["container", 1, "x", "x Close"]},
		{call: "android.render", args: [#"<main><h1 class="only">Orders</h1><p>a</p><p>b</p></main>"#, _only + " main { display: flex; flex-direction: column; gap: 12px; margin: 8px 0 }"]},
		{get: "items.0"},
		{pick: ["orientation", "margins", "items.0.items.length", "items.0.item_spacing", "items.0.margins", "items.1.text", "items.1.width", "items.1.text_color", "items.1.accessibility.type"], expect: ["overlap", {top: 8, bottom: 8}, 2, 12, null, "Orders", {type: "fixed", value: 1}, "#00000000", "header"]},
		{call: "android.render", args: [#"<div><input type="radio" class="only"></div><p style="position:absolute;width:40px">seen</p>"#, _only]},
		{get: "items"},
		{map: {pick: ["type", "text"]}},
		{value: "$", expect: [["container", null], ["text", "seen"]], why: "a control is still drawn, as its label takes no tap here, and so is what is out of the flow at a size that shows"},
	]}

	"an element's place is its own view or the nearest around it, with its scroll margins, and none when it is not drawn": {suite: "android", steps: [
		{call: "android.place", args: [#"<main id="m"><h2 id="h">a</h2></main>"#, "h2 { scroll-margin-block-start: 3em; font-size: 20px }", "#h"], expect: {at: ["h", "m", "body"], top: 60, bottom: 0}},
		{call: "android.place", args: [#"<p id="p">a <b id="b">b</b></p>"#, "b { scroll-margin: 4px 0 8px }", "#b"], expect: {at: ["p", "body"], top: 4, bottom: 8}, why: "a word in a line of text has no view of its own"},
		{call: "android.place", args: [#"<main id="m" hidden><p id="p">a</p></main>"#, "", "#p"], expect: {at: []}},
	]}

	"a summary opens and closes its details, one of a name at a time, and each change is told once": {suite: "android", steps: [
		{call: "android.details", args: [#"<details id="a" name="faq"><summary><b>A</b></summary><summary id="late">not its summary</summary></details><details id="b" name="faq"><summary>B <a href="/x">link</a></summary></details><details id="c"><summary>C</summary></details>"#, ["#c summary", "#a b", "#b summary", "#b a", "#late", "prevented #a summary", "twice #a", "#b summary"]]},
		{value: "$", expect: {
			open: ["c", "a c", "b c", "b c", "b c", "b c", "b c", "c"]
			heard: ["c open", "a open", "b open", "a closed", "b closed"]
		}, why: "c has no name, so it stays open; a link in a summary, a second summary, a prevented click and a change taken back open nothing"},
	]}

	"text as wide as its content is held to its parent's width, in a centred column, a grid and a centred box": {suite: "android", steps: [
		{call: "android.render", args: [#"<main><p>a</p><section><p>b</p></section><p class="one">c</p><p class="max">d</p></main>"#, "main { display: flex; flex-direction: column; align-items: center } .one { white-space: nowrap } .max { width: max-content }"]},
		{get: "items.0.items"},
		{map: {get: "width"}},
		{value: "$", expect: [{type: "wrap_content", constrained: true}, {type: "wrap_content", constrained: true}, {type: "wrap_content"}, {type: "wrap_content"}], why: "text that must not break, and a box asked to be as wide as its content, may still pass the edge"},
		{call: "android.render", args: ["<main><p>a</p></main>", "main { display: grid; justify-items: center }"]},
		{get: "items.0.items"},
		{map: {get: "width"}},
		{value: "$", expect: [{type: "wrap_content", constrained: true}]},
	]}

	"a bridge to the app's own native code answers once, says things on the way, and is closed by its signal": {suite: "android", steps: [
		{call: "android.bridges", args: []},
		{value: "$", expect: {
			asked: [
				["open", {name: "camera", message: {session: "s"}}, 1],
				["open", {name: "camera", message: {}}, 2],
				["open", {name: "camera", message: {}}, 3],
				["close", {}, 3],
			]
			says: [["first says", {kind: "shown"}]]
			ends: [["first", {outcome: "finished"}], ["fourth", "AbortError", null], ["second", "BridgeDenied", true], ["third", "AbortError", null]]
		}},
	]}

	"an image says what became of its source: complete, its own size, and load or error, once for each source set": {suite: "android", steps: [
		{call: "android.images", args: []},
		{value: "$", expect: {
			asked: ["https://app.invalid/shell/a.png", "https://app.invalid/shell/b.png", "https://app.invalid/shell/c.png", "https://app.invalid/shell/a.png"]
			before: [[false, 0, 0], [true, 0, 0]]
			loaded: [true, 300, 100]
			stale: [false, 0, 0]
			broken: [true, 0, 0]
			again: [false, 0, 0]
			heard: ["written load", "empty error", "written load"]
		}, why: "an image with no source is complete, and an answer for a source replaced since is not the image's"},
	]}

	"a ticked hatch's input is a pad of held controls, in the binding's order, and each tick gets those held": {suite: "android", steps: [
		{call: "android.held", args: [["left", "right", "fire"], 30, ["tick", "down fire", "tick", "down left", "tick", "up fire", "tick", "cancel left", "tick"]]},
		{pick: ["controls", "inputs", "faults", "padAfterStop"], expect: [["left", "right", "fire"], [[], ["fire"], ["left", "fire"], ["left"], []], [], false]},
	]}

	"a press let go before the tick still counts for that one tick": {suite: "android", steps: [
		{call: "android.held", args: [["left", "fire"], 60, ["down fire", "up fire", "tick", "tick"]]},
		{pick: ["inputs"], expect: [[["fire"], []]]},
	]}

	"a hatch with no tick, or a tick and no input, has no pad": {suite: "android", steps: [
		{call: "android.held", args: [["fire"], 0, ["down fire"]]},
		{pick: ["controls", "buttons"], expect: [null, []]},
		{call: "android.held", args: [[], 30, ["tick"]]},
		{pick: ["controls", "inputs", "buttons"], expect: [null, [[]], []]},
	]}

	"the pad's controls compile to DivKit's press start and press end, buttons and never taps": {suite: "android", steps: [
		{call: "android.held", args: [["left", "fire"], 30, []]},
		{get: "buttons", expect: [
			{control: "left", start: ["pronto://press/<id>"], end: ["pronto://release/<id>"], tap: false, type: "button"},
			{control: "fire", start: ["pronto://press/<id>"], end: ["pronto://release/<id>"], tap: false, type: "button"},
		]},
	]}

	"vh lengths resolve only with a known viewport": {suite: "android", steps: [
		{call: "android.render", args: [#"<div class="b">x</div>"#, ":root { --cell: min(calc(100vw / 9), calc(100vh / 12)) } .b { width: var(--cell); height: var(--cell) }"]},
		{get: "whats", expect: ["width: min(calc(100vw / 9), calc(100vh / 12))", "height: min(calc(100vw / 9), calc(100vh / 12))"], why: "without either height the compiler cannot resolve vh"},
		{call: "android.render", args: [#"<div class="b">x</div>"#, ":root { --cell: min(calc(100vw / 9), calc(100vh / 12)) } .b { width: var(--cell); height: var(--cell) }", {height: 800}]},
		{get: "items"},
		{map: {pick: ["width", "height"]}},
		{value: "$", expect: [[{type: "fixed", value: 46}, {type: "fixed", value: 46}]], why: "portrait 411 × 800: the width's ninth, 45.7, is the smaller"},
		{call: "android.render", args: [#"<div class="b">x</div>"#, ":root { --cell: min(calc(100vw / 9), calc(100vh / 12)) } .b { width: var(--cell); height: var(--cell) }", {width: 800, height: 400}]},
		{get: "items"},
		{map: {pick: ["width", "height"]}},
		{value: "$", expect: [[{type: "fixed", value: 33}, {type: "fixed", value: 33}]], why: "landscape 800 × 400: the height's twelfth is"},
	]}
}
