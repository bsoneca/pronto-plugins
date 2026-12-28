// The card's vocabulary (what android/template/terminal/compile.js emits) as React Native styles.

// compile.js escapes "@{", which DivKit would read as an expression.
export const literal = s => s?.includes('\\@{') ? s.replaceAll('\\@{', '@{').replaceAll('\\\\', '\\') : s;
// #AARRGGBB to #RRGGBBAA
export const color = value => value?.replace(/^#(..)(......)$/, '#$2$1');

export const align = {left: 'flex-start', top: 'flex-start', right: 'flex-end', bottom: 'flex-end', center: 'center',
  baseline: 'baseline', 'space-between': 'space-between', 'space-around': 'space-around', 'space-evenly': 'space-evenly'};
export const resize = {fill: 'cover', fit: 'contain', stretch: 'stretch', no_scale: 'none'};

const sides = ['Top', 'Right', 'Bottom', 'Left'];
const corners = {'top-left': 'TopLeft', 'top-right': 'TopRight', 'bottom-right': 'BottomRight', 'bottom-left': 'BottomLeft'};
const percent = n => `${+(100 * n).toFixed(4)}%`;

// DivKit's angle runs counter-clockwise from left to right, CSS's clockwise from the bottom up.
function gradient({angle, colors, color_map}) {
  const stops = color_map ?? colors.map((c, i) => ({color: c, position: i / (colors.length - 1)}));
  return `linear-gradient(${(450 - angle) % 360}deg, ${stops.map(s => `${color(s.color)} ${percent(s.position)}`).join(', ')})`;
}

// A card paints its backgrounds bottom first; CSS lists gradients top first. With an image among them each
// layer is a view of its own (`layers`), as React Native has no image background to order them with.
export function paint(backgrounds = []) {
  const layers = backgrounds.map(b => b.type === 'solid' ? {backgroundColor: color(b.color)}
    : b.type === 'gradient' ? {experimental_backgroundImage: gradient(b)} : {image: b.image_url, scale: b.scale});
  if (layers.some(l => l.image)) return {style: {}, layers};
  const images = layers.map(l => l.experimental_backgroundImage).filter(Boolean).reverse();
  return {style: {...layers.find(l => l.backgroundColor), ...(images.length && {experimental_backgroundImage: images.join(', ')})}, layers: []};
}

const isWrap = size => !size || size.type === 'wrap_content';

// `parent` is the card around the node, `over` whether the node is a layer over its siblings.
export function box(node, parent, over) {
  const row = parent?.orientation === 'horizontal';
  const {border, margins, paddings} = node;
  // A card without a width fills its parent, one without a height wraps its content.
  const width = node.width ?? {type: 'match_parent'}, height = node.height ?? {type: 'wrap_content'};
  const stroke = border?.stroke;
  const style = {
    alignSelf: align[row ? node.alignment_vertical ?? parent?.content_alignment_vertical
      : node.alignment_horizontal ?? parent?.content_alignment_horizontal] ?? 'flex-start',
    flexShrink: row && isWrap(width) && width.constrained !== false ? 1 : 0,
    aspectRatio: node.aspect?.ratio,
    opacity: node.alpha,
    borderRadius: border?.corner_radius,
    borderColor: color(stroke?.color),
    borderWidth: stroke?.width,
  };
  for (const [name, side] of Object.entries(corners)) {
    if (border?.corners_radius) style[`border${side}Radius`] = border.corners_radius[name];
  }
  if (border?.shadow) {
    const {offset, blur, alpha, color: c} = border.shadow;
    style.boxShadow = [{offsetX: offset.x, offsetY: offset.y, blurRadius: blur, color: c + Math.round(alpha * 255).toString(16).padStart(2, '0')}];
  }
  if (node.clip_to_bounds) style.overflow = 'hidden';
  for (const side of sides) {
    // compile.js counts the border in the padding, React Native beside it.
    style['padding' + side] = Math.max(0, (paddings?.[side.toLowerCase()] ?? 0) - (stroke?.width ?? 0));
    style['margin' + side] = margins?.[side.toLowerCase()];
  }
  for (const [name, size] of [['Width', width], ['Height', height]]) {
    if (size.type === 'fixed') style[name.toLowerCase()] = size.value;
    style['min' + name] = size.min_size?.value;
    style['max' + name] = size.max_size?.value;
  }
  if (over) {
    style.position = 'absolute';
    if (width.type === 'match_parent') { style.left = 0; style.right = 0; }
    else if (node.alignment_horizontal !== 'center') style[node.alignment_horizontal ?? 'left'] = 0;
    if (height.type === 'match_parent') { style.top = 0; style.bottom = 0; }
    else style[node.alignment_vertical === 'bottom' ? 'bottom' : 'top'] = 0;
    return style;
  }
  if (row) {
    if (width.type === 'match_parent') {
      // A row as wide as its content has no room to share: a child that grows brings its own width.
      Object.assign(style, parent.layout_mode === 'wrap' ? {flexBasis: '100%', flexShrink: 1}
        : {flexGrow: width.weight ?? 1, flexShrink: 1, flexBasis: parent.width?.type === 'wrap_content' ? 'auto' : 0});
    }
    if (height.type === 'match_parent') style.alignSelf = 'stretch';
  } else {
    if (width.type === 'match_parent') style.alignSelf = 'stretch';
    // A row, unlike a text, is not held to its parent's width while its content decides its own.
    else if ((width.constrained ?? node.orientation === 'horizontal') && isWrap(width) && !width.max_size) style.maxWidth = '100%';
    // The free height goes to a weight, or to a full-height child of a parent that has a height to fill.
    if (height.type === 'match_parent' && (height.weight || !isWrap(parent?.height ?? {}))) style.flexGrow = height.weight ?? 1;
  }
  return style;
}

// In a stack of layers the one with content gives the stack its size; the others lie at its edges.
export function flowing(items) {
  const i = items.findIndex(d => d.type !== 'container' || d.items?.length);
  return i < 0 ? items.length - 1 : i;
}

export function typeface(node, fonts) {
  const weight = node.font_weight_value ?? (node.font_weight === 'bold' ? 700 : undefined);
  if (node.font_family && fonts.includes(node.font_family)) {
    return {fontFamily: `${node.font_family}-${Math.min(9, Math.max(1, Math.round((weight ?? 400) / 100))) * 100}`};
  }
  return {fontFamily: node.font_family, fontWeight: weight && String(weight)};
}

export function textStyle(node, fonts) {
  const lines = [node.underline === 'single' && 'underline', node.strike === 'single' && 'line-through'].filter(Boolean);
  return {
    ...typeface(node, fonts), color: color(node.text_color), fontSize: node.font_size, lineHeight: node.line_height,
    letterSpacing: node.letter_spacing, textAlign: node.text_alignment_horizontal, includeFontPadding: false,
    textDecorationLine: lines.join(' ') || 'none',
  };
}

// The text cut where a range starts or ends, each piece with the styles over it: an inner element's
// range says only what differs from the one around it, so the shorter range is laid on last.
export function pieces(node, fonts) {
  const ranges = [...node.ranges ?? []].sort((a, b) => (b.end - b.start) - (a.end - a.start));
  const text = literal(node.text);
  const cuts = [...new Set([0, text.length, ...ranges.flatMap(r => [r.start, r.end])])].sort((a, b) => a - b);
  return cuts.slice(0, -1).map((start, i) => {
    const over = Object.assign({}, node, ...ranges.filter(r => r.start <= start && r.end > start));
    return {
      text: text.slice(start, cuts[i + 1]),
      action: over === node ? undefined : ranges.findLast(r => r.start <= start && r.end > start && r.actions)?.actions[0].url,
      style: {...textStyle(over, fonts), textAlign: undefined, lineHeight: undefined,
        backgroundColor: over.background?.type === 'solid' ? color(over.background.color) : undefined},
    };
  });
}
