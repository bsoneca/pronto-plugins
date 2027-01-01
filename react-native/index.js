import React, {createContext, useContext, useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore} from 'react';
import {AppRegistry, DeviceEventEmitter, experimental_LayoutConformance as LayoutConformance, Image, Modal, NativeModules, Pressable,
  requireNativeComponent, ScrollView, StyleSheet, Text, TextInput, View} from 'react-native';
import {Commands} from 'react-native/Libraries/Components/TextInput/AndroidTextInputNativeComponent';
import {align, box, color, flowing, literal, paint, pieces, resize, textStyle} from './card';

const terminal = NativeModules.ProntoTerminal;
const Scene = requireNativeComponent('ProntoScene');
// What every node may ask: what the host said at the start.
const Page = createContext(null);
const send = actions => actions && (() => terminal.gesture(actions[0].url));

const roles = {header: 'header', button: 'button', image: 'image', select: 'combobox', checkbox: 'checkbox', radio: 'radio'};
function spoken({accessibility: a}) {
  if (a?.mode === 'exclude') return {accessible: false, importantForAccessibility: 'no-hide-descendants'};
  return {
    accessible: a?.mode === 'merge' || a?.description ? true : undefined,
    accessibilityLabel: literal(a?.description), accessibilityRole: roles[a?.type],
    accessibilityState: a?.is_checked === undefined ? undefined : {checked: a.is_checked},
  };
}

