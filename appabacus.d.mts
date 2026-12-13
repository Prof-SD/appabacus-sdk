export type Options = {
  endpoint: string
  writeKey: string
  namespace?: string
  storage?: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>
  now?: () => Date
  transport?: typeof fetch
}
export class AppAbacus {
  constructor(options: Options)
  enable(): void
  disable(): Promise<void>
  active(): Promise<boolean>
  flush(): Promise<boolean>
  usageDay(event: string, goal: number): Promise<boolean>
  increment(event: string, goal: number): Promise<boolean>
  reach(event: string, step: number, goal: number): Promise<boolean>
  count(event: string): Promise<boolean>
}
