import React, {useEffect, useState} from 'react';
import {AppRegistry, DeviceEventEmitter, NativeModules, Pressable, ScrollView, Text, View} from 'react-native';

const terminal = NativeModules.ProntoTerminal;
const color = value => value?.replace(/^#(..)(......)$/, '#$2$1');
const align = {left: 'flex-start', top: 'flex-start', right: 'flex-end', bottom: 'flex-end',
  center: 'center', 'space-between': 'space-between', 'space-around': 'space-around', 'space-evenly': 'space-evenly'};

function layout(node, parentRow) {
  const style = {
    backgroundColor: color(node.background?.find(b => b.type === 'solid')?.color ?? node.delimiter_style?.color),
    borderRadius: node.border?.corner_radius,
    borderColor: color(node.border?.stroke?.color),
    borderWidth: node.border?.stroke?.width,
    flexShrink: parentRow && node.width?.type === 'wrap_content' ? 1 : 0,
    alignSelf: align[parentRow ? node.alignment_vertical : node.alignment_horizontal] ?? 'flex-start',
  };
  for (const side of ['Top', 'Bottom', 'Left', 'Right']) {
    style['padding' + side] = node.paddings?.[side.toLowerCase()];
    style['margin' + side] = node.margins?.[side.toLowerCase()];
  }
  for (const axis of ['width', 'height']) {
    const size = node[axis];
    const main = parentRow === (axis === 'width');
    if (size?.type === 'fixed') style[axis] = size.value;
    if (size?.type === 'match_parent') {
      if (!main) style.alignSelf = 'stretch';
      else if (parentRow || size.weight) style.flex = size.weight ?? 1;
    }
    const suffix = axis === 'width' ? 'Width' : 'Height';
    style['min' + suffix] = size?.min_size?.value;
    style['max' + suffix] = size?.max_size?.value;
  }
  return style;
}

function Card({node, parentRow = false}) {
  const style = layout(node, parentRow);
  const action = node.actions?.find(a => a.url?.startsWith('pronto://tap/'));
  const Box = action ? Pressable : View;
  const press = action && (() => terminal.gesture('click', action.url.slice('pronto://tap/'.length)));
  const row = node.orientation === 'horizontal';
  let content;
  if (node.type === 'text') {
    style.justifyContent = align[node.text_alignment_vertical];
    content = <Text numberOfLines={node.max_lines} style={{
      color: color(node.text_color), fontFamily: node.font_family, fontSize: node.font_size,
      fontWeight: node.font_weight_value?.toString() ?? node.font_weight,
      lineHeight: node.line_height, letterSpacing: node.letter_spacing, includeFontPadding: false,
      textAlign: node.text_alignment_horizontal, textDecorationLine: node.underline ? 'underline' : 'none',
    }}>{node.text}</Text>;
  } else if (node.type === 'grid') {
    style.flexDirection = 'row';
    style.flexWrap = 'wrap';
    content = node.items.map((child, i) => <View key={child.id ?? i}
      style={{width: `${100 * (child.column_span ?? 1) / node.column_count}%`}}>
      <Card node={child} />
    </View>);
  } else {
    style.flexDirection = row ? 'row' : 'column';
    style.gap = node.item_spacing;
    style.justifyContent = align[row ? node.content_alignment_horizontal : node.content_alignment_vertical];
    if (node.layout_mode === 'wrap') style.flexWrap = 'wrap';
    content = node.items?.map((child, i) => <Card key={child.id ?? i} node={child} parentRow={row} />);
  }
  return <Box style={style} onPress={press} accessibilityRole={action ? 'button' : undefined}>{content}</Box>;
}

function Terminal() {
  const [root, setRoot] = useState(null);
  useEffect(() => {
    const frames = DeviceEventEmitter.addListener('prontoFrame', json => setRoot(JSON.parse(json).states[0].div));
    terminal.ready();
    return () => frames.remove();
  }, []);
  return root && <ScrollView style={{backgroundColor: color(root.background?.[0]?.color)}}>
    <Card node={root} />
  </ScrollView>;
}

AppRegistry.registerComponent('Pronto', () => Terminal);
