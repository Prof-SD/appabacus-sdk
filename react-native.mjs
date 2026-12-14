import { AppAbacus } from './appabacus.mjs'

// Inject React Native AppState, AsyncStorage and a secure UUID v4 provider.
// No native modules or storage access until explicitly enabled.
export class NativeAppAbacus extends AppAbacus {
  constructor({ appState, storage, uuid, ...options }) {
    if (!appState || !storage || !uuid) throw Error('Provide AppState, storage and a UUID generator.')
    super({ ...options, storage, uuid })
    this.sdk = 'native/0.6.0'
    this.appState = appState
  }
  observeActivity() {
    const active = (state) => {
      if (state === 'active') this.active().catch(() => {})
    }
    const listener = this.appState.addEventListener('change', active)
    active(this.appState.currentState)
    const timer = setInterval(() => active(this.appState.currentState), 60000)
    return () => {
      clearInterval(timer)
      listener.remove()
    }
  }
}
