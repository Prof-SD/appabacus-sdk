export type PropertyValue =
  | string
  | number
  | boolean
  | null
  | readonly PropertyValue[]
  | { [key: string]: PropertyValue }
export type Properties = Record<string, PropertyValue>
export type Options = {
  endpoint: string
  writeKey: string
  namespace?: string
  release?: string
  uuid?: () => string
  storage?: {
    getItem(key: string): string | null | Promise<string | null>
    setItem(key: string, value: string): void | Promise<void>
    removeItem(key: string): void | Promise<void>
  }
  now?: () => Date
  transport?: typeof fetch
}
export class AppAbacus {
  constructor(options: Options)
  enable(): void
  disable(): Promise<void>
  observeActivity(): () => void
  active(): Promise<boolean>
  flush(): Promise<boolean>
  usageDay(event: string, goal: number, properties?: Properties): Promise<boolean>
  increment(event: string, goal: number, properties?: Properties): Promise<boolean>
  reach(event: string, step: number, goal: number, properties?: Properties): Promise<boolean>
  track(event: string, properties?: Properties): Promise<boolean>
  count(event: string, properties?: Properties): Promise<boolean>
}
