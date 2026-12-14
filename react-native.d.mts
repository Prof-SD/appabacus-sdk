import { AppAbacus, type Options } from './appabacus.mjs'
export class NativeAppAbacus extends AppAbacus {
  constructor(
    options: Options & {
      storage: NonNullable<Options['storage']>
      uuid: () => string
      appState: {
        currentState: string | null
        addEventListener(event: 'change', listener: (state: string) => void): { remove(): void }
      }
    },
  )
}
