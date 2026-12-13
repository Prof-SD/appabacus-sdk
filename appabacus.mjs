// AppAbacus web SDK. No dependencies, automatic page views or third-party scripts.
const iso = (date) => date.toISOString().slice(0, 10)
const localDay = (date) => [date.getFullYear(), date.getMonth() + 1, date.getDate()].join('-')
const empty = () => ({ steps: {}, outbox: [] })

export class AppAbacus {
  constructor({
    endpoint,
    writeKey,
    namespace,
    storage,
    now = () => new Date(),
    transport = globalThis.fetch.bind(globalThis),
  }) {
    const url = new URL(endpoint)
    const local = url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname)
    if (
      (!local && url.protocol !== 'https:') ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      !writeKey
    )
      throw new Error('Provide a write key and an HTTPS or localhost endpoint')
    this.endpoint = url.href
    this.writeKey = writeKey
    this.storage = storage
    this.now = now
    this.transport = transport
    this.key = 'appabacus.v1.' + (namespace || writeKey)
    this.enabled = false
    this.serial = Promise.resolve()
    this.epoch = 0
  }
  enable() {
    this.enabled = true
  }
  disable() {
    this.enabled = false
    this.epoch++
    this.controller?.abort()
    return this._lock(() => this._storage().removeItem(this.key))
  }
  _storage() {
    return this.storage ?? globalThis.localStorage
  }
  _lock(fn) {
    const run = () => (globalThis.navigator?.locks ? globalThis.navigator.locks.request(this.key, fn) : fn())
    const task = this.serial.then(run, run)
    this.serial = task.catch(() => {})
    return task
  }
  active() {
    return this._record('active', '$active')
  }
  usageDay(event, goal) {
    return this._record('days', event, goal)
  }
  increment(event, goal) {
    return this._record('increment', event, goal)
  }
  reach(event, step, goal) {
    return this._record('level', event, goal, step)
  }
  count(event) {
    return this._record('count', event)
  }
  flush() {
    return this._record('flush')
  }
  async _record(kind, event, goal, step) {
    if (!this.enabled) return false
    if (
      !['flush', 'active'].includes(kind) &&
      (!/^[a-z][a-z0-9_]{0,47}$/.test(event) || typeof event !== 'string')
    )
      throw Error('Invalid event key')
    const progress = ['days', 'increment', 'level'].includes(kind)
    if (progress && (!Number.isInteger(goal) || goal < 2 || goal > 1000)) throw Error('Invalid goal')
    if (kind === 'level' && (!Number.isInteger(step) || step < 1 || step > goal)) throw Error('Invalid step')
    const epoch = this.epoch
    const time = this.now()
    return this._lock(async () => {
      if (!this.enabled || this.epoch !== epoch) return false
      const storage = this._storage()
      const state = JSON.parse(storage.getItem(this.key) || 'null') ?? empty()
      const save = () => storage.setItem(this.key, JSON.stringify(state))
      const report = { event, id: crypto.randomUUID(), day: iso(time) }
      let changed = kind !== 'flush'
      if (kind === 'active') {
        changed = !state.active || state.active < report.day
        report.first = !state.active
        if (changed) state.active = report.day
      }
      if (progress) {
        const slot = ':' + event
        const old = state.steps[slot] ?? { value: 0, days: [], kind }
        if (old.kind !== kind) throw Error('Measurement changed. Use a new event key.')
        const next = step ?? old.value + 1
        const day = localDay(time)
        changed = next > old.value && next <= goal && (kind !== 'days' || !old.days.includes(day))
        if (changed) {
          if (kind === 'days') old.days.push(day)
          if (old.id) report.previous = old.id
          report.value = next
          state.steps[slot] = { ...old, id: report.id, value: next }
        }
      }
      if (changed) {
        if (state.outbox.length >= 1000)
          throw Error('Outbox full. Call flush() before recording more events.')
        state.outbox.push(report)
        save()
      }
      while (state.outbox.length && epoch === this.epoch) {
        const head = state.outbox[0]
        const expired = head.day < iso(new Date(time.getTime() - 30 * 86400000))
        let rejected = false
        if (!expired) {
          this.controller = new AbortController()
          const timer = setTimeout(() => this.controller.abort(), 12000)
          try {
            const response = await this.transport(this.endpoint, {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'X-Write-Key': this.writeKey },
              referrerPolicy: 'no-referrer',
              credentials: 'omit',
              redirect: 'error',
              cache: 'no-store',
              signal: this.controller.signal,
              body: JSON.stringify(head),
            })
            rejected = [400, 404, 409, 410].includes(response.status)
            if (!response.ok && !rejected) throw Error('Report queued for retry (' + response.status + ')')
          } finally {
            clearTimeout(timer)
          }
        }
        if (epoch !== this.epoch) return false
        state.outbox.shift()
        if ((expired || rejected) && head.value) {
          delete state.steps[':' + head.event]
          state.outbox = state.outbox.filter((r) => r.event !== head.event)
        }
        save()
        if (rejected) throw Error('Rejected report for ' + head.event + '. Check the event definition.')
      }
      return changed
    })
  }
}