// An image the app ships is read from the APK, any other (or one that is not there) from its address.
function useImage(url) {
  const {base} = useContext(Page);
  const shell = `${base}/shell/`;
  const [missing, setMissing] = useState(null);
  // A picture the host draws for a box (Drawn.kt) is a file once it has; until then there is none to show.
  const [drawn, setDrawn] = useState(null);
  const asked = url.startsWith('pronto-draw:');
  useEffect(() => {
    if (!asked) return;
    let live = true;
    terminal.drawing(url).then(uri => live && setDrawn(uri), () => {});
    return () => { live = false; };
  }, [url]);
  if (asked) return [drawn, () => {}];
  const shipped = url.startsWith(shell) && missing !== url;
  return [shipped ? 'asset:///' + url.slice(shell.length).replace(/[?#].*/, '') : url, () => shipped && setMissing(url)];
}

function Backdrop({layer}) {
  const [uri, onError] = useImage(layer.image);
  return uri && <Image source={{uri}} onError={onError} resizeMode={resize[layer.scale]} style={StyleSheet.absoluteFill} />;
}

// The element's box: its paint, its gestures and what a screen reader hears. The id is the view's tag,
// which the scenario driver finds it by.
function Box({node, style, children}) {
  const {style: painted, layers} = paint(node.background);
  const {sticky} = useContext(Page);
  const props = {
    testID: node.id, ...spoken(node),
    // The host moves a sticky view: its children stay in it, where React Native would make them its siblings.
    collapsable: sticky.some(s => s.id === node.id) ? false : undefined,
    style: [style, painted, layers.length > 0 && {overflow: 'hidden'}],
  };
  const inside = <>
    {layers.map((l, i) => l.image ? <Backdrop key={i} layer={l} /> : <View key={i} style={[StyleSheet.absoluteFill, l]} />)}
    {children}
  </>;
  // A finger that moved is no tap, also on a layer, which nothing scrolls.
  const from = useRef(null);
  const tap = ({nativeEvent: {pageX, pageY}}) => {
    if (from.current && Math.hypot(pageX - from.current.pageX, pageY - from.current.pageY) >= 10) return;
    terminal.gesture(node.actions[0].url);
  };
  if (!node.actions && !node.longtap_actions && !node.press_start_actions) return <View {...props}>{inside}</View>;
  return <Pressable {...props} onPress={node.actions && tap} onLongPress={send(node.longtap_actions)}
    onTouchStart={({nativeEvent}) => { from.current = nativeEvent; }}
    onPressIn={send(node.press_start_actions)} onPressOut={send(node.press_end_actions)}>{inside}</Pressable>;
}

function Words({node}) {
  const {fonts} = useContext(Page);
  return <Text numberOfLines={node.max_lines} style={textStyle(node, fonts)}>
    {node.ranges ? pieces(node, fonts).map((p, i) => <Text key={i} style={p.style} accessibilityRole={p.action && 'link'}
      onPress={p.action && (() => terminal.gesture(p.action))}>{p.text}</Text>) : literal(node.text)}
  </Text>;
}

function Picture({node, style}) {
  const [uri, onError] = useImage(node.image_url);
  const [natural, setNatural] = useState(null);
  const wide = style.width !== undefined || node.width?.type === 'match_parent';
  const tall = style.height !== undefined || node.height?.type === 'match_parent';
  useEffect(() => {
    if (wide && tall) return;
    let live = true;
    Image.getSize(uri, (w, h) => live && setNatural({w, h}), () => live && onError());
    return () => { live = false; };
  }, [uri, wide, tall]);
  const sized = {...style};
  if (natural && !(wide && tall)) {
    sized.aspectRatio ??= natural.w / natural.h;
    if (!wide && !tall) sized.width = natural.w;
  }
  return <Box node={node} style={[sized, {overflow: 'hidden'}]}>
    <Image source={{uri}} onError={onError} resizeMode={resize[node.scale]} style={{flexGrow: 1, flexBasis: 0, alignSelf: 'stretch'}} />
  </Box>;
}

// A field's text is the person's while they type and the page's otherwise, as Fields.kt has it for the default
// host: a card says how many inputs the page had heard, and one older than the field's last is not taken from.
const fields = new Map();
let sent = 0;
const redraws = new Set();
const redraw = () => redraws.forEach(f => f());
const watch = f => { redraws.add(f); return () => redraws.delete(f); };
function pageSays(variables, heard) {
  const names = new Set(variables.map(v => v.name));
  for (const name of fields.keys()) if (!names.has(name)) fields.delete(name);
  for (const {name, value} of variables) {
    const field = fields.get(name);
    if (!field) fields.set(name, {value, last: 0});
    else if (heard >= field.last) field.value = value;
  }
  redraw();
}
function useValue(name) {
  const value = useSyncExternalStore(watch, () => fields.get(name)?.value);
  return [value, next => {
    const field = fields.get(name);
    if (!field) return;
    field.value = next;
    field.last = ++sent;
    redraw();
    terminal.input(name, next);
  }];
}

const keyboards = {email: 'email-address', uri: 'url', phone: 'phone-pad', number: 'numeric'};
function Field({node, style}) {
  const {fonts} = useContext(Page);
  const [value, change] = useValue(node.text_variable);
  // The view holds its own text and is given one only when the page made it another: React Native writes a
  // `value` back after each key, and writing an empty one restarts the keyboard, which loses the keys on their way.
  const input = useRef(null);
  const view = useRef({first: value, text: value, events: 0}).current;
  useLayoutEffect(() => {
    if (value === view.text) return;
    view.text = value;
    Commands.setTextAndSelection(input.current, view.events, value, -1, -1);
  }, [value]);
  const multiline = node.keyboard_type === 'multi_line_text';
  const {style: painted} = paint(node.background);
  return <TextInput testID={node.id} {...spoken(node)} ref={input} defaultValue={view.first} multiline={multiline}
    placeholder={literal(node.hint_text)} placeholderTextColor={color(node.hint_color)} maxLength={node.max_length}
    editable={node.is_enabled !== false} secureTextEntry={node.keyboard_type === 'password'}
    keyboardType={keyboards[node.keyboard_type]} underlineColorAndroid="transparent"
    autoCapitalize={node.autocapitalization?.replace('all_', '')}
    onChange={({nativeEvent: {text, eventCount}}) => { view.text = text; view.events = eventCount; change(text); }}
    style={[style, painted, textStyle(node, fonts), {textAlignVertical: multiline ? 'top' : 'center'}]} />;
}

function Select({node, style}) {
  const {fonts} = useContext(Page);
  const [value, change] = useValue(node.value_variable);
  const [open, setOpen] = useState(false);
  const text = textStyle(node, fonts);
  const enabled = node.is_enabled !== false;
  return <Pressable testID={node.id} {...spoken(node)} disabled={!enabled} onPress={() => setOpen(true)}
    style={[style, paint(node.background).style, {justifyContent: 'center'}]}>
    <Text numberOfLines={1} style={text}>{literal(node.options.find(o => o.value === value)?.text)}</Text>
    <Modal visible={open} transparent onRequestClose={() => setOpen(false)}>
      <Pressable style={styles.scrim} onPress={() => setOpen(false)}>
        <ScrollView style={styles.menu}>
          {node.options.map((o, i) => <Pressable key={i} style={styles.option} accessibilityRole="menuitem"
            accessibilityState={{selected: o.value === value}} onPress={() => { setOpen(false); if (o.value !== value) change(o.value); }}>
            <Text style={[text, styles.optionText, o.value === value && {textDecorationLine: 'underline'}]}>{literal(o.text)}</Text>
          </Pressable>)}
        </ScrollView>
      </Pressable>
    </Modal>
  </Pressable>;
}

const styles = StyleSheet.create({
  scrolls: {flexGrow: 0, flexShrink: 1},
  scrim: {flex: 1, justifyContent: 'center', padding: 32, backgroundColor: '#00000080'},
  menu: {flexGrow: 0, borderRadius: 8, backgroundColor: '#ffffff'},
  option: {minHeight: 48, justifyContent: 'center', paddingHorizontal: 16},
  optionText: {color: '#1f1f1f', textAlign: 'left'},
});

function Card({node, parent, over}) {
  const style = box(node, parent, over);
  const child = (d, i, layer) => <Card key={d.id ?? i} node={d} parent={node} over={layer} />;
  switch (node.type) {
    case 'text': return <Box node={node} style={[style, {justifyContent: align[node.text_alignment_vertical]}]}><Words node={node} /></Box>;
    case 'image': return <Picture node={node} style={style} />;
    case 'input': return <Field node={node} style={style} />;
    case 'select': return <Select node={node} style={style} />;
    case 'separator': return <View testID={node.id} style={[style, {backgroundColor: color(node.delimiter_style.color)}]} />;
    case 'custom': return <Scene testID={node.id} style={style} scene={JSON.stringify(node.custom_props)} />;
    case 'gallery': return <ScrollView style={[style, styles.scrolls]} keyboardShouldPersistTaps="handled">{node.items.map(d => child(d, d.id))}</ScrollView>;
    case 'grid': return <Box node={node} style={[style, {flexDirection: 'row', flexWrap: 'wrap'}]}>
      {node.items.map((d, i) => <View key={d.id ?? i} style={{width: `${100 * (d.column_span ?? 1) / node.column_count}%`}}>{child(d, i)}</View>)}
    </Box>;
  }
  if (node.orientation === 'overlap') {
    const flow = flowing(node.items);
    return <Box node={node} style={style}>{node.items.map((d, i) => child(d, i, i !== flow))}</Box>;
  }
  const row = node.orientation === 'horizontal', wrap = node.layout_mode === 'wrap';
  return <Box node={node} style={[style, {
    flexDirection: row ? 'row' : 'column', flexWrap: wrap ? 'wrap' : 'nowrap',
    columnGap: row ? node.item_spacing : undefined, rowGap: row ? node.line_spacing : node.item_spacing,
    justifyContent: align[row ? node.content_alignment_horizontal : node.content_alignment_vertical],
  }]}>{node.items?.map((d, i) => child(d, i))}</Box>;
}

function Terminal({base, fonts}) {
  const [page, setPage] = useState(null);
  useEffect(() => {
    const frames = DeviceEventEmitter.addListener('prontoFrame', json => {
      const card = JSON.parse(json);
      pageSays(card.variables ?? [], card.pronto_heard);
      setPage({number: card.pronto_card, base, fonts, root: card.states[0].div, layers: card.pronto_layers?.states[0].div, scroll: card.pronto_scroll, sticky: card.pronto_sticky ?? []});
    });
    fields.clear();
    sent = 0;
    terminal.ready();
    return () => frames.remove();
  }, []);
  useEffect(() => { if (page) terminal.drawn(page.number, JSON.stringify(page.scroll), JSON.stringify(page.sticky)); }, [page]);
  // Strict: a box that wraps its content has no free room to share, as in CSS, in height or in width. By default React
  // Native gives a growing child all the room available, and the page can grow with it.
  return page && <Page.Provider value={page}>
    <LayoutConformance mode="strict">
      <ScrollView testID="pronto-page" contentContainerStyle={{flexGrow: 1}} keyboardShouldPersistTaps="handled"
        style={{backgroundColor: color(page.root.background?.find(b => b.type === 'solid')?.color)}}>
        <Card node={page.root} />
      </ScrollView>
      {page.layers && <View style={StyleSheet.absoluteFill} pointerEvents="box-none">
        {page.layers.items.map(d => <Card key={d.id} node={d} parent={page.layers} over />)}
      </View>}
    </LayoutConformance>
  </Page.Provider>;
}

AppRegistry.registerComponent('Pronto', () => Terminal);
