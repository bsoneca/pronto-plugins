import React from 'react';
import { registerRootComponent, requireNativeView } from 'expo';
import { BackHandler } from 'react-native';

const ProntoTerminalView = requireNativeView('ProntoTerminal');

function onEvent({ nativeEvent }) {
  if (nativeEvent.type === 'exit') BackHandler.exitApp();
  if (nativeEvent.type === 'error') console.warn(nativeEvent.message);
}

function App() {
  return <ProntoTerminalView style={{ flex: 1 }} programUri="asset://hello-android/" onEvent={onEvent} />;
}

registerRootComponent(App);
